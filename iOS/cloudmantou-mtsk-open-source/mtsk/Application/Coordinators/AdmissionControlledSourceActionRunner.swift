//
//  AdmissionControlledSourceActionRunner.swift
//  mtsk
//
//  给声明式书源运行器套一层准入闸门（先例：`SourceLoginRejectionObservingRunner`、`JSSourceActionRunner`），
//  不改任何冻结文件。每个阶段先取名额再执行，名额上限见 `SourcePipelineAdmission`。
//
//  为什么装在最里层（紧贴 `LegadoSourceActionRunner`）：只有声明式规则链会在调用线程上同步跑脚本，
//  JS 源走 `JSSourceEngine` 的专用队列，不该白白排队。
//

import Foundation

struct AdmissionControlledSourceActionRunner: SourceActionRunning,
                                              SearchKeywordPrefilterConfigurable,
                                              LegadoChapterRuleVariableCarrying,
                                              BatchContentSourceActionRunning {
    let base: SourceActionRunning
    let admission: SourcePipelineAdmission

    init(base: SourceActionRunning, admission: SourcePipelineAdmission = .shared) {
        self.base = base
        self.admission = admission
    }

    func runSearch(
        source: NormalizedBookSource,
        keyword: String,
        page: Int
    ) async throws -> ([SearchBookItem], SourceRunReport) {
        try await admission.withPermit(alias: source.alias, stage: "search") {
            try await base.runSearch(source: source, keyword: keyword, page: page)
        }
    }

    func runSearch(
        source: NormalizedBookSource,
        keyword: String,
        page: Int,
        usesXBSKeywordPrefilter: Bool
    ) async throws -> ([SearchBookItem], SourceRunReport) {
        try await admission.withPermit(alias: source.alias, stage: "search") {
            try await base.runSearch(
                source: source,
                keyword: keyword,
                page: page,
                usesXBSKeywordPrefilter: usesXBSKeywordPrefilter
            )
        }
    }

    func runBookWorld(
        source: NormalizedBookSource,
        category: String,
        filterKey: String?,
        filterValue: String?,
        extraFilters: [String: String],
        actionOverride: NormalizedSourceAction?,
        pageIndex: Int
    ) async throws -> ([SearchBookItem], SourceRunReport) {
        try await admission.withPermit(alias: source.alias, stage: "explore") {
            try await base.runBookWorld(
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

    func runBookDetail(
        source: NormalizedBookSource,
        inputURL: String,
        book: [String: String]
    ) async throws -> (BookDetailModel, SourceRunReport) {
        try await admission.withPermit(alias: source.alias, stage: "detail") {
            try await base.runBookDetail(source: source, inputURL: inputURL, book: book)
        }
    }

    func runChapterList(
        source: NormalizedBookSource,
        inputURL: String,
        book: [String: String],
        runPreUpdateJs: Bool
    ) async throws -> ([ChapterItem], SourceRunReport) {
        try await admission.withPermit(alias: source.alias, stage: "toc") {
            try await base.runChapterList(
                source: source,
                inputURL: inputURL,
                book: book,
                runPreUpdateJs: runPreUpdateJs
            )
        }
    }

    func runChapterContent(
        source: NormalizedBookSource,
        inputURL: String,
        maxPageCount: Int,
        nextChapterURL: String?,
        chapterTitle: String?,
        book: [String: String]
    ) async throws -> (ChapterContentModel, SourceRunReport) {
        try await admission.withPermit(alias: source.alias, stage: "content") {
            try await base.runChapterContent(
                source: source,
                inputURL: inputURL,
                maxPageCount: maxPageCount,
                nextChapterURL: nextChapterURL,
                chapterTitle: chapterTitle,
                book: book
            )
        }
    }

    /// 目录带来的章节变量要原样传给底层运行器，不能在这里掉队。
    func runChapterContent(
        source: NormalizedBookSource,
        inputURL: String,
        maxPageCount: Int,
        nextChapterURL: String?,
        chapterTitle: String?,
        book: [String: String],
        chapterVariables: [String: String]
    ) async throws -> (ChapterContentModel, SourceRunReport) {
        try await admission.withPermit(alias: source.alias, stage: "content") {
            try await base.runChapterContent(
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

    func runChapterReviews(
        source: NormalizedBookSource,
        chapterURL: String,
        title: String?,
        nextChapterURL: String?
    ) async throws -> ([LegadoChapterReviewItem], SourceRunReport) {
        try await admission.withPermit(alias: source.alias, stage: "reviews") {
            try await base.runChapterReviews(
                source: source,
                chapterURL: chapterURL,
                title: title,
                nextChapterURL: nextChapterURL
            )
        }
    }

    /// 批量正文：底层不支持时照既有装饰器的写法返回「不支持」报告，让调用方退回单章下载，
    /// 不能因为多了这一层就把能力吃掉或改成抛错。
    func runBatchContent(
        source: NormalizedBookSource,
        book: [String: String],
        chapters: [ChapterItem],
        batchContext: BatchContentContext?
    ) async throws -> ([ChapterItem], SourceRunReport) {
        try await admission.withPermit(alias: source.alias, stage: "batchContent") {
            if let batchRunner = base as? BatchContentSourceActionRunning {
                return try await batchRunner.runBatchContent(
                    source: source,
                    book: book,
                    chapters: chapters,
                    batchContext: batchContext
                )
            }
            return (chapters, SourceRunReport(
                sourceID: source.alias,
                sourceName: source.sourceName,
                actionID: "batchContent",
                success: false,
                runtimeEngine: "legado",
                requestURL: nil,
                message: "底层运行器不支持批量正文",
                elapsedMs: 0
            ))
        }
    }
}
