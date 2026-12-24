//
//  ComicCatalogSheet.swift
//  mtsk
//
//  漫画目录：复用文字阅读器的 CatalogPageView 与统一全屏目录壳子（ReaderCatalogSwipeDismissContainer）。
//

import SwiftUI

/// 漫画目录内容：由统一全屏目录壳子承载，使用阅读器全屏目录布局与手势退场。
struct ComicCatalogPanel: View {
    let chapters: [ComicChapterDescriptor]
    let sourceID: String
    let bookURL: String?
    let currentChapterIndex: Int
    let onSelectChapter: (Int) -> Void
    var onRequestSourceSwitch: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil
    /// 外层全屏目录转场正在跟手拖动退出时，暂停行内手势与快速栏收起。
    var isInteractiveDismissing: Bool = false

    @State private var isReversed = false
    @State private var searchText = ""

    var body: some View {
        CatalogPageView(
            chapters: chapterItems,
            currentChapterID: currentChapterID,
            cachedChapterIDs: [],
            bookmarks: [],
            showsBookmarks: false,
            isLoading: false,
            errorMessage: nil,
            isReversed: $isReversed,
            selectedSegment: .constant(0),
            searchText: $searchText,
            onClose: { onClose?() },
            onSelectChapter: { item in onSelectChapter(item.index) },
            onSelectBookmark: { _ in },
            onRefresh: nil,
            onSwitchSource: onRequestSourceSwitch,
            presentationContext: .readerFullscreen,
            isInteractiveDismissing: isInteractiveDismissing,
            closeButtonSystemImage: nil
        )
    }

    private var chapterItems: [ChapterItem] {
        chapters.map { $0.chapterItem(sourceID: sourceID, fallbackBookURL: bookURL) }
    }

    private var currentChapterID: String? {
        guard let current = chapters.first(where: { $0.index == currentChapterIndex }) else { return nil }
        return "\(sourceID)::\(current.bookURL ?? bookURL ?? "")::\(current.url)"
    }
}
