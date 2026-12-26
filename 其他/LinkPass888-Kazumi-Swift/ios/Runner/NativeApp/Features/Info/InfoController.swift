import Foundation
import Observation

@MainActor
@Observable
final class InfoController {
    private(set) var item: BangumiItem
    private(set) var episodes: [BangumiEpisode] = []
    private(set) var isLoadingDetail = false
    private(set) var isLoadingEpisodes = false

    var sourceGroups: [SourceGroup] {
        let fallback = defaultKeyword
        return plugins.pluginList.map { plugin in
            SourceGroup(
                name: plugin.name,
                status: searchService.status(for: plugin.name) ?? .pending,
                results: searchService.responses(for: plugin.name),
                keyword: sourceKeywords[plugin.name] ?? fallback
            )
        }
    }
    private(set) var isSearchingSources = false

    func sourceGroup(named name: String) -> SourceGroup {
        SourceGroup(
            name: name,
            status: searchService.status(for: name) ?? .pending,
            results: searchService.responses(for: name),
            keyword: sourceKeywords[name] ?? defaultKeyword
        )
    }

    var sourceExpanded: Set<String> = []

    private var hasSearchedSources = false

    func plugin(named name: String) -> Plugin? {
        plugins.plugin(named: name)
    }

    let searchService: PluginSearchService
    private let plugins: PluginsController

    var installedRules: [Plugin] { plugins.pluginList }
    private var sourceKeywords: [String: String] = [:]

    private var defaultKeyword: String { item.nameCn.isEmpty ? item.name : item.nameCn }
    struct SourceGroup: Identifiable, Sendable {
        var id: String { name }
        var name: String
        var status: PluginSearchStatus
        var results: [SearchItem]
        var keyword: String

        var statusLabel: String {
            switch status {
            case .pending: String(localized: "检索中…")
            case .success: results.isEmpty ? String(localized: "无结果") : String(localized: "\(String(describing: results.count)) 个结果")
            case .noResult: String(localized: "无结果")
            case .error: String(localized: "检索失败")
            case .captcha: String(localized: "需要验证")
            }
        }

        var hasResults: Bool { status == .success && !results.isEmpty }
    }

    init(item: BangumiItem, plugins: PluginsController) {
        self.item = item
        self.plugins = plugins
        self.searchService = PluginSearchService(plugins: plugins)
    }

    var needsDetailRefresh: Bool {
        item.summary.isEmpty
            || item.votes <= 0
            || item.votesCount.count < 10
            || BangumiSubjectCache.shared.needsInfoRefresh(item.id)
    }

    func applyCachedEpisodes() {
        guard episodes.isEmpty,
              let cached = BangumiSubjectCache.shared.episodes(for: item.id)
        else { return }
        episodes = cached
    }

    func replaceEpisodes(_ newEpisodes: [BangumiEpisode]) {
        episodes = newEpisodes
    }

    func applyCachedItemIfNeeded() {
        guard item.summary.isEmpty,
              let cached = BangumiSubjectCache.shared.item(for: item.id)
        else { return }
        item = cached
    }

    func loadDetailIfNeeded() async {
        guard needsDetailRefresh, !isLoadingDetail else { return }
        isLoadingDetail = true
        defer { isLoadingDetail = false }
        if let refreshed = await BangumiAPI.info(id: item.id) {
            item = refreshed
        }
    }

    func loadEpisodes() async {
        applyCachedEpisodes()
        guard !isLoadingEpisodes else { return }
        if !episodes.isEmpty, !BangumiSubjectCache.shared.needsEpisodesRefresh(item.id) { return }
        isLoadingEpisodes = true
        defer { isLoadingEpisodes = false }
        let loaded = await BangumiAPI.episodes(subjectID: item.id)
        if !loaded.isEmpty || episodes.isEmpty {
            episodes = loaded
        }
    }

    // MARK: - 详情页分标签

    private(set) var comments: [BangumiCommentItem] = []
    private(set) var commentsTotal = 0
    private(set) var isLoadingComments = false

    private(set) var characters: [BangumiCharacterItem] = []
    private(set) var isLoadingCharacters = false

    private(set) var staff: [BangumiStaffItem] = []
    private(set) var isLoadingStaff = false

    private(set) var relations: [BangumiRelationItem] = []
    private(set) var isLoadingRelations = false

    func loadComments() async {
        guard !isLoadingComments, comments.isEmpty else { return }
        isLoadingComments = true
        defer { isLoadingComments = false }
        let page = await BangumiAPI.comments(subjectID: item.id)
        comments = page.items
        commentsTotal = page.total
    }

    func loadCharacters() async {
        guard !isLoadingCharacters, characters.isEmpty else { return }
        isLoadingCharacters = true
        defer { isLoadingCharacters = false }
        characters = await BangumiAPI.characters(subjectID: item.id)
    }

    func loadStaff() async {
        guard !isLoadingStaff, staff.isEmpty else { return }
        isLoadingStaff = true
        defer { isLoadingStaff = false }
        staff = await BangumiAPI.staff(subjectID: item.id)
    }

    func loadRelations() async {
        guard !isLoadingRelations, relations.isEmpty else { return }
        isLoadingRelations = true
        defer { isLoadingRelations = false }
        relations = await RelatedAnimeChain.resolve(currentSubjectID: item.id) { @Sendable subjectID in
            await BangumiAPI.relations(subjectID: subjectID)
        }
    }

    // MARK: - 放送时刻

    var airTime: String? {
        BangumiAirTimeService.shared.airTime(for: item.id)
    }

    func loadAirTime() async {
        await BangumiAirTimeService.shared.ensureLoaded(
            subjectID: item.id,
            airDate: item.airDate
        )
    }

    // MARK: - 吐槽

    private(set) var isPostingComment = false

    func postComment(_ text: String, type: CollectType) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isPostingComment else { return false }
        isPostingComment = true
        defer { isPostingComment = false }
        let ok = await BangumiAPI.updateCollection(
            subjectID: item.id,
            type: type,
            comment: trimmed
        )
        guard ok else { return false }
        comments = []
        commentsTotal = 0
        await loadComments()
        return true
    }

    // MARK: - 选源

    func searchAllSources() async {
        guard !plugins.pluginList.isEmpty else { return }
        guard !hasSearchedSources else { return }
        hasSearchedSources = true
        sourceKeywords = [:]
        isSearchingSources = true
        await searchService.queryAllSource(defaultKeyword)
        isSearchingSources = false
    }

    func closeSourceSearch() {
        searchService.cancel()
        isSearchingSources = false
        hasSearchedSources = false
        sourceExpanded = []
    }

    func retrySource(_ name: String, keyword: String? = nil) async {
        let resolved = (keyword ?? sourceKeywords[name] ?? defaultKeyword)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !resolved.isEmpty else { return }
        sourceKeywords[name] = resolved
        await searchService.querySource(resolved, pluginName: name)
    }

    func searchSourceWithAlias(_ alias: String, pluginName: String) async {
        let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await retrySource(pluginName, keyword: trimmed)
    }

    var aliases: [String] { item.alias }
}

struct BangumiEpisode: Identifiable, Hashable, Sendable {
    var id: Int
    var sort: Double
    var ep: Double
    var type: Int
    var name: String
    var nameCn: String
    var airdate: String

    var displayName: String {
        let translated = nameCn.trimmingCharacters(in: .whitespacesAndNewlines)
        if !translated.isEmpty { return translated }
        let original = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return original.isEmpty ? String(localized: "第 \(String(describing: Int(sort))) 集") : original
    }

    static func fromJSON(_ json: JSONValue) -> BangumiEpisode {
        BangumiEpisode(
            id: json["id"].intValue ?? 0,
            sort: json["sort"].doubleValue ?? 0,
            ep: json["ep"].doubleValue ?? 0,
            type: json["type"].intValue ?? 0,
            name: json["name"].stringValue ?? "",
            nameCn: json["name_cn"].stringValue ?? "",
            airdate: json["airdate"].stringValue ?? ""
        )
    }
}

extension Array where Element == BangumiEpisode {
    func airedCount(today: String = AnimeSeason.format(Date())) -> Int {
        let main = filter { $0.type == 0 }
        let pool = main.isEmpty ? self : main
        return pool.filter { episode in
            let airdate = episode.airdate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !airdate.isEmpty else { return false }
            return airdate <= today
        }.count
    }

    var totalEpisodeCount: Int {
        let main = filter { $0.type == 0 }
        let pool = main.isEmpty ? self : main
        return pool.map { Int($0.sort) }.max() ?? count
    }
}
