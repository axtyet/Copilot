import Foundation

enum SourceRuntimeEngine {
    static func isNativeXiangse(_ ruleEngine: String?) -> Bool {
        guard let ruleEngine else { return false }
        return ["xiangse-adapter", "legacy-xiangse"].contains(ruleEngine)
    }
}

enum SourceSearchExecutor {
    static func run(
        legadoRunner: LegadoSourceActionRunner,
        source: NormalizedBookSource,
        keyword: String,
        page: Int
    ) async throws -> ([SearchBookItem], SourceRunReport) {
        try await legadoRunner.runSearch(source: source, keyword: keyword, page: page)
    }
}

enum SourceBookWorldExecutor {
    static func run(
        legadoRunner: LegadoSourceActionRunner,
        source: NormalizedBookSource,
        category: String,
        filterKey: String?,
        filterValue: String?,
        extraFilters: [String: String],
        actionOverride: NormalizedSourceAction?,
        pageIndex: Int
    ) async throws -> ([SearchBookItem], SourceRunReport) {
        try await legadoRunner.runBookWorld(
            source: source,
            category: category,
            filterKey: filterKey,
            filterValue: filterValue,
            extraFilters: extraFilters,
            actionOverride: actionOverride,
            pageIndex: pageIndex
        )
    }
}

enum SourceBookDetailExecutor {
    static func run(
        legadoRunner: LegadoSourceActionRunner,
        source: NormalizedBookSource,
        inputURL: String,
        book: [String: String]
    ) async throws -> (BookDetailModel, SourceRunReport) {
        try await legadoRunner.runBookDetail(source: source, inputURL: inputURL, book: book)
    }
}

enum SourceChapterListExecutor {
    static func run(
        legadoRunner: LegadoSourceActionRunner,
        source: NormalizedBookSource,
        inputURL: String,
        book: [String: String],
        runPreUpdateJs: Bool,
        legacyHandler: @MainActor (NormalizedBookSource, String) async throws -> ([ChapterItem], SourceRunReport)
    ) async throws -> ([ChapterItem], SourceRunReport) {
        if SourceRuntimeEngine.isNativeXiangse(source.ruleEngine) {
            return try await legacyHandler(source, inputURL)
        }
        return try await legadoRunner.runChapterList(
            source: source,
            inputURL: inputURL,
            runPreUpdateJs: runPreUpdateJs,
            book: book
        )
    }
}

enum SourceChapterContentExecutor {
    static func run(
        legadoRunner: LegadoSourceActionRunner,
        source: NormalizedBookSource,
        inputURL: String,
        maxPageCount: Int,
        nextChapterURL: String?,
        chapterTitle: String?,
        book: [String: String],
        chapterVariables: [String: String] = [:],
        legacyHandler: @MainActor (NormalizedBookSource, String, Int, String?) async throws -> (ChapterContentModel, SourceRunReport)
    ) async throws -> (ChapterContentModel, SourceRunReport) {
        if SourceRuntimeEngine.isNativeXiangse(source.ruleEngine) {
            return try await legacyHandler(source, inputURL, maxPageCount, nextChapterURL)
        }
        return try await legadoRunner.runChapterContent(
            source: source,
            inputURL: inputURL,
            maxPageCount: maxPageCount,
            nextChapterURL: nextChapterURL,
            chapterTitle: chapterTitle,
            book: book,
            chapterVariables: chapterVariables
        )
    }
}
