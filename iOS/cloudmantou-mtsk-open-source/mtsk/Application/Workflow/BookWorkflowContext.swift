//
//  BookWorkflowContext.swift
//  mtsk
//
//  Created by Codex on 2026/9/10.
//

import Foundation

/// Unifying runtime workflow context connecting Search, Detail, Chapter List, and Reader.
///
/// Keeps track of book identity, source selection, loaded detail, full chapter list,
/// selected chapter, and reading locator across navigation transitions.
///
/// Crucially, preserves `ChapterItem.ruleVariables` throughout navigation lifecycles.
struct BookWorkflowContext: Hashable, Sendable {
    let sourceID: String
    let detailURL: String
    let bookID: String

    var searchItem: SearchBookItem?
    var detail: BookDetailModel?
    var chapters: [ChapterItem]
    var selectedChapter: ChapterItem?
    var progress: ReadingProgressEntry?
    var locator: ReaderLocator?

    init(
        sourceID: String,
        detailURL: String,
        bookID: String? = nil,
        searchItem: SearchBookItem? = nil,
        detail: BookDetailModel? = nil,
        chapters: [ChapterItem] = [],
        selectedChapter: ChapterItem? = nil,
        progress: ReadingProgressEntry? = nil,
        locator: ReaderLocator? = nil
    ) {
        self.sourceID = sourceID
        self.detailURL = detailURL
        let resolvedBookID = bookID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let resolvedBookID, !resolvedBookID.isEmpty {
            self.bookID = resolvedBookID
        } else {
            self.bookID = "\(sourceID)::\(detailURL)"
        }
        self.searchItem = searchItem
        self.detail = detail
        self.chapters = chapters
        self.selectedChapter = selectedChapter
        self.progress = progress
        self.locator = locator
    }

    init(searchItem: SearchBookItem, preferredBookID: String? = nil) {
        self.init(
            sourceID: searchItem.sourceID,
            detailURL: searchItem.detailUrl,
            bookID: preferredBookID ?? searchItem.id,
            searchItem: searchItem
        )
    }

    init(bookshelfItem: BookshelfItemViewData) {
        self.init(
            sourceID: bookshelfItem.sourceID,
            detailURL: bookshelfItem.detailURL ?? "",
            bookID: bookshelfItem.bookID,
            searchItem: bookshelfItem.asSearchBookItem(),
            chapters: bookshelfItem.cachedChapters ?? []
        )
    }

    init?(route: AppRoute) {
        switch route {
        case .bookDetail(let sourceID, let detailURL, let bookID):
            self.init(sourceID: sourceID, detailURL: detailURL, bookID: bookID)
        case .chapterList(let sourceID, let detailURL, let bookID):
            self.init(sourceID: sourceID, detailURL: detailURL, bookID: bookID)
        case .reader(let bookID, let sourceID, let locator):
            let detailURL = locator?.chapterURL ?? ""
            self.init(sourceID: sourceID, detailURL: detailURL, bookID: bookID, locator: locator)
        default:
            return nil
        }
    }

    func withDetail(_ detail: BookDetailModel) -> BookWorkflowContext {
        var copy = self
        copy.detail = detail
        return copy
    }

    func withChapters(_ chapters: [ChapterItem]) -> BookWorkflowContext {
        var copy = self
        copy.chapters = chapters
        if let currentSelected = copy.selectedChapter,
           let updated = chapters.first(where: { $0.url == currentSelected.url }) {
            // Preserve updated chapter metadata while ensuring ruleVariables are not lost
            copy.selectedChapter = updated.ruleVariables.isEmpty && !currentSelected.ruleVariables.isEmpty
                ? updated.withRuleVariables(currentSelected.ruleVariables)
                : updated
        }
        return copy
    }

    func withSelectedChapter(_ chapter: ChapterItem) -> BookWorkflowContext {
        var copy = self
        copy.selectedChapter = chapter
        return copy
    }

    func withProgress(_ progress: ReadingProgressEntry) -> BookWorkflowContext {
        var copy = self
        copy.progress = progress
        if let locator = progress.locator {
            copy.locator = locator
        }
        return copy
    }

    func withLocator(_ locator: ReaderLocator) -> BookWorkflowContext {
        var copy = self
        copy.locator = locator
        return copy
    }

    /// Converts this workflow context to a route for detail presentation.
    func toDetailRoute() -> AppRoute {
        .bookDetail(sourceID: sourceID, detailURL: detailURL, bookID: bookID)
    }

    /// Converts this workflow context to a route for chapter list presentation.
    func toChapterListRoute() -> AppRoute {
        .chapterList(sourceID: sourceID, detailURL: detailURL, bookID: bookID)
    }

    /// Converts this workflow context to a route for reader presentation.
    func toReaderRoute() -> AppRoute {
        .reader(bookID: bookID, sourceID: sourceID, locator: locator)
    }
}
