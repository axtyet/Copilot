//
//  SourceCandidatesCache.swift
//  mtsk
//
//  换源候选的短期缓存和上次搜索快照。
//

import Foundation

/// 换源候选缓存。线程安全；由 use case 层共享，VM 只管调用。
final class SourceCandidatesCache: @unchecked Sendable {
    struct Snapshot: Codable {
        let candidates: [AlternativeSource]
        let savedAt: Date
        let sourceRevision: String?
        let unmatchedSources: [UnmatchedSwitchSource]?

        init(
            candidates: [AlternativeSource],
            savedAt: Date,
            sourceRevision: String?,
            unmatchedSources: [UnmatchedSwitchSource]? = nil
        ) {
            self.candidates = candidates
            self.savedAt = savedAt
            self.sourceRevision = sourceRevision
            self.unmatchedSources = unmatchedSources
        }
    }

    private static let historyKey = "sourceSwitch.recentResults.v1"
    private static let historyLifetime: TimeInterval = 24 * 60 * 60
    private let lock = NSLock()
    private var entries: [String: Snapshot] = [:]
    private var history: [String: Snapshot]
    private let ttl: TimeInterval
    private let defaults: UserDefaults?

    init(ttl: TimeInterval = 300, defaults: UserDefaults? = nil) {
        self.ttl = max(ttl, 0)
        self.defaults = defaults
        history = defaults?.data(forKey: Self.historyKey)
            .flatMap { try? JSONDecoder().decode([String: Snapshot].self, from: $0) } ?? [:]
    }

    static func key(
        title: String,
        author: String?,
        filter: SearchSourceTypeFilter,
        currentSourceID: String,
        strictAuthor: Bool = true
    ) -> String {
        let t = normalizedBookMatchText(title)
        let a = (author ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return "\(filter.rawValue)|\(currentSourceID)|\(t)|\(a)|\(strictAuthor ? "s" : "r")"
    }

    func cachedEntry(
        title: String,
        author: String?,
        filter: SearchSourceTypeFilter,
        currentSourceID: String,
        strictAuthor: Bool = true,
        sourceRevision: String? = nil,
        now: Date = Date()
    ) -> Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        let k = Self.key(title: title, author: author, filter: filter, currentSourceID: currentSourceID, strictAuthor: strictAuthor)
        guard let entry = entries[k], entry.sourceRevision == sourceRevision,
              now.timeIntervalSince(entry.savedAt) < ttl else {
            entries.removeValue(forKey: k)
            return nil
        }
        return entry
    }

    func cached(
        title: String,
        author: String?,
        filter: SearchSourceTypeFilter,
        currentSourceID: String,
        strictAuthor: Bool = true,
        sourceRevision: String? = nil,
        now: Date = Date()
    ) -> [AlternativeSource]? {
        cachedEntry(
            title: title,
            author: author,
            filter: filter,
            currentSourceID: currentSourceID,
            strictAuthor: strictAuthor,
            sourceRevision: sourceRevision,
            now: now
        )?.candidates
    }

    func recentSnapshot(
        title: String, author: String?, filter: SearchSourceTypeFilter, currentSourceID: String,
        strictAuthor: Bool, sourceRevision: String, now: Date = Date()
    ) -> Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        let key = Self.key(title: title, author: author, filter: filter, currentSourceID: currentSourceID, strictAuthor: strictAuthor)
        guard let snapshot = history[key], snapshot.sourceRevision == sourceRevision,
              now.timeIntervalSince(snapshot.savedAt) < Self.historyLifetime else { return nil }
        return snapshot
    }

    func store(
        _ candidates: [AlternativeSource],
        title: String,
        author: String?,
        filter: SearchSourceTypeFilter,
        currentSourceID: String,
        strictAuthor: Bool = true,
        sourceRevision: String? = nil,
        unmatchedSources: [UnmatchedSwitchSource]? = nil,
        now: Date = Date()
    ) {
        lock.lock()
        defer { lock.unlock() }
        let k = Self.key(title: title, author: author, filter: filter, currentSourceID: currentSourceID, strictAuthor: strictAuthor)
        entries = entries.filter { now.timeIntervalSince($0.value.savedAt) < ttl }
        entries[k] = Snapshot(
            candidates: candidates,
            savedAt: now,
            sourceRevision: sourceRevision,
            unmatchedSources: unmatchedSources
        )
        guard let defaults, let sourceRevision else { return }
        // Persist public page addresses only. Per-request options may contain session headers.
        let publicResults = candidates.lazy.filter { candidate in
            guard candidate.detailRequestUrl == nil || candidate.detailRequestUrl == candidate.detailUrl,
                  let url = URLComponents(string: candidate.detailUrl), let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http", url.host != nil, url.user == nil, url.password == nil,
                  url.query == nil, url.fragment == nil else { return false }
            return true
        }.prefix(100)
        history[k] = publicResults.isEmpty ? nil
            : Snapshot(
                candidates: Array(publicResults),
                savedAt: now,
                sourceRevision: sourceRevision,
                unmatchedSources: unmatchedSources
            )
        history = Dictionary(uniqueKeysWithValues: history
            .filter { now.timeIntervalSince($0.value.savedAt) < Self.historyLifetime }
            .sorted { $0.value.savedAt > $1.value.savedAt }.prefix(12).map { ($0.key, $0.value) })
        if let data = try? JSONEncoder().encode(history), data.count <= 1_000_000 {
            defaults.set(data, forKey: Self.historyKey)
        }
    }

    func invalidateAll() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        history.removeAll()
        defaults?.removeObject(forKey: Self.historyKey)
    }
}
