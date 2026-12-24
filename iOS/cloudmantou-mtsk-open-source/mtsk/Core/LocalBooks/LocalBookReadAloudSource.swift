import Foundation
import PDFKit
import SwiftSoup

/// Uses the existing session's chapter transitions and UTF-16 resume coordinates.
enum LocalBookReadAloudSource {
    static let bookIDPrefix = "local-book::"
    static func bookID(for book: LocalBook) -> String { bookIDPrefix + book.id }
    static func isLocalBookID(_ id: String) -> Bool { id.hasPrefix(bookIDPrefix) }

    /// 从听书会话的 bookID 取回本地书库里的书 ID；不是本地书返回 nil。
    static func localBookID(from readAloudBookID: String) -> String? {
        guard isLocalBookID(readAloudBookID) else { return nil }
        let id = String(readAloudBookID.dropFirst(bookIDPrefix.count))
        return id.isEmpty ? nil : id
    }

    static func make(book: LocalBook, pdfPageCount: Int,
                     transform: ReadAloudTextTransform) -> RepositoryReadAloudChapterSource {
        let id = bookID(for: book)
        let chapters = book.format == .pdf
            ? (0..<max(0, pdfPageCount)).map { LocalBook.Chapter(path: "pdf-page-\($0)", title: "第 \($0 + 1) 页") }
            : book.chapters
        let worker = LocalBookPublicationReader(book: book)
        let cover = book.effectiveCoverPath.flatMap { try? LocalBookFiles.resource($0, in: LocalBookFiles.directory(book.id)).path }
        return RepositoryReadAloudChapterSource(
            context: .init(bookID: id, bookTitle: book.title, author: book.author,
                           coverURL: "", coverLocalPath: cover),
            chapters: chapters.enumerated().map { index, chapter in
                .init(index: index, title: chapter.title, isVolume: false,
                      sourceID: "", chapterID: id + "::" + chapter.path,
                      chapterURL: chapter.path, chapterTitle: chapter.title)
            },
            textTransform: transform,
            fetchText: { descriptor in
                try await worker.speechText(at: descriptor.index)
            },
            preservesSourceOffsets: true
        )
    }
}
