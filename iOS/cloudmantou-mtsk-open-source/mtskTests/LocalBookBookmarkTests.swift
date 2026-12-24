import Foundation
import Testing
@testable import mtsk

@Suite("Local book bookmarks")
struct LocalBookBookmarkTests {
    private func makeBook(
        format: LocalBook.Format = .txt,
        chapters: [LocalBook.Chapter]
    ) -> LocalBook {
        LocalBook(
            id: "local-book-test",
            title: "本地书",
            author: "",
            format: format,
            chapters: chapters,
            navigation: [],
            coverPath: nil,
            importedAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func makeBookmark(
        chapterURL: String,
        chapterTitle: String,
        offset: Int = 10
    ) -> BookmarkEntry {
        let text = String(repeating: "春", count: 80) + "夏"
        return ReaderBookmarkController.makeEntry(
            bookID: LocalBookReadAloudSource.bookID(for: makeBook(chapters: [])),
            bookTitle: "本地书",
            chapterURL: chapterURL,
            chapterTitle: chapterTitle,
            pageIndex: 2,
            anchor: BookmarkAnchorResolver.capture(in: text, utf16Offset: offset)
        )
    }

    @Test func chapterResolvesByPathAndEncodedFragment() {
        let book = makeBook(chapters: [
            .init(path: "OEBPS/Text/one.xhtml", title: "第一章"),
            .init(path: "OEBPS/Text/chapter 1.xhtml", title: "第二章")
        ])

        #expect(LocalBookBookmarkController.chapterIndex(
            for: makeBookmark(chapterURL: "OEBPS/Text/one.xhtml", chapterTitle: "第一章"),
            in: book
        ) == 0)
        // 出版社目录常把文件名做百分号编码，后面再带锚点；书签应落到同一章。
        #expect(LocalBookBookmarkController.chapterIndex(
            for: makeBookmark(chapterURL: "OEBPS/Text/chapter%201.xhtml#top", chapterTitle: "第二章"),
            in: book
        ) == 1)
    }

    @Test func chapterFallsBackToUniqueTitleAfterCatalogRebuild() {
        let book = makeBook(chapters: [
            .init(path: "txt/chapter-0.txt", title: "第一章 风起"),
            .init(path: "txt/chapter-1.txt", title: "第二章 雨落")
        ])
        // 重新识别目录后路径变了，标题仍然唯一，应能回到第二章。
        #expect(LocalBookBookmarkController.chapterIndex(
            for: makeBookmark(chapterURL: "old/path-9.txt", chapterTitle: "第二章 雨落"),
            in: book
        ) == 1)
    }

    @Test func ambiguousTitleDoesNotJumpToWrongChapter() {
        let book = makeBook(chapters: [
            .init(path: "a.xhtml", title: "正文"),
            .init(path: "b.xhtml", title: "正文")
        ])
        #expect(LocalBookBookmarkController.chapterIndex(
            for: makeBookmark(chapterURL: "missing.xhtml", chapterTitle: "正文"),
            in: book
        ) == nil)
    }

    @Test func anchorResolvesAgainstChangedChapterText() {
        let original = "第一章 风起\n山雨欲来风满楼。他站在檐下，看檐水成线。\n檐水连成一道帘子。他退了一步，鞋底踩到青苔。"
        let bookmark = ReaderBookmarkController.makeEntry(
            bookID: "local-book::local-book-test",
            bookTitle: "本地书",
            chapterURL: "chapter.xhtml",
            chapterTitle: "第一章",
            pageIndex: 0,
            anchor: BookmarkAnchorResolver.capture(in: original, utf16Offset: 20)
        )
        let revised = "新的卷首语\n" + original
        let offset = LocalBookBookmarkController.resolvedOffset(for: bookmark, in: revised)
        #expect(offset == 20 + "新的卷首语\n".utf16.count)
    }

    @Test func removingLocalBookClearsOnlyItsBookmarks() async throws {
        let database = Database(filename: "local-bookmarks-\(UUID().uuidString).sqlite")
        let repository = SQLiteBookmarkRepository(database: database)
        let localID = "local-book::local-book-test"
        let onlineID = "online-book"
        let text = String(repeating: "书", count: 20)
        let anchor = BookmarkAnchorResolver.capture(in: text, utf16Offset: 5)

        try await repository.save(ReaderBookmarkController.makeEntry(
            bookID: localID, bookTitle: "本地书", chapterURL: "txt/chapter-0.txt",
            chapterTitle: "第一章", pageIndex: 0, anchor: anchor
        ))
        try await repository.save(ReaderBookmarkController.makeEntry(
            bookID: onlineID, bookTitle: "在线书", chapterURL: "https://example.com/1",
            chapterTitle: "第一章", pageIndex: 0, anchor: anchor
        ))

        try await repository.removeBook(bookID: localID)

        #expect(try await repository.fetch(bookID: localID).isEmpty)
        #expect(try await repository.fetch(bookID: onlineID).count == 1)
    }
}
