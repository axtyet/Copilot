import Foundation
import Observation
import UIKit

private actor DownloadPersistenceActor {
    func writeSnapshot(_ snapshot: [DownloadRecord], to storeURL: URL) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? FileManager.default.createDirectory(
            at: storeURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: storeURL, options: .atomic)
    }
}

@MainActor
private final class ResolveConcurrencyLimiter {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
        let cancelToken: UUID
        let cancellation: CancellationFlag
    }

    private let maxConcurrent: Int
    private var activeCount = 0
    private var waiters: [Waiter] = []

    init(maxConcurrent: Int) {
        self.maxConcurrent = max(1, maxConcurrent)
    }

    func acquire(cancellation: CancellationFlag) async throws {
        if cancellation.isCancelled || Task.isCancelled {
            throw DownloadError.cancelled
        }
        if activeCount < maxConcurrent {
            activeCount += 1
            return
        }

        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if cancellation.isCancelled || Task.isCancelled {
                    continuation.resume(throwing: DownloadError.cancelled)
                    return
                }
                if activeCount < maxConcurrent {
                    activeCount += 1
                    continuation.resume()
                    return
                }
                let token = cancellation.addCancelHandler { [weak self] in
                    Task { @MainActor in
                        self?.cancelWaiter(id: waiterID)
                    }
                }
                waiters.append(Waiter(
                    id: waiterID,
                    continuation: continuation,
                    cancelToken: token,
                    cancellation: cancellation
                ))
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                self?.cancelWaiter(id: waiterID)
            }
        }
    }

    func release() {
        while !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.cancellation.removeCancelHandler(next.cancelToken)
            if next.cancellation.isCancelled {
                next.continuation.resume(throwing: DownloadError.cancelled)
                continue
            }
            next.continuation.resume()
            return
        }
        activeCount = max(0, activeCount - 1)
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.cancellation.removeCancelHandler(waiter.cancelToken)
        waiter.continuation.resume(throwing: DownloadError.cancelled)
    }
}

@MainActor
@Observable
final class DownloadCenter {
    @MainActor
    @Observable
    final class EpisodeProgressState {
        var progress: Double
        var downloadedBytes: Int64
        var totalBytes: Int64

        init(progress: Double = 0, downloadedBytes: Int64 = 0, totalBytes: Int64 = 0) {
            self.progress = progress
            self.downloadedBytes = downloadedBytes
            self.totalBytes = totalBytes
        }
    }

    private(set) var records: [DownloadRecord] = []

    private(set) var activeNumbers: [String: Set<Int>] = [:]

    var failureNotice: String?

    @ObservationIgnored private var progressStates: [String: EpisodeProgressState] = [:]
    @ObservationIgnored private let persistenceActor = DownloadPersistenceActor()
    @ObservationIgnored private let engine = DownloadEngine()

    private let resolver = EpisodeMediaResolver()
    @ObservationIgnored private let resolveLimiter = ResolveConcurrencyLimiter(maxConcurrent: 2)
    private let directory: DownloadDirectoryStore
    private let plugins: PluginsController?
    private let settings: SettingsStore

    private var queue: [QueueItem] = []
    private var activeEpisodeCount = 0
    private var cancellationFlags: [String: CancellationFlag] = [:]
    private var cancelledBeforeStart = Set<String>()
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var lastProgressPersistUptime: TimeInterval = 0
    @ObservationIgnored private var resignActiveObserver: NSObjectProtocol?

    private struct QueueItem: Equatable, Sendable, Identifiable {
        var recordKey: String
        var episodeNumber: Int

        var id: String { "\(recordKey)#\(episodeNumber)" }
    }

    init(directory: DownloadDirectoryStore, plugins: PluginsController?, settings: SettingsStore) {
        self.directory = directory
        self.plugins = plugins
        self.settings = settings
        load()
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.flushPersistIfDownloading()
            }
        }
    }

    // MARK: - 查询

    func episode(recordKey: String, number: Int) -> DownloadEpisode? {
        records.first { $0.id == recordKey }?.episodes.first { $0.number == number }
    }

    func record(bangumiID: Int, pluginName: String, road: Int) -> DownloadRecord? {
        records.first { $0.id == DownloadRecord.key(bangumiID: bangumiID, pluginName: pluginName, road: road) }
    }

    func downloadedNumbers(recordKey: String) -> Set<Int> {
        guard let record = records.first(where: { $0.id == recordKey }) else { return [] }
        return Set(record.episodes.filter(\.isPlayableOffline).map(\.number))
    }

    func downloadingNumbers(recordKey: String) -> Set<Int> {
        activeNumbers[recordKey] ?? []
    }

    func queuedNumbers(recordKey: String) -> Set<Int> {
        Set(queue.filter { $0.recordKey == recordKey }.map(\.episodeNumber))
    }

    private func queuedNumbersByRecord() -> [String: Set<Int>] {
        var result: [String: Set<Int>] = [:]
        for item in queue {
            result[item.recordKey, default: []].insert(item.episodeNumber)
        }
        return result
    }

    nonisolated static func episodeKey(recordKey: String, number: Int) -> String {
        "\(recordKey)#\(number)"
    }

    func progressState(recordKey: String, episode: DownloadEpisode) -> EpisodeProgressState {
        let key = Self.episodeKey(recordKey: recordKey, number: episode.number)
        if let existing = progressStates[key] {
            return existing
        }
        let state = EpisodeProgressState(
            progress: episode.progress,
            downloadedBytes: episode.downloadedBytes,
            totalBytes: episode.totalBytes
        )
        progressStates[key] = state
        return state
    }

    func liteStatus(recordKey: String, number: Int) -> DownloadLiteStatus {
        if let episode = episode(recordKey: recordKey, number: number) {
            if episode.isPlayableOffline { return .downloaded }
            if episode.status == .failed { return .failed }
            if episode.status == .completed && episode.fileName == nil { return .normal }
            let key = Self.episodeKey(recordKey: recordKey, number: number)
            let liveProgress = progressStates[key]?.progress ?? episode.progress
            return .downloading(liveProgress)
        }
        if queuedNumbers(recordKey: recordKey).contains(number) { return .downloading(0) }
        return .normal
    }

    // MARK: - 加入 / 取消 / 删除

    func enqueue(
        bangumiID: Int,
        title: String,
        coverURL: String,
        pluginName: String,
        road: Int,
        itemSource: String = "",
        episodes: [(number: Int, title: String, pageURL: String)]
    ) {
        guard !episodes.isEmpty else { return }
        let key = DownloadRecord.key(bangumiID: bangumiID, pluginName: pluginName, road: road)
        var record = records.first { $0.id == key } ?? DownloadRecord(
            bangumiID: bangumiID,
            title: title,
            coverURL: coverURL,
            pluginName: pluginName,
            road: road,
            episodes: [],
            createdAt: Date()
        )

        if !itemSource.isEmpty { record.itemSource = itemSource }

        var queued = queuedNumbers(recordKey: key)
        var added: [QueueItem] = []
        for item in episodes {
            if let index = record.episodes.firstIndex(where: { $0.number == item.number }) {
                let existing = record.episodes[index]
                if existing.isPlayableOffline || existing.status.isActive { continue }
                if queued.contains(item.number) { continue }
                cancelledBeforeStart.remove("\(key)#\(item.number)")
                if existing.status != .paused {
                    record.episodes[index].progress = 0
                    record.episodes[index].downloadedBytes = 0
                    record.episodes[index].totalBytes = 0
                    syncProgressState(recordKey: key, number: item.number, progress: 0, downloadedBytes: 0, totalBytes: 0)
                }
                record.episodes[index].status = .pending
                record.episodes[index].errorMessage = nil
            } else {
                if queued.contains(item.number) { continue }
                record.episodes.append(DownloadEpisode(
                    number: item.number,
                    title: item.title,
                    pageURL: item.pageURL,
                    status: .pending
                ))
            }
            queued.insert(item.number)
            added.append(QueueItem(recordKey: key, episodeNumber: item.number))
        }

        guard !added.isEmpty else { return }
        record.episodes.sort { $0.number < $1.number }
        upsert(record)
        queue.append(contentsOf: added)
        KazumiLogBuffer.network("加入下载 \(added.count) 集（\(pluginName) 线路 \(road)）")
        persist()
        pump()
    }

    var hasStartableEpisodes: Bool {
        let queuedByRecord = queuedNumbersByRecord()
        for record in records {
            let active = activeNumbers[record.id] ?? []
            let queued = queuedByRecord[record.id] ?? []
            for episode in record.episodes {
                switch episode.status {
                case .paused, .failed:
                    return true
                case .completed where episode.fileName == nil:
                    return true
                case .pending where !active.contains(episode.number) && !queued.contains(episode.number):
                    return true
                default:
                    break
                }
            }
        }
        return false
    }

    var hasActiveEpisodes: Bool {
        if !queue.isEmpty { return true }
        return records.contains { record in
            record.episodes.contains { $0.status.isActive }
        }
    }

    func startAll() {
        var didChange = false
        let queuedByRecord = queuedNumbersByRecord()
        for record in records {
            let active = activeNumbers[record.id] ?? []
            let queued = queuedByRecord[record.id] ?? []
            var toEnqueue: [(number: Int, title: String, pageURL: String)] = []

            for episode in record.episodes {
                switch episode.status {
                case .paused, .failed:
                    toEnqueue.append((episode.number, episode.title, episode.pageURL))
                case .completed where episode.fileName == nil:
                    toEnqueue.append((episode.number, episode.title, episode.pageURL))
                case .pending where !active.contains(episode.number) && !queued.contains(episode.number):
                    let item = QueueItem(recordKey: record.id, episodeNumber: episode.number)
                    cancelledBeforeStart.remove(item.id)
                    queue.append(item)
                    didChange = true
                default:
                    break
                }
            }

            if !toEnqueue.isEmpty {
                enqueue(
                    bangumiID: record.bangumiID,
                    title: record.title,
                    coverURL: record.coverURL,
                    pluginName: record.pluginName,
                    road: record.road,
                    itemSource: record.itemSource,
                    episodes: toEnqueue
                )
            }
        }
        if didChange {
            persist()
        }
        pump()
    }

    func pauseAll() {
        for item in queue {
            cancelledBeforeStart.insert(item.id)
        }
        queue.removeAll()

        for flag in cancellationFlags.values {
            flag.cancel()
        }

        var modified = false
        for recordIndex in records.indices {
            let recordKey = records[recordIndex].id
            var episodes = records[recordIndex].episodes
            var recordChanged = false
            for index in episodes.indices where episodes[index].status.isActive {
                syncProgressToEpisode(&episodes[index], recordKey: recordKey)
                episodes[index].status = .paused
                recordChanged = true
            }
            if recordChanged {
                records[recordIndex].episodes = episodes
                modified = true
            }
        }
        if modified {
            persist()
        }
    }

    func cancel(recordKey: String, numbers: [Int]) {
        let targets = Set(numbers)
        for item in queue where item.recordKey == recordKey && targets.contains(item.episodeNumber) {
            cancelledBeforeStart.insert(item.id)
        }
        queue.removeAll { $0.recordKey == recordKey && targets.contains($0.episodeNumber) }

        for number in targets {
            let id = "\(recordKey)#\(number)"
            cancellationFlags[id]?.cancel()
        }

        updateMany(recordKey: recordKey, numbers: targets) { episodes, number in
            guard let index = episodes.firstIndex(where: { $0.number == number }) else { return }
            if episodes[index].status.isActive {
                syncProgressToEpisode(&episodes[index], recordKey: recordKey)
                episodes[index].status = .paused
            }
        }
        persist()
        pump()
    }

    func clearFailures(recordKey: String) {
        guard let index = records.firstIndex(where: { $0.id == recordKey }) else { return }
        let failedNumbers = Set(records[index].episodes.filter { $0.status == .failed }.map(\.number))
        guard !failedNumbers.isEmpty else { return }
        records[index].episodes.removeAll { $0.status == .failed }
        removeProgressStates(recordKey: recordKey, numbers: failedNumbers)
        if records[index].episodes.isEmpty {
            records.remove(at: index)
        }
        persist()
    }

    func removeRecord(_ record: DownloadRecord) {
        cancel(recordKey: record.id, numbers: record.episodes.map(\.number))
        let foldersToRemove = recordFolders(for: record).filter {
            !isFolderReferenced($0, excluding: record.id)
        }
        records.removeAll { $0.id == record.id }
        activeNumbers[record.id] = nil
        removeProgressStates(recordKey: record.id)
        persist()

        if !foldersToRemove.isEmpty {
            Task {
                await Self.removeFolders(foldersToRemove)
            }
        }
    }

    nonisolated private static func removeFolders(_ folders: [URL]) async {
        for folder in folders {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    nonisolated private static func removeEpisodeFiles(
        _ deletionTasks: [(folders: [URL], fileName: String?, number: Int)]
    ) async {
        var listings: [String: [URL]] = [:]
        for task in deletionTasks {
            for folder in task.folders {
                let items: [URL]
                if let cached = listings[folder.path] {
                    items = cached
                } else {
                    items = (try? FileManager.default.contentsOfDirectory(
                        at: folder,
                        includingPropertiesForKeys: nil
                    )) ?? []
                    listings[folder.path] = items
                }
                if let file = task.fileName {
                    try? FileManager.default.removeItem(at: folder.appending(path: file))
                }
                let danmakuURL = folder.appending(path: "ep-\(task.number).danmaku.json")
                try? FileManager.default.removeItem(at: danmakuURL)
                Self.removeSegments(in: folder, prefix: "ep-\(task.number)", items: items)
            }
        }
    }

    func removeEpisode(recordKey: String, number: Int) {
        removeEpisodes(recordKey: recordKey, numbers: [number])
    }

    func removeAllRecords() {
        let keys = records.map(\.id)
        for key in keys {
            if let record = records.first(where: { $0.id == key }) {
                removeRecord(record)
            }
        }
        records.removeAll()
        activeNumbers.removeAll()
        cancelledBeforeStart.removeAll()
        progressStates.removeAll()
        persist()
    }

    func totalBytes() async -> Int64 {
        var seen = Set<String>()
        let uniqueFolders = records
            .flatMap { recordFolders(for: $0) }
            .filter { seen.insert($0.path).inserted }
        return await Self.totalBytes(folders: uniqueFolders)
    }

    nonisolated private static func totalBytes(folders: [URL]) async -> Int64 {
        var total: Int64 = 0
        for folder in folders {
            let url = URL(filePath: folder.path)
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey]),
                  values.isDirectory == true,
                  let files = try? FileManager.default.contentsOfDirectory(
                    at: url,
                    includingPropertiesForKeys: [.fileSizeKey],
                    options: [.skipsHiddenFiles]
                  )
            else { continue }
            for file in files {
                guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { continue }
                total += Int64(size)
            }
        }
        return total
    }

    func removeEpisodes(recordKey: String, numbers: [Int]) {
        guard let record = records.first(where: { $0.id == recordKey }), !numbers.isEmpty else { return }
        let targetSet = Set(numbers)
        let targets = record.episodes.filter { targetSet.contains($0.number) }
        let deletionTasks: [(folders: [URL], fileName: String?, number: Int)] = targets.map { episode in
            (folders: folders(for: record, episode: episode), fileName: episode.fileName, number: episode.number)
        }

        cancel(recordKey: recordKey, numbers: numbers)
        updateMany(recordKey: recordKey, numbers: targetSet, persistNow: false) { episodes, number in
            episodes.removeAll { $0.number == number }
        }
        removeProgressStates(recordKey: recordKey, numbers: targetSet)

        if let updated = records.first(where: { $0.id == recordKey }), updated.episodes.isEmpty {
            removeRecord(updated)
        } else {
            persist()
        }

        if !deletionTasks.isEmpty {
            Task {
                await Self.removeEpisodeFiles(deletionTasks)
            }
        }
    }

    func localURL(recordKey: String, number: Int) -> URL? {
        guard let record = records.first(where: { $0.id == recordKey }),
              let episode = record.episodes.first(where: { $0.number == number }),
              let file = episode.fileName
        else { return nil }
        for folder in folders(for: record, episode: episode) {
            let url = folder.appending(path: file)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    func localURL(bangumiID: Int, pluginName: String, number: Int) -> URL? {
        for record in records where record.bangumiID == bangumiID && record.pluginName == pluginName {
            if let url = localURL(recordKey: record.id, number: number) { return url }
        }
        return nil
    }

    func downloadedNumbers(bangumiID: Int, pluginName: String) -> [Int] {
        var numbers: Set<Int> = []
        for record in records where record.bangumiID == bangumiID && record.pluginName == pluginName {
            for episode in record.episodes where localURL(recordKey: record.id, number: episode.number) != nil {
                numbers.insert(episode.number)
            }
        }
        return numbers.sorted()
    }

    func isEpisodeIncomplete(bangumiID: Int, pluginName: String, number: Int) -> Bool {
        for record in records where record.bangumiID == bangumiID && record.pluginName == pluginName {
            guard let episode = record.episodes.first(where: { $0.number == number }) else { continue }
            if !episode.isPlayableOffline { return true }
        }
        return false
    }

    // MARK: - 调度

    private func pump() {
        let limit = max(1, min(5, settings.downloadParallelEpisodes))

        while activeEpisodeCount < limit, !queue.isEmpty {
            let item = queue.removeFirst()
            if cancelledBeforeStart.remove(item.id) != nil { continue }
            guard let record = records.first(where: { $0.id == item.recordKey }),
                  let episode = record.episodes.first(where: { $0.number == item.episodeNumber })
            else { continue }

            let flag = CancellationFlag()
            cancellationFlags[item.id] = flag
            activeNumbers[item.recordKey, default: []].insert(item.episodeNumber)
            activeEpisodeCount += 1
            beginBackgroundTaskIfNeeded()

            Task { [weak self] in
                guard let self else { return }
                await self.run(item: item, record: record, episode: episode, cancellation: flag)
                self.activeEpisodeCount -= 1
                self.pump()
                if self.activeEpisodeCount == 0, self.queue.isEmpty {
                    self.endBackgroundTaskIfNeeded()
                }
            }
        }
        if activeEpisodeCount == 0, queue.isEmpty {
            endBackgroundTaskIfNeeded()
        }
    }

    private func beginBackgroundTaskIfNeeded() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "KazumiDownload") { [weak self] in
            Task { @MainActor in
                self?.endBackgroundTaskIfNeeded()
            }
        }
    }

    private func endBackgroundTaskIfNeeded() {
        guard backgroundTaskID != .invalid else { return }
        let id = backgroundTaskID
        backgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    private func run(
        item: QueueItem,
        record: DownloadRecord,
        episode: DownloadEpisode,
        cancellation: CancellationFlag
    ) async {
        defer {
            cancellationFlags[item.id] = nil
            activeNumbers[item.recordKey]?.remove(item.episodeNumber)
            if activeNumbers[item.recordKey]?.isEmpty == true {
                activeNumbers[item.recordKey] = nil
            }
        }

        do {
            try await process(item: item, record: record, episode: episode, cancellation: cancellation)
        } catch {
            let wasCancelled = cancellation.isCancelled
                || error is CancellationError
                || (error as? DownloadEngineError) == .cancelled
                || (error as? DownloadError).map { if case .cancelled = $0 { return true } else { return false } } == true
            if wasCancelled {
                update(item) { episode in
                    syncProgressToEpisode(&episode, recordKey: item.recordKey)
                    episode.status = .paused
                }
            } else {
                update(item) { episode in
                    syncProgressToEpisode(&episode, recordKey: item.recordKey)
                    episode.status = .failed
                    episode.errorMessage = error.localizedDescription
                }
                let title = episode.title.isEmpty ? String(localized: "第 \(String(describing: item.episodeNumber)) 集") : episode.title
                failureNotice = String(localized: "「\(String(describing: title))」下载失败：\(String(describing: error.localizedDescription))")
                KazumiLogBuffer.network("下载失败：第 \(item.episodeNumber) 集 \(error.localizedDescription)")
            }
            persist()
        }
    }

    private func process(
        item: QueueItem,
        record: DownloadRecord,
        episode: DownloadEpisode,
        cancellation: CancellationFlag
    ) async throws {
        guard let plugin = plugins?.plugin(named: record.pluginName) else {
            throw DownloadError.pluginMissing(record.pluginName)
        }

        var mediaURL = episode.mediaURL
        if mediaURL.isEmpty {
            update(item) { $0.status = .resolving }
            persist()

            let resolved = try await resolveWithLimit(
                pageURL: episode.pageURL,
                useLegacyParser: plugin.useLegacyParser,
                pluginName: record.pluginName,
                cancellation: cancellation
            )
            mediaURL = resolved.url
            let isLocalPlaylist = (mediaURL.hasPrefix("/") && !mediaURL.hasPrefix("//"))
                || URL(string: mediaURL)?.isFileURL == true
            update(item) { $0.mediaURL = isLocalPlaylist ? "" : mediaURL }
            persist()
            if cancellation.isCancelled { throw DownloadError.cancelled }
        }

        update(item) { $0.status = .downloading }

        let folder = folderURL(for: record, episode: episode)
        let referer = plugin.referer.isEmpty ? plugin.baseUrl : plugin.referer
        let loginUA = PluginCookieStore.shared.userAgent(for: record.pluginName)
        let userAgent = (loginUA?.isEmpty == false ? loginUA! : plugin.userAgent)
        let pluginName = record.pluginName
        let epPrefix = "ep-\(item.episodeNumber)"
        let target = try await engine.download(
            mediaURL: mediaURL,
            referer: referer,
            userAgent: userAgent,
            cookieForURL: { url in
                let header = PluginCookieStore.shared.cookieHeader(pluginName: pluginName, url: url.absoluteString)
                return header.isEmpty ? nil : header
            },
            to: folder,
            baseName: epPrefix,
            segmentConcurrency: settings.downloadParallelSegments,
            cancellation: cancellation,
            onProgress: { [weak self] progress in
                Task { @MainActor in
                    self?.applyProgress(item: item, progress: progress)
                }
            }
        )

        let size = await Self.episodeBytes(folder: folder, prefix: epPrefix, target: target)
        syncProgressState(
            recordKey: item.recordKey,
            number: item.episodeNumber,
            progress: 1,
            downloadedBytes: size,
            totalBytes: size
        )
        update(item) { episode in
            episode.status = .completed
            episode.progress = 1
            episode.fileName = target.lastPathComponent
            episode.directoryPath = folder.path
            episode.downloadedBytes = size
            episode.totalBytes = size
            episode.updatedAt = Date()
        }
        persist()
        KazumiLogBuffer.network("下载完成：第 \(item.episodeNumber) 集 \(size / 1024 / 1024) MB")

        if record.bangumiID > 0 {
            let episodeNum = item.episodeNumber
            let bangumiID = record.bangumiID
            Task(priority: .utility) {
                let result = await DanmakuAPI.fetch(bangumiID: bangumiID, episode: episodeNum)
                if case .success(let comments) = result, !comments.isEmpty {
                    let fileURL = folder.appending(path: "ep-\(episodeNum).danmaku.json")
                    if let data = try? JSONEncoder().encode(comments) {
                        try? data.write(to: fileURL, options: .atomic)
                        KazumiLogBuffer.storage("离线弹幕下载成功：第 \(episodeNum) 集保存 \(comments.count) 条弹幕")
                    }
                }
            }
        }
    }

    private func resolveWithLimit(
        pageURL: String,
        useLegacyParser: Bool,
        pluginName: String,
        cancellation: CancellationFlag
    ) async throws -> EpisodeMediaResolver.Result {
        try await resolveLimiter.acquire(cancellation: cancellation)
        defer { resolveLimiter.release() }
        return try await resolver.resolve(
            pageURL: pageURL,
            useLegacyParser: useLegacyParser,
            pluginName: pluginName,
            cancellation: cancellation
        )
    }

    nonisolated private static func episodeBytes(folder: URL, prefix: String, target: URL) async -> Int64 {
        let targetSize = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int64) ?? 0
        guard target.pathExtension == "m3u8" else { return targetSize }
        let items = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.fileSizeKey]
        )) ?? []
        var total = targetSize
        for item in items where item.lastPathComponent.hasPrefix(prefix + "-") {
            total += (try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { Int64($0) } ?? 0
        }
        return total
    }

    // MARK: - 记录读写

    private func applyProgress(item: QueueItem, progress: DownloadProgress) {
        guard activeNumbers[item.recordKey]?.contains(item.episodeNumber) == true,
              let episode = episode(recordKey: item.recordKey, number: item.episodeNumber),
              episode.status == .downloading || episode.status == .resolving
        else { return }

        if let totalSegments = progress.totalSegments, totalSegments > 0,
           episode.totalSegments != totalSegments,
           let rIndex = records.firstIndex(where: { $0.id == item.recordKey }),
           let eIndex = records[rIndex].episodes.firstIndex(where: { $0.number == item.episodeNumber }) {
            records[rIndex].episodes[eIndex].totalSegments = totalSegments
            persist()
        }

        let state = progressState(recordKey: item.recordKey, episode: episode)
        if progress.receivedBytes > 0 || state.downloadedBytes == 0 {
            state.downloadedBytes = progress.receivedBytes
        }
        if progress.totalBytes > 0 {
            state.totalBytes = progress.totalBytes
        }
        if progress.fraction >= 0 {
            state.progress = min(1, progress.fraction)
        }

        let now = ProcessInfo.processInfo.systemUptime
        if now - lastProgressPersistUptime >= 2.0 {
            lastProgressPersistUptime = now
            persist()
        }
    }

    private func syncProgressToEpisode(_ episode: inout DownloadEpisode, recordKey: String) {
        let key = Self.episodeKey(recordKey: recordKey, number: episode.number)
        guard let state = progressStates[key] else { return }
        episode.progress = state.progress
        episode.downloadedBytes = state.downloadedBytes
        episode.totalBytes = state.totalBytes
    }

    private func syncProgressState(
        recordKey: String,
        number: Int,
        progress: Double,
        downloadedBytes: Int64,
        totalBytes: Int64
    ) {
        let key = Self.episodeKey(recordKey: recordKey, number: number)
        guard let state = progressStates[key] else { return }
        state.progress = progress
        state.downloadedBytes = downloadedBytes
        state.totalBytes = totalBytes
    }

    private func removeProgressStates(recordKey: String, numbers: Set<Int>? = nil) {
        if let numbers {
            for number in numbers {
                progressStates.removeValue(forKey: Self.episodeKey(recordKey: recordKey, number: number))
            }
        } else {
            let prefix = "\(recordKey)#"
            progressStates = progressStates.filter { !$0.key.hasPrefix(prefix) }
        }
    }

    private func snapshotRecordsWithLiveProgress() -> [DownloadRecord] {
        guard !progressStates.isEmpty else { return records }
        return records.map { record in
            var copy = record
            for index in copy.episodes.indices {
                let key = Self.episodeKey(recordKey: copy.id, number: copy.episodes[index].number)
                if let state = progressStates[key] {
                    copy.episodes[index].progress = state.progress
                    copy.episodes[index].downloadedBytes = state.downloadedBytes
                    copy.episodes[index].totalBytes = state.totalBytes
                }
            }
            return copy
        }
    }

    private func upsert(_ record: DownloadRecord) {
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.insert(record, at: 0)
        }
    }

    private func update(_ item: QueueItem, persistNow: Bool = true, _ body: (inout DownloadEpisode) -> Void) {
        updateMany(recordKey: item.recordKey, numbers: [item.episodeNumber], persistNow: persistNow) { episodes, number in
            guard let index = episodes.firstIndex(where: { $0.number == number }) else { return }
            body(&episodes[index])
        }
    }

    private func updateMany(
        recordKey: String,
        numbers: Set<Int>,
        persistNow: Bool = true,
        _ body: (inout [DownloadEpisode], Int) -> Void
    ) {
        guard let recordIndex = records.firstIndex(where: { $0.id == recordKey }) else { return }
        var episodes = records[recordIndex].episodes
        for number in numbers {
            body(&episodes, number)
        }
        records[recordIndex].episodes = episodes
        if persistNow { persist() }
    }

    nonisolated private static func folderURL(for record: DownloadRecord, directoryURL: URL) -> URL {
        let name = "\(record.bangumiID)-\(record.pluginName)-\(record.road)"
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        return directoryURL.appending(path: name, directoryHint: .isDirectory)
    }

    nonisolated private static func legacyFolderURL(for record: DownloadRecord, directoryURL: URL) -> URL {
        let name = "\(record.bangumiID)-\(record.pluginName)"
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        return directoryURL.appending(path: name, directoryHint: .isDirectory)
    }

    nonisolated private static func rebaseSandboxPath(_ path: String) -> URL? {
        let docMarker = "/Documents/"
        if let range = path.range(of: docMarker) {
            let rel = String(path[range.upperBound...])
            let docRoot = AppEnvironment.downloadRoot.deletingLastPathComponent()
            return docRoot.appending(path: rel, directoryHint: .isDirectory)
        }
        let supportMarker = "/Application Support/Kazumi/"
        if let range = path.range(of: supportMarker) {
            let rel = String(path[range.upperBound...])
            return AppEnvironment.storageRoot.appending(path: rel, directoryHint: .isDirectory)
        }
        return nil
    }

    nonisolated private static func folders(
        for record: DownloadRecord,
        episode: DownloadEpisode,
        directoryURL: URL
    ) -> [URL] {
        var candidates: [URL] = []
        if let path = episode.directoryPath, !path.isEmpty {
            let exact = URL(fileURLWithPath: path, isDirectory: true)
            candidates.append(exact)
            if let rebased = rebaseSandboxPath(path) {
                candidates.append(rebased)
            }
        }
        let currentFolder = folderURL(for: record, directoryURL: directoryURL)
        let legacyFolder = legacyFolderURL(for: record, directoryURL: directoryURL)
        candidates.append(currentFolder)
        if currentFolder.path != legacyFolder.path {
            candidates.append(legacyFolder)
        }
        let folderName = currentFolder.lastPathComponent
        let legacyFolderName = legacyFolder.lastPathComponent
        for root in AppEnvironment.legacyDownloadRoots {
            candidates.append(root.appending(path: folderName, directoryHint: .isDirectory))
            if folderName != legacyFolderName {
                candidates.append(root.appending(path: legacyFolderName, directoryHint: .isDirectory))
            }
        }
        var seen = Set<String>()
        return candidates.filter { seen.insert($0.path).inserted }
    }

    private func folderURL(for record: DownloadRecord) -> URL {
        Self.folderURL(for: record, directoryURL: directory.directoryURL)
    }

    private func legacyFolderURL(for record: DownloadRecord) -> URL {
        Self.legacyFolderURL(for: record, directoryURL: directory.directoryURL)
    }

    private func folderURL(for record: DownloadRecord, episode: DownloadEpisode) -> URL {
        if let path = episode.directoryPath, !path.isEmpty {
            let original = URL(fileURLWithPath: path, isDirectory: true)
            if FileManager.default.fileExists(atPath: original.path) {
                return original
            }
            if let rebased = Self.rebaseSandboxPath(path), FileManager.default.fileExists(atPath: rebased.path) {
                return rebased
            }
        }
        return folderURL(for: record)
    }

    private func folders(for record: DownloadRecord, episode: DownloadEpisode) -> [URL] {
        Self.folders(for: record, episode: episode, directoryURL: directory.directoryURL)
    }

    private func recordFolders(for record: DownloadRecord) -> [URL] {
        var candidates = record.episodes.flatMap { folders(for: record, episode: $0) }
        candidates.append(folderURL(for: record))
        candidates.append(legacyFolderURL(for: record))
        var seen = Set<String>()
        return candidates.filter { seen.insert($0.path).inserted }
    }

    private func isFolderReferenced(_ folder: URL, excluding recordID: String) -> Bool {
        records.contains { other in
            guard other.id != recordID else { return false }
            if folderURL(for: other).path == folder.path || legacyFolderURL(for: other).path == folder.path {
                return true
            }
            return other.episodes.contains { $0.directoryPath == folder.path }
        }
    }

    nonisolated private static func removeSegments(in folder: URL, prefix: String, items: [URL]? = nil) {
        guard let items = items ?? (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil
        )) else { return }
        for item in items where item.lastPathComponent.hasPrefix(prefix + ".") || item.lastPathComponent.hasPrefix(prefix + "-") {
            try? FileManager.default.removeItem(at: item)
        }
    }

    // MARK: - 持久化

    nonisolated private static var storeURL: URL {
        AppEnvironment.storageRoot.appending(path: "downloads.json")
    }

    private struct MissingFileCheckResult: Sendable {
        struct AdoptedDirectory: Sendable {
            let recordID: String
            let episodeNumber: Int
            let directoryPath: String
        }

        struct RecoveredEpisode: Sendable {
            let recordID: String
            let episodeNumber: Int
            let fileName: String
            let directoryPath: String
            let size: Int64
        }

        struct DroppedEpisode: Sendable {
            let recordID: String
            let episodeNumber: Int
        }

        struct ReconciledPaused: Sendable {
            let recordID: String
            let episodeNumber: Int
            let progress: Double
            let downloadedBytes: Int64
        }

        var adoptedDirectories: [AdoptedDirectory] = []
        var recoveredEpisodes: [RecoveredEpisode] = []
        var droppedEpisodes: [DroppedEpisode] = []
        var reconciledPaused: [ReconciledPaused] = []
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.storeURL),
              let decoded = try? JSONDecoder().decode([DownloadRecord].self, from: data)
        else { return }
        records = decoded.map { record in
            var mutable = record
            for index in mutable.episodes.indices where mutable.episodes[index].status.isActive {
                mutable.episodes[index].status = .paused
            }
            return mutable
        }
        let snapshot = records
        let directoryURL = directory.directoryURL
        Task(priority: .utility) { [weak self] in
            let result = await Self.scanMissingFiles(records: snapshot, directoryURL: directoryURL)
            self?.applyMissingFileCheckResult(result)
        }
    }

    nonisolated private static func scanMissingFiles(
        records: [DownloadRecord],
        directoryURL: URL
    ) async -> MissingFileCheckResult {
        var result = MissingFileCheckResult()
        for record in records {
            for episode in record.episodes {
                if episode.status == .paused {
                    let candidateFolders = folders(for: record, episode: episode, directoryURL: directoryURL)
                    let segPrefixes = [
                        "ep-\(episode.number)-seg-",
                        "ep-\(episode.number)-audio-seg-"
                    ]
                    let initPrefixes = [
                        "ep-\(episode.number)-init.",
                        "ep-\(episode.number)-init-",
                        "ep-\(episode.number)-audio-init.",
                        "ep-\(episode.number)-audio-init-"
                    ]
                    var diskBytes: Int64 = 0
                    var diskSegments = 0
                    for folder in candidateFolders {
                        guard let urls = try? FileManager.default.contentsOfDirectory(
                            at: folder,
                            includingPropertiesForKeys: [.fileSizeKey],
                            options: [.skipsHiddenFiles]
                        ) else { continue }
                        var folderBytes: Int64 = 0
                        var folderSegs = 0
                        for url in urls {
                            let name = url.lastPathComponent
                            let isSeg = segPrefixes.contains { name.hasPrefix($0) }
                            let isInit = initPrefixes.contains { name.hasPrefix($0) }
                            guard isSeg || isInit else { continue }
                            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                            guard size > 0 else { continue }
                            folderBytes += size
                            if isSeg { folderSegs += 1 }
                        }
                        if folderBytes > diskBytes {
                            diskBytes = folderBytes
                            diskSegments = folderSegs
                        }
                    }
                    if diskBytes > 0 {
                        var reconciledProgress = episode.progress
                        if let totalSegments = episode.totalSegments, totalSegments > 0, diskSegments > 0 {
                            reconciledProgress = max(
                                reconciledProgress,
                                min(0.99, Double(diskSegments) / Double(totalSegments))
                            )
                        } else if episode.progress > 0, episode.downloadedBytes > 0, diskBytes > episode.downloadedBytes {
                            let estimatedTotal = Double(episode.downloadedBytes) / episode.progress
                            if estimatedTotal > 0 {
                                reconciledProgress = max(
                                    reconciledProgress,
                                    min(0.99, Double(diskBytes) / estimatedTotal)
                                )
                            }
                        }
                        if diskBytes > episode.downloadedBytes || reconciledProgress > episode.progress + 0.001 {
                            result.reconciledPaused.append(.init(
                                recordID: record.id,
                                episodeNumber: episode.number,
                                progress: reconciledProgress,
                                downloadedBytes: max(episode.downloadedBytes, diskBytes)
                            ))
                        }
                    }
                    continue
                }
                guard episode.status == .completed else { continue }
                let candidateFolders = folders(for: record, episode: episode, directoryURL: directoryURL)

                if let fileName = episode.fileName {
                    if let folder = candidateFolders.first(where: {
                        FileManager.default.fileExists(atPath: $0.appending(path: fileName).path)
                    }) {
                        if episode.directoryPath != folder.path {
                            result.adoptedDirectories.append(.init(
                                recordID: record.id,
                                episodeNumber: episode.number,
                                directoryPath: folder.path
                            ))
                        }
                        continue
                    }
                }

                let epPrefix = "ep-\(episode.number)"
                var recoveredTarget: URL?
                var recoveredFolder: URL?
                for folder in candidateFolders {
                    let mp4 = folder.appending(path: "\(epPrefix).mp4")
                    let m3u8 = folder.appending(path: "\(epPrefix).m3u8")
                    if FileManager.default.fileExists(atPath: mp4.path) {
                        recoveredTarget = mp4
                        recoveredFolder = folder
                        break
                    } else if FileManager.default.fileExists(atPath: m3u8.path) {
                        recoveredTarget = m3u8
                        recoveredFolder = folder
                        break
                    }
                }

                if let target = recoveredTarget, let folder = recoveredFolder {
                    let size = await episodeBytes(folder: folder, prefix: epPrefix, target: target)
                    result.recoveredEpisodes.append(.init(
                        recordID: record.id,
                        episodeNumber: episode.number,
                        fileName: target.lastPathComponent,
                        directoryPath: folder.path,
                        size: size
                    ))
                    continue
                }

                guard episode.directoryPath?.isEmpty == false || episode.fileName != nil else { continue }
                result.droppedEpisodes.append(.init(
                    recordID: record.id,
                    episodeNumber: episode.number
                ))
            }
        }
        return result
    }

    private func applyMissingFileCheckResult(_ result: MissingFileCheckResult) {
        var dropped = 0
        var adopted = false

        for item in result.adoptedDirectories {
            guard let rIndex = records.firstIndex(where: { $0.id == item.recordID }),
                  let eIndex = records[rIndex].episodes.firstIndex(where: { $0.number == item.episodeNumber }),
                  records[rIndex].episodes[eIndex].status == .completed
            else { continue }
            if records[rIndex].episodes[eIndex].directoryPath != item.directoryPath {
                records[rIndex].episodes[eIndex].directoryPath = item.directoryPath
                adopted = true
            }
        }

        for item in result.recoveredEpisodes {
            guard let rIndex = records.firstIndex(where: { $0.id == item.recordID }),
                  let eIndex = records[rIndex].episodes.firstIndex(where: { $0.number == item.episodeNumber }),
                  records[rIndex].episodes[eIndex].status == .completed
            else { continue }
            records[rIndex].episodes[eIndex].status = .completed
            records[rIndex].episodes[eIndex].progress = 1
            records[rIndex].episodes[eIndex].fileName = item.fileName
            records[rIndex].episodes[eIndex].directoryPath = item.directoryPath
            records[rIndex].episodes[eIndex].downloadedBytes = item.size
            records[rIndex].episodes[eIndex].totalBytes = item.size
            records[rIndex].episodes[eIndex].updatedAt = Date()
            syncProgressState(
                recordKey: item.recordID,
                number: item.episodeNumber,
                progress: 1,
                downloadedBytes: item.size,
                totalBytes: item.size
            )
            adopted = true
            KazumiLogBuffer.storage("下载记录：自动恢复第 \(item.episodeNumber) 集文件 \(item.fileName)")
        }

        for item in result.droppedEpisodes {
            guard let rIndex = records.firstIndex(where: { $0.id == item.recordID }),
                  let eIndex = records[rIndex].episodes.firstIndex(where: { $0.number == item.episodeNumber }),
                  records[rIndex].episodes[eIndex].status == .completed
            else { continue }
            records[rIndex].episodes[eIndex].fileName = nil
            records[rIndex].episodes[eIndex].directoryPath = nil
            records[rIndex].episodes[eIndex].downloadedBytes = 0
            records[rIndex].episodes[eIndex].updatedAt = Date()
            syncProgressState(
                recordKey: item.recordID,
                number: item.episodeNumber,
                progress: records[rIndex].episodes[eIndex].progress,
                downloadedBytes: 0,
                totalBytes: records[rIndex].episodes[eIndex].totalBytes
            )
            dropped += 1
        }

        if dropped > 0 {
            KazumiLogBuffer.storage("下载记录：\(dropped) 集的文件不在，按未下载处理")
        }
        for item in result.reconciledPaused {
            guard let rIndex = records.firstIndex(where: { $0.id == item.recordID }),
                  let eIndex = records[rIndex].episodes.firstIndex(where: { $0.number == item.episodeNumber }),
                  records[rIndex].episodes[eIndex].status == .paused
            else { continue }
            records[rIndex].episodes[eIndex].progress = item.progress
            records[rIndex].episodes[eIndex].downloadedBytes = item.downloadedBytes
            syncProgressState(
                recordKey: item.recordID,
                number: item.episodeNumber,
                progress: item.progress,
                downloadedBytes: item.downloadedBytes,
                totalBytes: records[rIndex].episodes[eIndex].totalBytes
            )
            adopted = true
        }

        if dropped > 0 || adopted {
            persist()
        }
    }

    private var saveTask: Task<Void, Never>?

    private func flushPersistIfDownloading() {
        guard activeEpisodeCount > 0 || saveTask != nil else { return }
        saveTask?.cancel()
        saveTask = nil
        lastProgressPersistUptime = ProcessInfo.processInfo.systemUptime
        let snapshot = snapshotRecordsWithLiveProgress()
        let storeURL = Self.storeURL
        let actor = persistenceActor
        Task {
            await actor.writeSnapshot(snapshot, to: storeURL)
        }
    }

    private func persist() {
        saveTask?.cancel()
        let snapshot = snapshotRecordsWithLiveProgress()
        let storeURL = Self.storeURL
        let actor = persistenceActor
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await actor.writeSnapshot(snapshot, to: storeURL)
        }
    }
}

enum DownloadLiteStatus: Equatable, Sendable {
    case normal
    case queued
    case downloading(Double)
    case downloaded
    case failed

    var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }
}
