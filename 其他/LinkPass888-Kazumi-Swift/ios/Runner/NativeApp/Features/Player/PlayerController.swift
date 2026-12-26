import Foundation
import Observation

@MainActor
@Observable
final class PlayerController {
    enum Phase: Equatable {
        case idle
        case searchingSource
        case resolvingChapters
        case parsingMedia
        case ready
        case failed(String)
    }

    enum DanmakuStatus: Equatable {
        case idle
        case loading
        case ready
        case empty
        case unavailable
        case failed
    }

    enum DanmakuManualResult: Equatable {
        case loaded(Int)
        case empty
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var roads: [Road] = []
    private(set) var selectedRoad = 0
    private(set) var episodes: [String] = []
    private(set) var currentEpisode = 1
    private(set) var playbackURL: String?
    private(set) var referer: String?
    private(set) var userAgent: String?
    private(set) var logLines: [String] = []

    private(set) var skipSegments: SkipSegments = .empty
    private var skipSegmentsURL: String?
    private(set) var danmakuComments: [DanmakuComment] = []
    private(set) var danmakuStatus: DanmakuStatus = .idle
    private(set) var danmakuMessage: String?
    private(set) var manualDanDanAnimeID: Int?
    private var manualDanDanEpisodes: [DanmakuEpisode] = []
    private(set) var danmakuEpisodes: [DanmakuEpisode] = []
    private var didFallbackFromCachedSource = false

    let bangumiID: Int
    private(set) var source: PlaybackSource?
    private let plugins: PluginsController
    private let library: LibraryStore?
    private let engine = RuleEngine()
    private let webView = VideoSourceWebView()
    private var cancelToken = RuleCancelToken()
    private var parseWatchdog: Task<Void, Never>?
    private var startGeneration = 0
    private var activeParseLoadID = 0

    private var resumeRoad: Int?
    private var resumeFromHistory: Bool
    private var didReleaseWebView = false
    private(set) var resumeRule: String?
    private let localFile: ((Int) -> URL?)?
    private let downloadedNumbers: (() -> [Int])?
    private(set) var isOfflineEpisodeList = false
    private(set) var isEpisodeIncomplete = false
    private let episodeIncomplete: ((Int) -> Bool)?

    init(
        bangumiID: Int,
        episode: Int,
        source: PlaybackSource?,
        plugins: PluginsController,
        library: LibraryStore? = nil,
        resumeRoad: Int? = nil,
        resumeFromHistory: Bool = false,
        resumeRule: String? = nil,
        localFile: ((Int) -> URL?)? = nil,
        downloadedNumbers: (() -> [Int])? = nil,
        episodeIncomplete: ((Int) -> Bool)? = nil
    ) {
        self.bangumiID = bangumiID
        self.source = source
        self.currentEpisode = max(1, episode)
        self.resumeRoad = resumeRoad
        self.resumeFromHistory = resumeFromHistory
        self.resumeRule = resumeRule
        self.plugins = plugins
        self.library = library
        self.localFile = localFile
        self.downloadedNumbers = downloadedNumbers
        self.episodeIncomplete = episodeIncomplete
        webView.onLog = { [weak self] line in
            self?.appendLog(line)
        }
        webView.onVideoURLParser = { [weak self] event in
            self?.handleParsedMedia(event)
        }
        webView.onLoadStarted = { [weak self] loadID in
            self?.activeParseLoadID = loadID
        }
    }

    func start() async {
        startGeneration &+= 1
        let generation = startGeneration
        activeParseLoadID = -1
        cancelToken.cancel()
        cancelToken = RuleCancelToken()
        didReleaseWebView = false
        playbackURL = nil
        if let local = localFile?(currentEpisode) {
            startLocalPlayback(local)
            refreshEpisodeListInBackground()
            return
        }
        if source == nil {
            await resolveSourceFromHistory()
            guard generation == startGeneration else { return }
        }
        guard let source else {
            phase = .failed(String(localized: "没找到这部剧的播放源"))
            return
        }
        guard let plugin = plugins.plugin(named: source.pluginName) else {
            phase = .failed(String(localized: "规则「\(String(describing: source.pluginName))」已不存在，请重新选择"))
            return
        }
        guard generation == startGeneration else { return }

        isEpisodeIncomplete = (episodeIncomplete?(currentEpisode) ?? false)
            && localFile?(currentEpisode) == nil

        if let direct = source.directMediaURL, !direct.isEmpty {
            applyHeaders(plugin: plugin)
            playbackURL = direct
            phase = .ready
            await loadDanmaku()
            return
        }

        if episodes.isEmpty {
            phase = .resolvingChapters
            cancelToken = RuleCancelToken()
            var activeSource = source
            var activePlugin = plugin
            var chapterError: Error?

            do {
                let trace = try await engine.queryChapters(
                    RuleExecutionConfig(plugin: activePlugin),
                    source: activeSource.detailURL,
                    cancelToken: cancelToken
                )
                guard generation == startGeneration else { return }
                roads = trace.roads
                applyStartPoint(roads: trace.roads)
            } catch {
                chapterError = error
            }

            if episodes.isEmpty, resumeFromHistory, !didFallbackFromCachedSource {
                didFallbackFromCachedSource = true
                let failedURL = activeSource.detailURL
                self.source = nil
                await resolveSourceFromHistory()
                guard generation == startGeneration else { return }
                if let refreshed = self.source,
                   refreshed.detailURL != failedURL,
                   let refreshedPlugin = plugins.plugin(named: refreshed.pluginName) {
                    activeSource = refreshed
                    activePlugin = refreshedPlugin
                    chapterError = nil
                    phase = .resolvingChapters
                    cancelToken = RuleCancelToken()
                    do {
                        let trace = try await engine.queryChapters(
                            RuleExecutionConfig(plugin: activePlugin),
                            source: activeSource.detailURL,
                            cancelToken: cancelToken
                        )
                        guard generation == startGeneration else { return }
                        roads = trace.roads
                        applyStartPoint(roads: trace.roads)
                    } catch {
                        chapterError = error
                    }
                } else {
                    self.source = activeSource
                }
            }

            if let error = chapterError, episodes.isEmpty {
                guard generation == startGeneration else { return }
                if let local = localFile?(currentEpisode) {
                    appendLog(String(localized: "解析剧集失败，改用本地文件：\(String(describing: error.localizedDescription))"))
                    applyHeaders(plugin: activePlugin)
                    playbackURL = local.absoluteString
                    applyOfflineEpisodeListIfNeeded()
                    phase = .ready
                    await loadDanmaku()
                    return
                }
                appendLog(String(localized: "解析剧集失败：\(String(describing: error.localizedDescription))"))
                failed(String(localized: "解析剧集失败，换条线路或换个源试试"))
                return
            }

            if episodes.isEmpty {
                isEpisodeIncomplete = false
                failed(String(localized: "该播放源没有解析到剧集"))
                return
            }
        }

        guard episodes.indices.contains(currentEpisode - 1) else {
            phase = .failed(String(localized: "第 \(String(describing: currentEpisode)) 集不存在"))
            return
        }
        let target = episodes[currentEpisode - 1]
        guard !target.isEmpty else {
            failed(String(localized: "该集没有播放地址"))
            return
        }
        guard generation == startGeneration else { return }

        applyHeaders(plugin: plugin)
        if let local = localFile?(currentEpisode) {
            isEpisodeIncomplete = false
            playbackURL = local.absoluteString
            phase = .ready
            await loadDanmaku()
            return
        }
        phase = .parsingMedia
        Task { await loadDanmaku() }
        startParseWatchdog()
        webView.configureSession(pluginName: plugin.name, url: target)
        let loadID = await webView.load(url: target, useLegacyParser: plugin.useLegacyParser)
        guard generation == startGeneration else { return }
        activeParseLoadID = loadID
    }

    private func applyStartPoint(roads: [Road]) {
        let road = resumeRoad ?? 0
        if resumeFromHistory {
            if roads.indices.contains(road), currentEpisode >= 1,
               currentEpisode <= roads[road].data.count {
                selectedRoad = road
                episodes = roads[road].data
            } else {
                selectedRoad = 0
                episodes = roads.first?.data ?? []
                currentEpisode = 1
            }
        } else {
            selectedRoad = 0
            episodes = roads.first?.data ?? []
            currentEpisode = min(currentEpisode, max(1, episodes.count))
        }
    }

    func selectRoad(_ index: Int) async {
        guard roads.indices.contains(index) else { return }
        selectedRoad = index
        episodes = roads[index].data
        currentEpisode = min(currentEpisode, max(1, episodes.count))
        phase = .idle
        playbackURL = nil
        resetDanmaku()
        resetSkipSegments()
        await start()
    }

    func switchSource(_ newSource: PlaybackSource, preferredRoad: Int? = nil) async {
        parseWatchdog?.cancel()
        parseWatchdog = nil
        source = newSource
        resumeRule = nil
        resumeRoad = preferredRoad
        resumeFromHistory = preferredRoad != nil
        roads = []
        selectedRoad = 0
        episodes = []
        isOfflineEpisodeList = false
        phase = .idle
        playbackURL = nil
        resetDanmaku()
        resetSkipSegments()
        await start()
    }

    func switchPlugin(named pluginName: String, preferredTitle: String) async {
        guard pluginName != effectivePluginName else { return }
        guard let plugin = plugins.plugin(named: pluginName) else {
            phase = .failed(String(localized: "规则「\(String(describing: pluginName))」已不存在，请重新选择"))
            return
        }
        let keyword = preferredTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }

        startGeneration &+= 1
        let generation = startGeneration
        parseWatchdog?.cancel()
        parseWatchdog = nil
        cancelToken.cancel()
        cancelToken = RuleCancelToken()
        playbackURL = nil
        phase = .searchingSource
        resetDanmaku()
        resetSkipSegments()
        appendLog(String(localized: "正在切换播放源：\(String(describing: plugin.name))"))

        do {
            let trace = try await engine.search(
                RuleExecutionConfig(plugin: plugin),
                keyword: keyword,
                cancelToken: cancelToken
            )
            guard generation == startGeneration else { return }
            let items = trace.response.data
            let exactMatches = items.filter { $0.name == keyword }
            let chosen = exactMatches.first ?? items.first
            guard let chosen else {
                failed(String(localized: "规则「\(String(describing: plugin.name))」未检索到该番剧，请打开选源面板手动挑选"))
                return
            }
            source = PlaybackSource(
                pluginName: plugin.name,
                itemName: chosen.name,
                detailURL: chosen.src,
                directMediaURL: MediaUtility.isMediaURL(chosen.src) ? chosen.src : nil
            )
            resumeRule = nil
            resumeRoad = nil
            resumeFromHistory = false
            roads = []
            selectedRoad = 0
            episodes = []
            isOfflineEpisodeList = false
            await start()
        } catch {
            guard generation == startGeneration else { return }
            appendLog(String(localized: "切换播放源失败：\(String(describing: error.localizedDescription))"))
            failed(String(localized: "切换规则「\(String(describing: plugin.name))」失败，请重试或换个源"))
        }
    }

    func selectEpisode(_ number: Int) async {
        currentEpisode = max(1, number)
        resumeFromHistory = false
        resumeRoad = nil
        phase = .idle
        playbackURL = nil
        resetDanmaku()
        resetSkipSegments()
        await start()
    }

    func retry() async {
        parseWatchdog?.cancel()
        parseWatchdog = nil
        phase = .idle
        playbackURL = nil
        resetDanmaku()
        resetSkipSegments()
        await start()
    }

    func maybeLoadSkipSegments(duration: Double, enabled: Bool) {
        guard enabled, !isLocalPlayback else { return }
        guard let url = playbackURL, !url.isEmpty, skipSegmentsURL != url else { return }
        guard bangumiID > 0, currentEpisode > 0, duration >= 30 else { return }
        skipSegmentsURL = url
        let bangumiID = bangumiID
        let episode = currentEpisode
        Task { [weak self] in
            let segments = await AniSkipClient.lookup(
                bangumiID: bangumiID,
                episode: episode,
                duration: duration
            )
            guard self?.playbackURL == url else { return }
            self?.skipSegments = segments
            KazumiLogBuffer.player(
                segments.isEmpty
                    ? String(localized: "AniSkip: 这集没有片头片尾")
                    : String(localized: "AniSkip: 片头片尾已加载")
            )
        }
    }

    private var isLocalPlayback: Bool {
        guard let playbackURL, playbackURL.hasPrefix("file://") else { return false }
        let isSniffedPlaylist = URL(string: playbackURL).map(HLSPlaylist.isSniffedFile) ?? false
        return !isSniffedPlaylist
    }

    func stop() {
        startGeneration &+= 1
        activeParseLoadID = 0
        parseWatchdog?.cancel()
        parseWatchdog = nil
        cancelToken.cancel()
        webView.pauseMediaPlayback()
        webView.dispose()
    }

    func releaseSourceWebView() {
        guard !didReleaseWebView else { return }
        didReleaseWebView = true
        KazumiLogBuffer.player("WebView 已释放（起播稳定后）")
        webView.releaseMedia()
    }

    // MARK: - 内部

    private func resolveSourceFromHistory(announce: Bool = true) async {
        guard let library else { return }
        let record = resumeRule.flatMap { library.record(for: bangumiID, pluginName: $0) }
            ?? library.record(for: bangumiID)
        guard let record else { return }
        let keyword = record.bangumiName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        guard let plugin = plugins.plugin(named: record.sourceRuleName) ?? plugins.pluginList.first else {
            return
        }

        if announce {
            phase = .searchingSource
        }
        appendLog(String(localized: "正在查找播放源：\(String(describing: plugin.name))"))
        do {
            let trace = try await engine.search(
                RuleExecutionConfig(plugin: plugin),
                keyword: keyword,
                cancelToken: cancelToken
            )
            let items = trace.response.data
            let matches = items.filter { $0.name == record.bangumiName }
            guard matches.count == 1, let item = matches.first else {
                appendLog(
                    matches.isEmpty
                        ? String(localized: "没有找到与「\(String(describing: keyword))」同名的条目")
                        : String(localized: "「\(String(describing: keyword))」有 \(String(describing: matches.count)) 个同名条目，无法确定播放哪一部")
                )
                return
            }
            source = PlaybackSource(
                pluginName: plugin.name,
                itemName: item.name,
                detailURL: item.src,
                directMediaURL: MediaUtility.isMediaURL(item.src) ? item.src : nil
            )
        } catch {
            appendLog(String(localized: "查找播放源失败：\(String(describing: error.localizedDescription))"))
        }
    }

    // MARK: 离线播放

    private func startLocalPlayback(_ url: URL) {
        isEpisodeIncomplete = false
        playbackURL = url.absoluteString
        applyOfflineEpisodeListIfNeeded()
        phase = .ready
        KazumiLogBuffer.player("离线播放：本地文件（第 \(currentEpisode) 集）")
        Task { await loadDanmaku() }
    }

    private func applyOfflineEpisodeListIfNeeded() {
        guard episodes.isEmpty else { return }
        let list = Self.offlineEpisodeList(numbers: downloadedNumbers?() ?? [])
        guard !list.isEmpty else { return }
        episodes = list
        isOfflineEpisodeList = true
    }

    nonisolated static func offlineEpisodeList(numbers: [Int]) -> [String] {
        let downloaded = Set(numbers.filter { $0 > 0 }).sorted()
        guard let last = downloaded.last else { return [] }
        var padded = Array(repeating: "", count: last)
        for number in downloaded {
            padded[number - 1] = "local://\(number)"
        }
        return padded
    }

    nonisolated static func resolvedPluginName(sourceName: String?, resumeRule: String?) -> String {
        if let resumeRule, !resumeRule.isEmpty { return resumeRule }
        return sourceName ?? ""
    }

    var effectivePluginName: String {
        Self.resolvedPluginName(sourceName: source?.pluginName, resumeRule: resumeRule)
    }

    private func refreshEpisodeListInBackground() {
        guard episodes.isEmpty || isOfflineEpisodeList else { return }
        Task { [weak self] in
            await self?.refreshEpisodeListQuietly()
        }
    }

    private func refreshEpisodeListQuietly() async {
        let generation = startGeneration
        let episode = currentEpisode
        if source == nil {
            await resolveSourceFromHistory(announce: false)
            guard generation == startGeneration else { return }
        }
        guard let source, let plugin = plugins.plugin(named: source.pluginName) else {
            KazumiLogBuffer.player("在线列表没补回来，继续用本地选集")
            return
        }
        guard (source.directMediaURL ?? "").isEmpty else { return }
        do {
            let trace = try await engine.queryChapters(
                RuleExecutionConfig(plugin: plugin),
                source: source.detailURL,
                cancelToken: cancelToken
            )
            guard generation == startGeneration, currentEpisode == episode,
                  isLocalPlayback, !trace.roads.isEmpty else { return }
            let preferred = resumeRoad ?? 0
            let candidates = [preferred] + trace.roads.indices.filter { $0 != preferred }
            guard let road = candidates.first(where: {
                trace.roads.indices.contains($0)
                    && trace.roads[$0].data.indices.contains(episode - 1)
            }) else { return }
            roads = trace.roads
            selectedRoad = road
            episodes = trace.roads[road].data
            isOfflineEpisodeList = false
            KazumiLogBuffer.player("在线列表已补回（第 \(episode) 集）")
        } catch {
            KazumiLogBuffer.player("在线列表没补回来，继续用本地选集")
            return
        }
    }

    private func applyHeaders(plugin: Plugin) {
        let loginUA = PluginCookieStore.shared.userAgent(for: plugin.name)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let loginUA, !loginUA.isEmpty {
            userAgent = loginUA
        } else {
            userAgent = plugin.userAgent.isEmpty ? HTTPHeaders.randomUserAgent() : plugin.userAgent
        }
        let refererValue = plugin.referer.isEmpty ? plugin.baseUrl : plugin.referer
        referer = refererValue.isEmpty ? nil : refererValue
    }

    private func failed(_ reason: String) {
        var text = reason
        let hint = String(localized: "请检查网络、规则或 Cookie。")
        if let pluginName = source?.pluginName,
           PluginCookieStore.shared.hasCookies(pluginName: pluginName),
           !text.contains(hint) {
            text += "\n" + hint
        }
        let sourceLabel = source?.pluginName ?? "未知源"
        KazumiLogBuffer.player("播放失败（\(sourceLabel) · 第 \(currentEpisode) 集）：\(reason)")
        phase = .failed(text)
    }

    func playbackCookieHeader(for urlString: String) -> String? {
        guard let pluginName = source?.pluginName else { return nil }
        let header = PluginCookieStore.shared.cookieHeader(pluginName: pluginName, url: urlString)
        return header.isEmpty ? nil : header
    }

    private func startParseWatchdog() {
        parseWatchdog?.cancel()
        let sourceLabel = source?.pluginName ?? "未知源"
        KazumiLogBuffer.player("开始解析播放地址（\(sourceLabel) · 第 \(currentEpisode) 集）")
        parseWatchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self else { return }
            guard case .parsingMedia = self.phase else { return }
            let label = self.source?.pluginName ?? "未知源"
            KazumiLogBuffer.player("嗅探播放地址超时（10s · \(label) · 第 \(self.currentEpisode) 集）")
            self.webView.pauseMediaPlayback()
            self.failed(String(localized: "没解析到播放地址"))
        }
    }

    private func handleParsedMedia(_ event: VideoParserEvent) {
        guard !event.url.isEmpty else { return }
        guard event.loadID == activeParseLoadID else { return }
        guard case .parsingMedia = phase else { return }
        parseWatchdog?.cancel()
        parseWatchdog = nil
        isEpisodeIncomplete = false
        if case .hls = event.format, event.url.hasPrefix("/") {
            playbackURL = URL(filePath: event.url).absoluteString
        } else {
            playbackURL = event.url
        }
        phase = .ready
        let host = URL(string: event.url)?.host ?? (event.url.hasPrefix("/") ? "本地文件" : "未知主机")
        KazumiLogBuffer.player("解析到媒体地址（\(event.format) · \(host)）")
        Task { await loadDanmaku() }
    }

    // MARK: - 弹幕

    func loadDanmaku() async {
        guard danmakuStatus == .idle || danmakuStatus == .failed else { return }
        danmakuStatus = .loading
        danmakuMessage = nil

        let episode = currentEpisode
        let road = selectedRoad

        if let localVideo = localFile?(episode) {
            let danmakuURL = localVideo.deletingLastPathComponent().appending(path: "ep-\(episode).danmaku.json")
            let comments = await Self.loadOfflineDanmaku(from: danmakuURL)
            guard currentEpisode == episode, selectedRoad == road else { return }
            if let comments, !comments.isEmpty {
                danmakuComments = comments
                danmakuStatus = .ready
                KazumiLogBuffer.player("已加载离线本地弹幕：\(comments.count) 条")
                return
            }
        }

        if let manualAnimeID = manualDanDanAnimeID {
            let resolvedEpisodeID = resolveManualDanmakuEpisodeID(animeID: manualAnimeID, episode: episode)
            do {
                let comments = try await DanmakuAPI.comments(episodeID: String(resolvedEpisodeID))
                guard currentEpisode == episode, selectedRoad == road else { return }
                if comments.isEmpty {
                    danmakuComments = []
                    danmakuStatus = .empty
                    danmakuMessage = String(localized: "本集暂无弹幕；需要时可手动检索")
                } else {
                    danmakuComments = comments
                    danmakuStatus = .ready
                    KazumiLogBuffer.player("已复用手动匹配的弹幕源：\(comments.count) 条")
                    if let localVideo = localFile?(episode) {
                        let danmakuURL = localVideo.deletingLastPathComponent().appending(path: "ep-\(episode).danmaku.json")
                        Self.saveOfflineDanmakuInBackground(comments, to: danmakuURL, overwrite: false)
                    }
                }
                return
            } catch {
                guard currentEpisode == episode, selectedRoad == road else { return }
                danmakuComments = []
                danmakuStatus = .failed
                danmakuMessage = String(localized: "弹幕加载失败：\(error.localizedDescription)，已关闭弹幕；再次打开可手动检索")
                return
            }
        }

        let result = await DanmakuAPI.fetch(bangumiID: bangumiID, episode: episode)
        guard currentEpisode == episode, selectedRoad == road else { return }
        if let cached = DanmakuAPI.cachedEpisodes(bangumiID: bangumiID), !cached.isEmpty {
            danmakuEpisodes = cached
        }
        switch result {
        case .success(let comments):
            danmakuComments = comments
            danmakuStatus = .ready
            KazumiLogBuffer.player("弹幕已加载：\(comments.count) 条")
            if let localVideo = localFile?(episode) {
                let danmakuURL = localVideo.deletingLastPathComponent().appending(path: "ep-\(episode).danmaku.json")
                Self.saveOfflineDanmakuInBackground(comments, to: danmakuURL, overwrite: false)
            }
        case .empty:
            danmakuComments = []
            danmakuStatus = .empty
            danmakuMessage = String(localized: "本集暂无弹幕；需要时可手动检索")
        case .unavailable(let message):
            danmakuComments = []
            danmakuStatus = .unavailable
            danmakuMessage = String(localized: "\(message)，已关闭弹幕；再次打开可手动检索")
        case .failed(let message):
            danmakuComments = []
            danmakuStatus = .failed
            danmakuMessage = String(localized: "弹幕加载失败：\(message)，已关闭弹幕；再次打开可手动检索")
        }
    }

    func loadDanmaku(
        episodeID: Int,
        animeID: Int? = nil,
        animeEpisodes: [DanmakuEpisode] = []
    ) async -> DanmakuManualResult {
        if let animeID, animeID > 0 {
            manualDanDanAnimeID = animeID
            manualDanDanEpisodes = animeEpisodes
        }
        let episode = currentEpisode
        let road = selectedRoad
        danmakuStatus = .loading
        danmakuMessage = nil
        do {
            let comments = try await DanmakuAPI.comments(episodeID: String(episodeID))
            guard currentEpisode == episode, selectedRoad == road else {
                return .failed(String(localized: "播放集数已变化，请重试"))
            }
            guard !comments.isEmpty else {
                danmakuComments = []
                danmakuStatus = .empty
                danmakuMessage = String(localized: "该分集暂无弹幕")
                return .empty
            }
            danmakuComments = comments
            danmakuStatus = .ready
            danmakuMessage = String(localized: "已切换弹幕源")
            if let localVideo = localFile?(episode) {
                let danmakuURL = localVideo.deletingLastPathComponent().appending(path: "ep-\(episode).danmaku.json")
                Self.saveOfflineDanmakuInBackground(comments, to: danmakuURL, overwrite: true)
            }
            return .loaded(comments.count)
        } catch {
            guard currentEpisode == episode, selectedRoad == road else {
                return .failed(String(localized: "播放集数已变化，请重试"))
            }
            let message = error.localizedDescription
            danmakuComments = []
            danmakuStatus = .failed
            danmakuMessage = String(localized: "弹幕源切换失败：\(message)")
            return .failed(message)
        }
    }

    private func resetSkipSegments() {
        skipSegments = .empty
        skipSegmentsURL = nil
    }

    private func resolveManualDanmakuEpisodeID(animeID: Int, episode: Int) -> Int {
        let standardID = animeID * 10_000 + episode
        if manualDanDanEpisodes.contains(where: { $0.episodeID == standardID }) {
            return standardID
        }
        let index = episode - 1
        if manualDanDanEpisodes.indices.contains(index) {
            return manualDanDanEpisodes[index].episodeID
        }
        return standardID
    }

    private nonisolated static func loadOfflineDanmaku(from url: URL) async -> [DanmakuComment]? {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let comments = try? JSONDecoder().decode([DanmakuComment].self, from: data) else {
            return nil
        }
        return comments
    }

    private nonisolated static func saveOfflineDanmakuInBackground(
        _ comments: [DanmakuComment],
        to url: URL,
        overwrite: Bool
    ) {
        Task(priority: .utility) {
            if !overwrite, FileManager.default.fileExists(atPath: url.path) {
                return
            }
            if let data = try? JSONEncoder().encode(comments) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    var currentEpisodeTitle: String? {
        let number = max(1, currentEpisode)
        let index = number - 1

        if let manualAnimeID = manualDanDanAnimeID {
            let standardID = manualAnimeID * 10_000 + number
            if let match = manualDanDanEpisodes.first(where: { $0.episodeID == standardID }) {
                if let cleaned = Self.cleanedEpisodeTitle(match.episodeTitle, episode: number) { return cleaned }
            }
            if manualDanDanEpisodes.indices.contains(index) {
                if let cleaned = Self.cleanedEpisodeTitle(manualDanDanEpisodes[index].episodeTitle, episode: number) { return cleaned }
            }
        }

        let autoEpisodes = danmakuEpisodes.isEmpty ? (DanmakuAPI.cachedEpisodes(bangumiID: bangumiID) ?? []) : danmakuEpisodes
        if !autoEpisodes.isEmpty {
            if let match = autoEpisodes.first(where: { $0.episodeID % 10_000 == number }) {
                if let cleaned = Self.cleanedEpisodeTitle(match.episodeTitle, episode: number) { return cleaned }
            }
            if autoEpisodes.indices.contains(index) {
                if let cleaned = Self.cleanedEpisodeTitle(autoEpisodes[index].episodeTitle, episode: number) { return cleaned }
            }
        }

        if let bangumiEpisodes = BangumiSubjectCache.shared.episodes(for: bangumiID),
           let episode = bangumiEpisodes.first(where: { $0.type == 0 && (Int($0.ep) == number || Int($0.sort) == number) }) {
            let translated = episode.nameCn.trimmingCharacters(in: .whitespacesAndNewlines)
            if !translated.isEmpty { return translated }
            let original = episode.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !original.isEmpty { return original }
        }
        return nil
    }

    private static func cleanedEpisodeTitle(_ raw: String, episode: Int) -> String? {
        var title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        // 弹幕接口的标题常带「第11话」「第11集」「11 」前缀，去掉后再统一拼接集数。
        let prefixes = [
            "^第\\s*0*\(episode)\\s*[话話集回]\\s*[:：·\\-]?\\s*",
            "^0*\(episode)\\s*[话話集回]\\s*[:：·\\-]?\\s*",
            "^0*\(episode)\\s+",
        ]
        for pattern in prefixes {
            if let range = title.range(of: pattern, options: .regularExpression) {
                title = String(title[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        return title.isEmpty ? nil : title
    }

    private func resetDanmaku() {
        danmakuComments = []
        danmakuStatus = .idle
        danmakuMessage = nil
        danmakuEpisodes = []
    }

    private func appendLog(_ line: String) {
        logLines.append(line)
        if logLines.count > 200 { logLines.removeFirst(logLines.count - 200) }
    }
}
