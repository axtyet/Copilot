import Foundation

extension SQLiteCacheRepository {
    struct DownloadPayload: Sendable {
        let id: String
        let sourceID: String
        let bookURL: String
        let chapterURL: String
        let title: String
        let origin: DownloadProvenance
        let updatedAt: Date
        let fetchedAt: Double
        let fingerprint: String
        let fileKey: String
        let bytes: Int64

        var storageKey: String { fileKey.isEmpty ? "chapter-row|\(id)" : "chapter-file|\(fileKey)" }
    }

    private static let downloadColumns = """
        id, source_id, book_url, chapter_url, title, download_origin, fetched_at, last_access_at, fingerprint, file_path,
        CASE WHEN coalesce(file_path, '') = '' THEN
            coalesce(length(CAST(raw_content AS BLOB)), 0) + coalesce(length(CAST(clean_content AS BLOB)), 0)
        ELSE 0 END AS inline_bytes
        """

    /// Only rows with an explicit or recoverable work scope are attributed. Reading progress and
    /// matching chapter URLs alone cannot identify the owners of old unscoped rows.
    func downloadPayloads(sourceID: String? = nil) async throws -> [DownloadPayload] {
        let rows = try await withExclusiveCacheAccess {
            if let sourceID, !sourceID.isEmpty {
                return try await database.query(
                    "SELECT \(Self.downloadColumns) FROM chapter_cache WHERE source_id = ?;",
                    bindings: [.text(sourceID)]
                )
            }
            return try await database.query("SELECT \(Self.downloadColumns) FROM chapter_cache;")
        }
        var payloads: [DownloadPayload] = []
        for (index, row) in rows.enumerated() {
            try Task.checkCancellation()
            if let payload = downloadPayload(row) { payloads.append(payload) }
            if index % 128 == 127 { await Task.yield() }
        }
        return payloads
    }

    private func downloadPayload(_ row: [String: SQLiteValue]) -> DownloadPayload? {
        let id = row.string("id")
        let sourceID = row.string("source_id")
        let chapterURL = row.string("chapter_url")
        guard let owner = trimmedNonEmptyString(row.optionalString("book_url"))
                ?? Self.legacyBookURL(cacheID: id, sourceID: sourceID, chapterURL: chapterURL) else { return nil }
        let fileKey = fileStore.canonicalKey(row.string("file_path"))
        let bytes = fileKey.isEmpty ? row.integer("inline_bytes") : fileStore.payloadBytes(filePath: fileKey)
        guard bytes > 0 else { return nil }
        return DownloadPayload(
            id: id, sourceID: sourceID, bookURL: owner, chapterURL: chapterURL, title: row.string("title"),
            origin: DownloadProvenance(rawValue: row.integer("download_origin")) ?? .legacy,
            updatedAt: Date(timeIntervalSince1970: max(row.double("last_access_at"), row.double("fetched_at"))),
            fetchedAt: row.double("fetched_at"), fingerprint: row.string("fingerprint"), fileKey: fileKey, bytes: bytes
        )
    }

    /// Mark rows that already hold a valid payload as explicit offline downloads. Batched like
    /// `cachedChapterIDs`: only metadata leaves the gate, payload checks are disk stats.
    func markChaptersDownloaded(sourceID: String, chapters: [ChapterItem], fallbackBookURL: String?) async throws -> Set<String> {
        var queryIDs: [String] = []
        var requestedByQueryID: [String: Set<String>] = [:]
        let normalizer = URLNormalizer()
        for chapter in chapters where chapter.sourceID == sourceID && !chapter.isVolume {
            try Task.checkCancellation()
            guard let rawURL = trimmedNonEmptyString(chapter.url),
                  let owner = chapter.contentCacheBookURL(fallback: fallbackBookURL) else { continue }
            let prefix = ChapterCacheEntry.keyPrefix(sourceID: sourceID, bookURL: owner)
            for url in Set([rawURL, normalizer.repairOverEscapedPercentEncoding(rawURL)]) {
                let key = prefix + normalizedChapterURLMatchText(url)
                if requestedByQueryID[key] == nil { queryIDs.append(key) }
                requestedByQueryID[key, default: []].insert(chapter.id)
            }
        }
        guard !queryIDs.isEmpty else { return [] }
        var marked = Set<String>()
        var start = 0
        while start < queryIDs.count {
            try Task.checkCancellation()
            let end = min(start + Self.markScanBatchSize, queryIDs.count)
            let keys = Array(queryIDs[start..<end])
            let candidates = try await withExclusiveCacheAccess {
                try await fetchMarkScanRowsLocked(sourceID: sourceID, queryIDs: keys)
            }
            var ready: [String] = []
            for candidate in candidates {
                if candidate.filePath.isEmpty ? candidate.hasInlineContent
                                              : fileStore.hasNonEmptyPayload(filePath: candidate.filePath) {
                    ready.append(candidate.id)
                }
            }
            if !ready.isEmpty {
                try await withExclusiveCacheAccess {
                    let placeholders = Array(repeating: "?", count: ready.count).joined(separator: ",")
                    try await database.execute(
                        "UPDATE chapter_cache SET download_origin = ? WHERE id IN (\(placeholders));",
                        bindings: [.integer(DownloadProvenance.offline.rawValue)] + ready.map(SQLiteValue.text)
                    )
                }
            }
            for id in ready { marked.formUnion(requestedByQueryID[id] ?? []) }
            start = end
            await Task.yield()
        }
        if !marked.isEmpty { notifyChapterContentChange(sourceID: sourceID) }
        return marked
    }

    /// Match the exact cache generation at confirmation time. `removeLocked` owns shared-file cleanup.
    func removeDownloadPayloads(_ candidates: [DownloadPayload]) async throws -> (ids: Set<String>, freedBytes: Int64, fileFailures: Int) {
        try await withExclusiveCacheAccess {
            var current: [DownloadPayload] = []
            let candidatesByID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let ids = Array(candidatesByID.keys)
            for start in stride(from: 0, to: ids.count, by: 256) {
                let batch = ids[start..<min(start + 256, ids.count)]
                let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
                let rows = try await database.query("SELECT \(Self.downloadColumns) FROM chapter_cache WHERE id IN (\(placeholders));",
                                                    bindings: batch.map(SQLiteValue.text))
                current += rows.compactMap { row in
                    guard let payload = downloadPayload(row), let requested = candidatesByID[payload.id],
                          payload.fetchedAt == requested.fetchedAt, payload.fingerprint == requested.fingerprint,
                          payload.origin == requested.origin, payload.fileKey == requested.fileKey else { return nil }
                    return payload
                }
            }
            guard !current.isEmpty else { return ([], 0, 0) }
            let remainingFiles = try await removeLocked(ids: current.map(\.id), reportFileErrors: true)
            var counted = Set<String>()
            let bytes = current.reduce(into: Int64(0)) { total, payload in
                guard counted.insert(payload.storageKey).inserted else { return }
                if payload.fileKey.isEmpty || !fileStore.exists(filePath: payload.fileKey) { total += payload.bytes }
            }
            return (Set(current.map(\.id)), bytes, remainingFiles)
        }
    }
}
