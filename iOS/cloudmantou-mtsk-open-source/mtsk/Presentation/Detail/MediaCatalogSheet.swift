//
//  MediaCatalogSheet.swift
//  mtsk
//
//  漫画/视频详情页的「查看所有目录」：复用文字目录的 CatalogPageView，
//  点选章节或选集后由详情页从该项打开漫画阅读器 / 视频播放页。
//

import SwiftUI

struct MediaCatalogSheet: View {
    let fanjianMode: Int
    let currentChapterURL: String?
    let currentChapterTitle: String?
    let load: () async -> Result<[ChapterItem], MediaCatalogError>
    let onSelect: (ChapterItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var chapters: [ChapterItem] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var isReversed = false
    @State private var searchText = ""

    var body: some View {
        CatalogPageView(
            chapters: chapters,
            currentChapterID: currentChapterID,
            cachedChapterIDs: [],
            bookmarks: [],
            showsBookmarks: false,
            isLoading: isLoading,
            errorMessage: errorMessage,
            isReversed: $isReversed,
            selectedSegment: .constant(0),
            searchText: $searchText,
            onClose: { dismiss() },
            onSelectChapter: { chapter in
                guard !chapter.isVolume else { return }
                onSelect(chapter)
            },
            onSelectBookmark: { _ in },
            onRefresh: { Task { await reload() } },
            onSwitchSource: nil,
            accent: XiangseStyle.accent,
            conversionMode: fanjianMode
        )
        .task { await reload() }
        .hidesNavigationBarCompat()
        .hidesTabBarOnPush()
    }

    private var currentChapterID: String? {
        Self.currentChapterID(in: chapters, url: currentChapterURL, title: currentChapterTitle)
    }

    /// 先按章节地址找（同名的「番外」「第01集」不会认错），找不到再按标题。
    static func currentChapterID(in chapters: [ChapterItem], url: String?, title: String?) -> String? {
        if let url, !url.isEmpty, let match = chapters.first(where: { !$0.isVolume && $0.url == url }) {
            return match.id
        }
        guard let title, !title.isEmpty else { return nil }
        return chapters.first { !$0.isVolume && $0.title == title }?.id
    }

    private func reload() async {
        isLoading = true
        errorMessage = nil
        switch await load() {
        case .success(let loaded):
            chapters = loaded
        case .failure(let error):
            chapters = []
            errorMessage = error.message
        }
        isLoading = false
    }
}
