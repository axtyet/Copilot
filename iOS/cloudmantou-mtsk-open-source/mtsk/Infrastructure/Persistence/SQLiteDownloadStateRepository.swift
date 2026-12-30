import Foundation

/// Failed explicit download requests, including failures that never wrote a byte.
/// Keyed by work + chapter: an auth-scope change must not hide a failure forever.
actor SQLiteDownloadStateRepository {
    struct Failure: Sendable {
        let book: DownloadManagementBook
        let chapterURL: String
        let chapterTitle: String
        let error: String
        let updatedAt: Date
    }

    let database: Database

    init(database: Database) {
        self.database = database
    }

    func failures() async throws -> [Failure] {
        try await database.query("SELECT * FROM download_chapter_state ORDER BY updated_at DESC;").compactMap { row in
            guard let kind = DownloadManagementKind(rawValue: row.string("kind")) else { return nil }
            let owner = row.string("owner")
            // 旧表可能没有 detail_url：小说用归一化地址，漫画从书籍标识还原。
            let detailURL = trimmedNonEmptyString(row.string("detail_url"))
                ?? (kind == .comic ? (ReadingDataHealth.detailURL(from: owner) ?? owner) : owner)
            let book = DownloadManagementBook(sourceID: row.string("source_id"), detailURL: detailURL,
                                              title: row.string("title"),
                                              bookID: kind == .comic ? owner : nil, kind: kind)
            return Failure(book: book, chapterURL: row.string("chapter_url"),
                           chapterTitle: row.string("chapter_title"), error: row.string("error"),
                           updatedAt: Date(timeIntervalSince1970: row.double("updated_at")))
        }
    }

    func saveFailure(_ error: String, book: DownloadManagementBook, chapterURL: String, chapterTitle: String) async throws {
        // 列顺序与 key(_:_:) 的主键顺序一致：chapter_url 在前，其余列按表定义顺序追加。
        try await database.execute("""
            INSERT OR REPLACE INTO download_chapter_state
            (kind, source_id, owner, chapter_url, detail_url, title, chapter_title, error, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
            """, bindings: key(book, chapterURL) + [
                .text(book.detailURL), .text(book.title), .text(chapterTitle), .text(error),
                .double(Date().timeIntervalSince1970)
            ])
    }

    func clearFailure(book: DownloadManagementBook, chapterURL: String) async throws {
        // Older rows stored the normalized URL; remove both spellings.
        try await database.execute("""
            DELETE FROM download_chapter_state
            WHERE kind = ? AND source_id = ? AND owner = ? AND chapter_url IN (?, ?);
            """, bindings: key(book, chapterURL) + [.text(normalizedChapterURLMatchText(chapterURL))])
    }

    func removeFailures(book: DownloadManagementBook) async throws {
        try await database.execute("""
            DELETE FROM download_chapter_state WHERE kind = ? AND source_id = ? AND owner = ?;
            """, bindings: [.text(book.kind.rawValue), .text(book.sourceID), .text(book.owner)])
    }

    private func key(_ book: DownloadManagementBook, _ chapterURL: String) -> [SQLiteValue] {
        [.text(book.kind.rawValue), .text(book.sourceID), .text(book.owner), .text(chapterURL)]
    }
}
