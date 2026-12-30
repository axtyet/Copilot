import Foundation
import Testing
@testable import mtsk

/// 下载失败记录以「作品 + 章节」为主键：同一作品的不同章节各占一行，
/// 清除或重试一章只删该章，其他章节与其他作品不受影响。
@Suite("Download management failures")
struct DownloadManagementTests {
    @Test func failedChaptersOfSameBookAreStoredSeparately() async throws {
        let filename = "download-state-\(UUID().uuidString).sqlite"
        let directory = (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())).appendingPathComponent("mtsk", isDirectory: true)
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(filename + suffix))
            }
        }

        let database = Database(filename: filename)
        let repository = SQLiteDownloadStateRepository(database: database)
        let book = DownloadManagementBook(sourceID: "src", detailURL: "https://example.com/book/1",
                                          title: "书一", bookID: nil, kind: .novel)
        let otherBook = DownloadManagementBook(sourceID: "src", detailURL: "https://example.com/book/2",
                                               title: "书二", bookID: nil, kind: .novel)
        let chapterA = "https://example.com/book/1/ch/1"
        let chapterB = "https://example.com/book/1/ch/2"
        let otherChapter = "https://example.com/book/2/ch/1"

        try await repository.saveFailure("A 失败", book: book, chapterURL: chapterA, chapterTitle: "第一章")
        try await repository.saveFailure("B 失败", book: book, chapterURL: chapterB, chapterTitle: "第二章")
        try await repository.saveFailure("另一书失败", book: otherBook, chapterURL: otherChapter, chapterTitle: "第一章")

        var failures = try await repository.failures()
        #expect(failures.count == 3)
        #expect(Set(failures.filter { $0.book == book }.map(\.chapterURL)) == [chapterA, chapterB])
        let storedA = try #require(failures.first { $0.chapterURL == chapterA })
        #expect(storedA.book.detailURL == book.detailURL)
        #expect(storedA.chapterTitle == "第一章")
        #expect(storedA.error == "A 失败")
        #expect(failures.first { $0.chapterURL == otherChapter }?.book == otherBook)

        // 同章再次失败只覆盖本行，不吞掉相邻章节。
        try await repository.saveFailure("A 再次失败", book: book, chapterURL: chapterA, chapterTitle: "第一章")
        failures = try await repository.failures()
        #expect(failures.count == 3)
        #expect(failures.first { $0.chapterURL == chapterA }?.error == "A 再次失败")

        // 清除 A：B 与另一书的记录保留。
        try await repository.clearFailure(book: book, chapterURL: chapterA)
        failures = try await repository.failures()
        #expect(Set(failures.map(\.chapterURL)) == [chapterB, otherChapter])
        #expect(failures.first { $0.chapterURL == chapterB }?.book == book)
        #expect(failures.first { $0.chapterURL == otherChapter }?.book == otherBook)
    }
}
