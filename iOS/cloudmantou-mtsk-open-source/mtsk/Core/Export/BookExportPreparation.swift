import Foundation

struct BookExportChapterRequest {
    let chapter: ChapterItem
    let nextChapterURL: String?
    let bookContext: [String: String]
}

/// 阅读页与书架导出共用取章。阅读页可以保留失败项，供用户重试或确认部分导出。
@MainActor
enum BookExportPreparation {
    struct Batch {
        struct Failure: Identifiable {
            let index: Int
            let title: String
            let message: String

            var id: Int { index }
        }

        fileprivate let requests: [BookExportChapterRequest]
        fileprivate var loaded: [Int: BookExportChapter] = [:]
        fileprivate(set) var failures: [Failure] = []

        init(requests: [BookExportChapterRequest]) {
            self.requests = requests
        }

        var chapters: [BookExportChapter] { requests.indices.compactMap { loaded[$0] } }
        var readyCount: Int { loaded.count }
        var total: Int { requests.count }
    }

    static func requests(
        chapters: [ChapterItem],
        bookContextForChapter: (ChapterItem) -> [String: String]
    ) -> [BookExportChapterRequest] {
        let readable = chapters.filter { !$0.isVolume }
        return readable.enumerated().map { index, chapter in
            var context = bookContextForChapter(chapter)
            if let bookURL = chapter.bookUrl, !bookURL.isEmpty { context["bookUrl"] = bookURL }
            if let base = chapter.baseUrl ?? chapter.detailUrl, !base.isEmpty { context["chapterBaseUrl"] = base }
            return BookExportChapterRequest(
                chapter: chapter,
                nextChapterURL: index + 1 < readable.count ? readable[index + 1].url : nil,
                bookContext: context
            )
        }
    }

    static func bookContext(
        title: String,
        author: String?,
        bookURL: String,
        tocURL: String,
        coverURL: String?
    ) -> [String: String] {
        var context = [
            "bookUrl": bookURL, "url": bookURL,
            "tocUrl": tocURL, "chapterListUrl": tocURL,
            "bookName": title, "name": title, "title": title
        ]
        if let author { context["author"] = author }
        if let coverURL { context["coverUrl"] = coverURL; context["cover"] = coverURL }
        return context.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    static func loadChapters(
        requests: [BookExportChapterRequest],
        textTransform: Int = 0,
        cachedContent: [String: ChapterContentModel] = [:],
        isCancelled: () -> Bool = { false },
        onProgress: (_ completed: Int, _ total: Int, _ chapter: String) -> Void = { _, _, _ in },
        fetch: (BookExportChapterRequest) async throws -> ChapterContentModel
    ) async throws -> [BookExportChapter] {
        try checkCancellation(isCancelled)
        guard !requests.isEmpty else { throw ReaderError.storageFailure("目录中没有可导出的正文章节。") }
        var output: [BookExportChapter] = []
        for request in requests {
            do {
                let chapter = try await loadChapter(request, textTransform: textTransform,
                                                    cachedContent: cachedContent, isCancelled: isCancelled, fetch: fetch)
                output.append(chapter)
                onProgress(output.count, requests.count, chapter.title)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try checkCancellation(isCancelled)
                throw ReaderError.storageFailure("章节“\(request.chapter.title)”导出失败：\(error.localizedDescription)")
            }
        }
        try checkCancellation(isCancelled)
        return output
    }

    /// Catalog positions keep successes ordered even when two rows share the same chapter identifier.
    /// Passing a completed batch with failures retries only those positions.
    static func collectChapters(
        in batch: Batch,
        textTransform: Int = 0,
        cachedContent: [String: ChapterContentModel] = [:],
        onProgress: (_ completed: Int, _ total: Int, _ chapter: String) -> Void = { _, _, _ in },
        fetch: (BookExportChapterRequest) async throws -> ChapterContentModel
    ) async throws -> Batch {
        try Task.checkCancellation()
        guard batch.total > 0 else { throw ReaderError.storageFailure("目录中没有可导出的正文章节。") }
        let pending = batch.failures.isEmpty ? batch.requests.indices.filter { batch.loaded[$0] == nil } : batch.failures.map(\.index)
        var result = batch
        result.failures = []
        for (offset, index) in pending.enumerated() {
            let request = batch.requests[index]
            do {
                result.loaded[index] = try await loadChapter(request, textTransform: textTransform,
                                                              cachedContent: cachedContent, isCancelled: { false }, fetch: fetch)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                result.failures.append(.init(index: index, title: request.chapter.title, message: error.localizedDescription))
            }
            onProgress(offset + 1, pending.count, request.chapter.title)
        }
        try Task.checkCancellation()
        return result
    }

    private static func loadChapter(
        _ request: BookExportChapterRequest,
        textTransform: Int,
        cachedContent: [String: ChapterContentModel],
        isCancelled: () -> Bool,
        fetch: (BookExportChapterRequest) async throws -> ChapterContentModel
    ) async throws -> BookExportChapter {
        try checkCancellation(isCancelled)
        guard !request.chapter.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ReaderError.storageFailure("章节地址为空。")
        }
        let content: ChapterContentModel
        if let cached = cachedContent[request.chapter.id] {
            content = cached
        } else {
            content = try await fetch(request)
        }
        try checkCancellation(isCancelled)
        let text = ChineseConverter.convert(content.readerDisplayableText, mode: textTransform)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ReaderError.storageFailure("正文为空。") }
        return BookExportChapter(title: request.chapter.title, content: text)
    }

    static func checkCancellation(_ isCancelled: () -> Bool) throws {
        try Task.checkCancellation()
        if isCancelled() { throw CancellationError() }
    }
}
