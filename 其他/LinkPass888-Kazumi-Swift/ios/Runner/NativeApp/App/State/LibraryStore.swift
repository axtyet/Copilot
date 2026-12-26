import Foundation
import Observation

enum CollectType: Int, Codable, CaseIterable, Sendable, Identifiable {
    case none = 0
    case watching = 1
    case wish = 2
    case onHold = 3
    case watched = 4
    case dropped = 5

    var id: Int { rawValue }

    static var enabledCases: [CollectType] { [.watching, .wish, .onHold, .watched, .dropped] }

    var title: String {
        switch self {
        case .none: String(localized: "未收藏")
        case .watching: String(localized: "在看")
        case .wish: String(localized: "想看")
        case .onHold: String(localized: "搁置")
        case .watched: String(localized: "看过")
        case .dropped: String(localized: "抛弃")
        }
    }

    var statusSymbol: String {
        switch self {
        case .watching: "heart.fill"
        case .wish: "star.fill"
        case .onHold: "hourglass"
        case .watched: "checkmark"
        case .dropped: "heart.slash.fill"
        case .none: "heart"
        }
    }

    var buttonTitle: String {
        switch self {
        case .none: String(localized: "未追")
        case .watching: String(localized: "在看")
        case .wish: String(localized: "想看")
        case .onHold: String(localized: "搁置")
        case .watched: String(localized: "看过")
        case .dropped: String(localized: "抛弃")
        }
    }

    var bangumiCollectionType: Int? {
        switch self {
        case .none: nil
        case .watching: 3
        case .wish: 1
        case .onHold: 4
        case .watched: 2
        case .dropped: 5
        }
    }

}


struct LibraryEntry: Identifiable, Codable, Hashable, Sendable {
    var id: Int
    var type: Int
    var name: String
    var nameCn: String
    var summary: String
    var airDate: String
    var imageURL: String
    var rating: Double
    var rank: Int
    var tags: [String]
    var totalEpisodes: Int
    var currentEpisode: Int
    var addedAt: Date
    var updatedAt: Date

    var displayName: String { nameCn.isEmpty ? name : nameCn }

    var collectType: CollectType { CollectType(rawValue: type) ?? .none }
}

struct EpisodeProgress: Codable, Hashable, Sendable {
    var episode: Int
    var road: Int
    var progressSeconds: Double
    var updatedAt: Date
}

struct WatchRecord: Identifiable, Codable, Hashable, Sendable {
    var id: String { "\(sourceRuleName)\(bangumiID)::online" }
    var bangumiID: Int
    var bangumiName: String
    var imageURL: String
    var sourceRuleName: String
    var episodeTitle: String
    var episodeNumber: Int
    var durationSeconds: Double
    var updatedAt: Date
    var progresses: [String: EpisodeProgress]
    var detailURL: String?

    init(
        bangumiID: Int,
        bangumiName: String,
        imageURL: String,
        sourceRuleName: String,
        episodeTitle: String,
        episodeNumber: Int,
        durationSeconds: Double,
        updatedAt: Date,
        progresses: [String: EpisodeProgress] = [:],
        detailURL: String? = nil
    ) {
        self.bangumiID = bangumiID
        self.bangumiName = bangumiName
        self.imageURL = imageURL
        self.sourceRuleName = sourceRuleName
        self.episodeTitle = episodeTitle
        self.episodeNumber = episodeNumber
        self.durationSeconds = durationSeconds
        self.updatedAt = updatedAt
        self.progresses = progresses
        self.detailURL = detailURL
    }

    var roadIndex: Int { progresses[String(episodeNumber)]?.road ?? 0 }

    var progressSeconds: Double { progresses[String(episodeNumber)]?.progressSeconds ?? 0 }

    var fraction: Double {
        guard durationSeconds > 0 else { return 0 }
        return min(max(progressSeconds / durationSeconds, 0), 1)
    }

    var isFinished: Bool {
        durationSeconds > 0 && durationSeconds - progressSeconds <= 5
    }

    var positionText: String? {
        guard progressSeconds > 0 else { return nil }
        return String(localized: "看到 ") + WatchRecord.clock(progressSeconds)
    }

    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let rest = total % 60
        guard hours > 0 else { return String(format: "%d:%02d", minutes, rest) }
        return String(format: "%d:%02d:%02d", hours, minutes, rest)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bangumiID = try container.decodeIfPresent(Int.self, forKey: .bangumiID) ?? 0
        bangumiName = try container.decodeIfPresent(String.self, forKey: .bangumiName) ?? ""
        imageURL = try container.decodeIfPresent(String.self, forKey: .imageURL) ?? ""
        sourceRuleName = try container.decodeIfPresent(String.self, forKey: .sourceRuleName) ?? ""
        episodeTitle = try container.decodeIfPresent(String.self, forKey: .episodeTitle) ?? ""
        episodeNumber = try container.decodeIfPresent(Int.self, forKey: .episodeNumber) ?? 0
        durationSeconds = try container.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 0
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date.distantPast
        var map = try container.decodeIfPresent([String: EpisodeProgress].self, forKey: .progresses) ?? [:]
        let legacyRoad = try container.decodeIfPresent(Int.self, forKey: .legacyRoadIndex) ?? 0
        let legacySeconds = try container.decodeIfPresent(Double.self, forKey: .legacyProgressSeconds) ?? 0
        if map[String(episodeNumber)] == nil, episodeNumber > 0, legacySeconds > 0 || legacyRoad > 0 {
            map[String(episodeNumber)] = EpisodeProgress(
                episode: episodeNumber,
                road: legacyRoad,
                progressSeconds: legacySeconds,
                updatedAt: updatedAt
            )
        }
        progresses = map
        detailURL = try container.decodeIfPresent(String.self, forKey: .detailURL)
    }

    private enum CodingKeys: String, CodingKey {
        case bangumiID, bangumiName, imageURL, sourceRuleName
        case episodeTitle, episodeNumber, durationSeconds, updatedAt, progresses
        case detailURL
        case legacyProgressSeconds = "progressSeconds"
        case legacyRoadIndex = "roadIndex"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(bangumiID, forKey: .bangumiID)
        try container.encode(bangumiName, forKey: .bangumiName)
        try container.encode(imageURL, forKey: .imageURL)
        try container.encode(sourceRuleName, forKey: .sourceRuleName)
        try container.encode(episodeTitle, forKey: .episodeTitle)
        try container.encode(episodeNumber, forKey: .episodeNumber)
        try container.encode(durationSeconds, forKey: .durationSeconds)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(progresses, forKey: .progresses)
        try container.encodeIfPresent(detailURL, forKey: .detailURL)
    }
}

struct RemovedEntry: Codable, Hashable, Sendable {
    var id: Int
    var removedAt: Date
}

private struct LibrarySnapshot: Codable, Sendable {
    var version: Int = 1
    var savedAt: Date = Date()
    var entries: [LibraryEntry]
    var history: [WatchRecord]
    var removedEntries: [RemovedEntry]?
}

private actor LibraryPersistenceActor {
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return encoder
    }()

    private var ensuredDirectory: URL?
    private var lastWrittenGeneration: UInt64 = 0

    func write(_ snapshot: LibrarySnapshot, to fileURL: URL, generation: UInt64) {
        guard generation >= lastWrittenGeneration else { return }
        lastWrittenGeneration = generation
        do {
            let directory = fileURL.deletingLastPathComponent()
            if ensuredDirectory != directory {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                ensuredDirectory = directory
            }
            let data = try encoder.encode(snapshot)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            ensuredDirectory = nil
            KazumiLog.storage.error(
                "Library: 写入失败 \(error.localizedDescription, privacy: .public)"
            )
        }
    }
}

@MainActor
@Observable
final class LibraryStore {
    private struct DecodedPayload: Sendable {
        let entries: [LibraryEntry]
        let history: [WatchRecord]
        let removedEntries: [RemovedEntry]
    }

    static var defaultFileURL: URL {
        AppEnvironment.storageRoot.appending(path: "library.json")
    }

    private(set) var entries: [LibraryEntry] = []
    private(set) var history: [WatchRecord] = []
    private(set) var removedEntries: [RemovedEntry] = []

    @ObservationIgnored var onWatchingChanged: (() -> Void)?

    // MARK: - 辅助索引（O(1) 查询）
    @ObservationIgnored private var entryIndexByID: [Int: Int] = [:]
    @ObservationIgnored private var historyIndexByID: [String: Int] = [:]
    @ObservationIgnored private var latestHistoryByBangumiID: [Int: WatchRecord] = [:]

    // MARK: - 异步加载与串行落盘状态
    @ObservationIgnored private let persistence = LibraryPersistenceActor()
    @ObservationIgnored private var pendingSaveTask: Task<Void, Never>?
    @ObservationIgnored private var latestSaveTask: Task<Void, Never>?
    @ObservationIgnored private var saveGeneration: UInt64 = 0
    @ObservationIgnored private var hasLoaded = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    private let fileURL: URL

    init(fileURL: URL = LibraryStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    var watchingEntries: [LibraryEntry] {
        entries.filter { $0.collectType == .watching }
    }

    var upNext: [WatchRecord] {
        history
            .filter { !$0.isFinished && $0.progressSeconds > 5 }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func entry(for bangumiID: Int) -> LibraryEntry? {
        let currentEntries = entries
        guard let index = entryIndexByID[bangumiID], index < currentEntries.count else { return nil }
        return currentEntries[index]
    }

    func resumePoint(for bangumiID: Int, pluginName: String) -> (episode: Int, road: Int)? {
        guard let record = self.record(for: bangumiID, pluginName: pluginName),
              record.episodeNumber > 0 else { return nil }
        return (record.episodeNumber, record.roadIndex)
    }

    func record(for bangumiID: Int) -> WatchRecord? {
        _ = history
        return latestHistoryByBangumiID[bangumiID]
    }

    func record(for bangumiID: Int, pluginName: String) -> WatchRecord? {
        let currentHistory = history
        let key = "\(pluginName)\(bangumiID)::online"
        guard let index = historyIndexByID[key], index < currentHistory.count else { return nil }
        return currentHistory[index]
    }

    func recentTopRecords(limit: Int = 3) -> [WatchRecord] {
        _ = history
        guard limit > 0, !latestHistoryByBangumiID.isEmpty else { return [] }
        var picked: [WatchRecord] = []
        picked.reserveCapacity(min(limit, latestHistoryByBangumiID.count))
        for record in latestHistoryByBangumiID.values {
            if picked.count == limit, let tail = picked.last, record.updatedAt <= tail.updatedAt {
                continue
            }
            var insertAt = picked.count
            while insertAt > 0, record.updatedAt > picked[insertAt - 1].updatedAt {
                insertAt -= 1
            }
            if insertAt < limit {
                picked.insert(record, at: insertAt)
                if picked.count > limit {
                    picked.removeLast()
                }
            }
        }
        return picked
    }

    private func pruneRecentDetailURLs(limit: Int = 3) {
        let keepIDs = Set(recentTopRecords(limit: limit).map(\.id))
        for idx in history.indices {
            if !keepIDs.contains(history[idx].id), history[idx].detailURL != nil {
                history[idx].detailURL = nil
                let updated = history[idx]
                if latestHistoryByBangumiID[updated.bangumiID]?.id == updated.id {
                    latestHistoryByBangumiID[updated.bangumiID] = updated
                }
            }
        }
    }

    // MARK: - 索引维护

    private func rebuildEntryIndex() {
        entryIndexByID = Dictionary(minimumCapacity: entries.count)
        for (idx, entry) in entries.enumerated() {
            entryIndexByID[entry.id] = idx
        }
    }

    private func rebuildHistoryIndices() {
        historyIndexByID = Dictionary(minimumCapacity: history.count)
        latestHistoryByBangumiID = [:]
        for (idx, record) in history.enumerated() {
            historyIndexByID[record.id] = idx
            if let existing = latestHistoryByBangumiID[record.bangumiID] {
                if record.updatedAt > existing.updatedAt {
                    latestHistoryByBangumiID[record.bangumiID] = record
                }
            } else {
                latestHistoryByBangumiID[record.bangumiID] = record
            }
        }
    }

    private func updateLatestHistory(for record: WatchRecord) {
        if let existing = latestHistoryByBangumiID[record.bangumiID] {
            if record.id == existing.id {
                if record.updatedAt >= existing.updatedAt {
                    latestHistoryByBangumiID[record.bangumiID] = record
                } else {
                    recomputeLatestHistory(for: record.bangumiID)
                }
            } else if record.updatedAt > existing.updatedAt {
                latestHistoryByBangumiID[record.bangumiID] = record
            }
        } else {
            latestHistoryByBangumiID[record.bangumiID] = record
        }
    }

    private func recomputeLatestHistory(for bangumiID: Int) {
        var best: WatchRecord?
        for record in history where record.bangumiID == bangumiID {
            if let current = best {
                if record.updatedAt > current.updatedAt { best = record }
            } else {
                best = record
            }
        }
        latestHistoryByBangumiID[bangumiID] = best
    }

    func recordWatch(
        bangumiID: Int,
        bangumiName: String,
        imageURL: String,
        pluginName: String,
        episodeNumber: Int,
        episodeTitle: String,
        road: Int,
        position: Double,
        duration: Double,
        detailURL: String? = nil,
        at date: Date = Date()
    ) {
        let slot = String(episodeNumber)
        let exactKey = "\(pluginName)\(bangumiID)::online"
        var storedIndex: Int? = historyIndexByID[exactKey].flatMap { $0 < history.count ? $0 : nil }
        if storedIndex == nil, !pluginName.isEmpty {
            let emptyKey = "\(bangumiID)::online"
            if let legacyIndex = historyIndexByID[emptyKey], legacyIndex < history.count {
                storedIndex = legacyIndex
            }
        }
        let previousID = storedIndex.map { history[$0].id }
        var record = storedIndex.map { history[$0] } ?? WatchRecord(
            bangumiID: bangumiID,
            bangumiName: bangumiName,
            imageURL: imageURL,
            sourceRuleName: pluginName,
            episodeTitle: episodeTitle,
            episodeNumber: episodeNumber,
            durationSeconds: duration,
            updatedAt: date,
            progresses: [:]
        )
        if record.sourceRuleName.isEmpty { record.sourceRuleName = pluginName }
        if let existing = record.progresses[slot], existing.updatedAt > date {
        } else {
            record.progresses[slot] = EpisodeProgress(
                episode: episodeNumber,
                road: road,
                progressSeconds: position,
                updatedAt: date
            )
        }
        record.episodeNumber = episodeNumber
        record.episodeTitle = episodeTitle
        record.updatedAt = date
        record.durationSeconds = duration
        if record.bangumiName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !bangumiName.isEmpty {
            record.bangumiName = bangumiName
        }
        if record.imageURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !imageURL.isEmpty {
            record.imageURL = imageURL
        }
        var didUpdateDetailURL = false
        if let trimmedURL = detailURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedURL.isEmpty,
           record.detailURL != trimmedURL {
            record.detailURL = trimmedURL
            didUpdateDetailURL = true
        }
        if let storedIndex {
            history[storedIndex] = record
            if let previousID, previousID != record.id {
                historyIndexByID.removeValue(forKey: previousID)
                historyIndexByID[record.id] = storedIndex
            }
            updateLatestHistory(for: record)
        } else if let index = historyIndexByID[record.id], index < history.count {
            history[index] = record
            updateLatestHistory(for: record)
        } else {
            history.insert(record, at: 0)
            rebuildHistoryIndices()
        }
        if didUpdateDetailURL {
            pruneRecentDetailURLs(limit: 3)
        }
        save(debounce: true)
    }

    // MARK: - 持久化

    func load() {
        hasLoaded = true
        if let decoded = Self.readAndDecodeSnapshotSync(from: fileURL) {
            entries = decoded.entries
            history = decoded.history
            removedEntries = decoded.removedEntries
            rebuildEntryIndex()
            rebuildHistoryIndices()
            pruneRecentDetailURLs(limit: 3)
            KazumiLog.storage.info(
                "Library: 载入 \(self.entries.count, privacy: .public) 条追番 / \(self.history.count, privacy: .public) 条历史"
            )
        } else {
            entries = []
            history = []
            removedEntries = []
            rebuildEntryIndex()
            rebuildHistoryIndices()
        }
    }

    func loadAsync() async {
        if hasLoaded { return }
        if let existing = loadTask {
            await existing.value
            return
        }
        let url = fileURL
        let task = Task { @MainActor [weak self] in
            let decoded = await Self.readAndDecodeSnapshot(from: url)
            guard let self else { return }
            self.hasLoaded = true
            if let decoded {
                if self.entries.isEmpty && self.history.isEmpty && self.removedEntries.isEmpty {
                    self.entries = decoded.entries
                    self.history = decoded.history
                    self.removedEntries = decoded.removedEntries
                } else {
                    self.entries = Self.deduplicated(decoded.entries + self.entries)
                    self.history = Self.deduplicated(decoded.history + self.history)
                    var removalByID: [Int: RemovedEntry] = [:]
                    for item in decoded.removedEntries + self.removedEntries {
                        if let existing = removalByID[item.id], existing.removedAt >= item.removedAt {
                            continue
                        }
                        removalByID[item.id] = item
                    }
                    let collected = Set(self.entries.map(\.id))
                    self.removedEntries = removalByID.values.filter { !collected.contains($0.id) }
                }
                self.rebuildEntryIndex()
                self.rebuildHistoryIndices()
                self.pruneRecentDetailURLs(limit: 3)
                KazumiLog.storage.info(
                    "Library: 载入 \(self.entries.count, privacy: .public) 条追番 / \(self.history.count, privacy: .public) 条历史"
                )
            } else if self.entries.isEmpty && self.history.isEmpty {
                self.entries = []
                self.history = []
                self.rebuildEntryIndex()
                self.rebuildHistoryIndices()
            }
        }
        loadTask = task
        await task.value
        loadTask = nil
    }

    nonisolated private static func readAndDecodeSnapshotSync(from fileURL: URL) -> DecodedPayload? {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else {
            return DecodedPayload(entries: [], history: [], removedEntries: [])
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let snapshot = try decoder().decode(LibrarySnapshot.self, from: data)
            return DecodedPayload(
                entries: deduplicated(snapshot.entries),
                history: deduplicated(snapshot.history),
                removedEntries: snapshot.removedEntries ?? []
            )
        } catch {
            KazumiLog.storage.error(
                "Library: 读取失败 \(error.localizedDescription, privacy: .public)"
            )
            return nil
        }
    }

    nonisolated private static func readAndDecodeSnapshot(from fileURL: URL) async -> DecodedPayload? {
        readAndDecodeSnapshotSync(from: fileURL)
    }

    func flush() {
        guard pendingSaveTask != nil else { return }
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        saveNow()
    }

    func flushAndWait() async {
        flush()
        await latestSaveTask?.value
    }

    private func save(debounce: Bool = false) {
        if debounce {
            pendingSaveTask?.cancel()
            pendingSaveTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                self?.pendingSaveTask = nil
                self?.saveNow()
            }
        } else {
            pendingSaveTask?.cancel()
            pendingSaveTask = nil
            saveNow()
        }
    }

    private func saveNow() {
        saveGeneration &+= 1
        let generation = saveGeneration
        let snapshot = LibrarySnapshot(
            entries: entries,
            history: history,
            removedEntries: removedEntries
        )
        let url = fileURL
        let actor = persistence
        let previous = latestSaveTask
        latestSaveTask = Task(priority: .utility) {
            await previous?.value
            await actor.write(snapshot, to: url, generation: generation)
        }
    }

    // MARK: - 变更

    private struct WatchingSignatureItem: Equatable {
        let id: Int
        let displayName: String
        let airDate: String
        let totalEpisodes: Int
    }

    private var watchingSignature: [WatchingSignatureItem] {
        entries.compactMap { entry in
            guard entry.collectType == .watching else { return nil }
            return WatchingSignatureItem(
                id: entry.id,
                displayName: entry.displayName,
                airDate: entry.airDate,
                totalEpisodes: entry.totalEpisodes
            )
        }
    }

    func replace(
        entries: [LibraryEntry],
        history: [WatchRecord],
        removals: [RemovedEntry]? = nil
    ) {
        let previousWatching = watchingSignature
        self.entries = Self.deduplicated(entries)
        self.history = Self.deduplicated(history)
        rebuildEntryIndex()
        rebuildHistoryIndices()
        pruneRecentDetailURLs(limit: 3)
        if let removals {
            let collected = Set(self.entries.map(\.id))
            self.removedEntries = removals.filter { !collected.contains($0.id) }
        }
        save()
        if watchingSignature != previousWatching {
            onWatchingChanged?()
        }
    }

    func replaceRemovals(_ removals: [RemovedEntry]) {
        let collected = Set(entries.map(\.id))
        removedEntries = removals.filter { !collected.contains($0.id) }
        save()
    }

    func upsert(_ entry: LibraryEntry) {
        let previousWatching = watchingSignature
        if removedEntries.contains(where: { $0.id == entry.id }) {
            removedEntries.removeAll { $0.id == entry.id }
        }
        if let index = entryIndexByID[entry.id], index < entries.count {
            entries[index] = entry
        } else {
            entryIndexByID[entry.id] = entries.count
            entries.append(entry)
        }
        save()
        if watchingSignature != previousWatching {
            onWatchingChanged?()
        }
    }

    func upsertMany(_ newEntries: [LibraryEntry]) {
        guard !newEntries.isEmpty else { return }
        let previousWatching = watchingSignature
        let newIDs = Set(newEntries.map(\.id))
        removedEntries.removeAll { newIDs.contains($0.id) }

        var entryMap: [Int: LibraryEntry] = [:]
        for entry in entries {
            entryMap[entry.id] = entry
        }
        for entry in newEntries {
            entryMap[entry.id] = entry
        }

        var result: [LibraryEntry] = []
        var seen = Set<Int>()
        for entry in entries {
            if let updated = entryMap[entry.id], seen.insert(entry.id).inserted {
                result.append(updated)
            }
        }
        for entry in newEntries {
            if seen.insert(entry.id).inserted {
                result.append(entry)
            }
        }
        self.entries = result
        rebuildEntryIndex()
        save()
        if watchingSignature != previousWatching {
            onWatchingChanged?()
        }
    }

    func remove(bangumiID: Int) {
        let previousWatching = watchingSignature
        entries.removeAll { $0.id == bangumiID }
        rebuildEntryIndex()
        removedEntries.removeAll { $0.id == bangumiID }
        removedEntries.append(RemovedEntry(id: bangumiID, removedAt: Date()))
        save()
        if watchingSignature != previousWatching {
            onWatchingChanged?()
        }
    }

    func upsert(_ record: WatchRecord) {
        if let index = historyIndexByID[record.id], index < history.count {
            let mergedRecord = Self.merged(history[index], record)
            history[index] = mergedRecord
            updateLatestHistory(for: mergedRecord)
        } else {
            history.insert(record, at: 0)
            rebuildHistoryIndices()
        }
        pruneRecentDetailURLs(limit: 3)
        save()
    }

    func backfillHistoryMeta(bangumiID: Int, name: String, imageURL: String) {
        var changed = false
        for (index, stored) in history.enumerated() where stored.bangumiID == bangumiID {
            var record = stored
            var dirty = false
            if record.bangumiName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !name.isEmpty {
                record.bangumiName = name
                dirty = true
            }
            if record.imageURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !imageURL.isEmpty {
                record.imageURL = imageURL
                dirty = true
            }
            if dirty {
                history[index] = record
                if latestHistoryByBangumiID[bangumiID]?.id == record.id {
                    latestHistoryByBangumiID[bangumiID] = record
                }
                changed = true
            }
        }
        if changed { save() }
    }

    func removeHistory(recordID: String) {
        history.removeAll { $0.id == recordID }
        rebuildHistoryIndices()
        pruneRecentDetailURLs(limit: 3)
        save()
    }

    func removeHistory(recordIDs: Set<String>) {
        history.removeAll { recordIDs.contains($0.id) }
        rebuildHistoryIndices()
        pruneRecentDetailURLs(limit: 3)
        save()
    }

    func removeHistory(bangumiID: Int) {
        history.removeAll { $0.bangumiID == bangumiID }
        rebuildHistoryIndices()
        pruneRecentDetailURLs(limit: 3)
        save()
    }

    // MARK: - 去重

    nonisolated static func deduplicated(_ entries: [LibraryEntry]) -> [LibraryEntry] {
        var indexByID: [Int: Int] = [:]
        var result: [LibraryEntry] = []
        for entry in entries {
            if let index = indexByID[entry.id] {
                if entry.updatedAt > result[index].updatedAt {
                    result[index] = entry
                }
            } else {
                indexByID[entry.id] = result.count
                result.append(entry)
            }
        }
        return result
    }

    nonisolated static func deduplicated(_ history: [WatchRecord]) -> [WatchRecord] {
        var indexByID: [String: Int] = [:]
        var result: [WatchRecord] = []
        for record in history {
            if let index = indexByID[record.id] {
                result[index] = merged(result[index], record)
            } else {
                indexByID[record.id] = result.count
                result.append(record)
            }
        }
        return result
    }

    nonisolated static func merged(_ lhs: WatchRecord, _ rhs: WatchRecord) -> WatchRecord {
        let (base, other) = lhs.updatedAt > rhs.updatedAt ? (lhs, rhs) : (rhs, lhs)
        var record = base
        if (record.detailURL ?? "").isEmpty, let otherURL = other.detailURL, !otherURL.isEmpty {
            record.detailURL = otherURL
        }
        for (slot, progress) in other.progresses {
            guard let kept = record.progresses[slot] else {
                record.progresses[slot] = progress
                continue
            }
            if progress.updatedAt > kept.updatedAt {
                record.progresses[slot] = progress
            }
        }
        return record
    }

    // MARK: - 编解码

    private nonisolated static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
