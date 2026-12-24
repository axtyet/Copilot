import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum ShelfResumeBook: Identifiable {
    enum ID: Hashable {
        case online(String)
        case local(String)

        var key: String {
            switch self {
            case .online(let id): return "online:\(id)"
            case .local(let id): return "local:\(id)"
            }
        }
    }

    case online(BookshelfItemViewData)
    case local(LocalBook)

    var id: ID {
        switch self {
        case .online(let book): return .online(book.bookID)
        case .local(let book): return .local(book.id)
        }
    }

    var title: String {
        switch self {
        case .online(let book): return book.title
        case .local(let book): return book.title
        }
    }

    var date: Date {
        switch self {
        case .online(let book): return book.updatedAt
        case .local(let book): return book.lastReadAt ?? book.importedAt
        }
    }

    var hasPosition: Bool {
        switch self {
        case .online(let book): return !book.chapterURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .local(let book): return book.lastReadAt != nil
        }
    }

    var subtitle: String {
        switch self {
        case .online(let book):
            return book.chapterTitle.isEmpty ? book.author : book.chapterTitle
        case .local(let book):
            if book.format == .pdf { return String(localized: "读到第 \(max(0, book.chapterIndex) + 1) 页 · PDF") }
            if book.lastReadAt != nil, book.chapters.indices.contains(book.chapterIndex) {
                return book.chapters[book.chapterIndex].title
            }
            return book.author
        }
    }

    var latestChapterTitle: String? {
        guard case .online(let book) = self else { return nil }
        return [book.latestCachedChapterTitle, book.cachedChapters?.last?.title]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    static func latest(online: [BookshelfItemViewData], local: [LocalBook],
                       lastReading: LastActualReadingRecord?) -> Self? {
        // 与冷启动共用实际阅读记录。更新书籍资料、刷新章节都可能改动 updatedAt。
        if let record = lastReading {
            if record.isLocal {
                if let book = local.first(where: { $0.id == record.bookID }) { return .local(book) }
            } else if let item = online.first(where: {
                $0.bookID == record.bookID && !$0.chapterURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) {
                return .online(item)
            }
            // 最近阅读记录对应的书已不在当前书架或链接暂不可用时，继续向后回退，
            // 不能因为这一条记录没匹配上就让顶部「阅读进度」卡片整体消失。
        }
        // 旧版书库没有实际阅读记录时，仅从已保存进度的书里选择。
        let books = online.lazy.map(Self.online)
        let files = local.lazy.map(Self.local)
        func newest(_ a: Self?, _ b: Self) -> Self? {
            guard b.hasPosition else { return a }
            guard let a else { return b }
            if a.date == b.date { return a.id.key < b.id.key ? a : b }
            return a.date > b.date ? a : b
        }
        return files.reduce(books.reduce(nil, newest), newest)
    }
}

struct ShelfResumeCard: View {
    let book: ShelfResumeBook
    let kind: ReaderDestinationKind
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var actionTitle: String {
        switch kind {
        case .audio: return String(localized: "继续收听")
        case .video: return String(localized: "继续观看")
        case .text, .comic: return String(localized: "继续阅读")
        }
    }

    var body: some View {
        let latestChapter = book.latestChapterTitle
        HStack(alignment: .center, spacing: 14) {
            if !dynamicTypeSize.isAccessibilitySize {
                cover
                    .id(book.id)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(book.hasPosition ? String(localized: "阅读进度") : String(localized: "未读"))
                    .appFont(size: 11, weight: .semibold)
                    .foregroundStyle(InkPaper.accent)
                Text(book.title)
                    .appFont(size: 21, weight: .semibold)
                    .foregroundStyle(InkPaper.ink)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 2)
                if !book.subtitle.isEmpty, book.subtitle != latestChapter {
                    Text(verbatim: book.subtitle)
                        .appFont(size: 12)
                        .foregroundStyle(InkPaper.inkSecondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                }
                if let latestChapter {
                    Text("最新章节 \(latestChapter)")
                        .appFont(size: 12)
                        .foregroundStyle(InkPaper.inkSecondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "arrow.right")
                .appFont(size: 14, weight: .semibold)
                .foregroundStyle(Self.arrowForeground(in: AppSkinPalette.active))
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 8).fill(InkPaper.accent))
                .accessibilityHidden(true)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 20)
                .fill(InkPaper.surface.opacity(reduceTransparency ? 1 : 0.96))
                .shadow(color: InkPaper.ink.opacity(0.09), radius: 10, x: 0, y: 5)
        }
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(InkPaper.outline, lineWidth: 1))
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var cover: some View {
        switch book {
        case .online(let item):
            AppBookCoverView(sourceID: item.sourceID, coverURL: item.coverURL,
                localPath: item.localCoverPath, title: item.title, sourceType: item.sourceType,
                preset: .custom(width: 78, height: 110, cornerRadius: 6))
        case .local(let item):
            LocalBookCover(book: item, width: 78, height: 110)
                .frame(width: 78, height: 110)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    // MARK: - 箭头前景高对比解析

    #if canImport(UIKit)
    nonisolated static func arrowForeground(in palette: AppSkinPalette = AppSkinPalette.active) -> Color {
        Color(uiColor: UIColor { traits in
            arrowForegroundUI(in: palette, traitCollection: traits)
        })
    }

    nonisolated static func arrowForegroundUI(in palette: AppSkinPalette, traitCollection: UITraitCollection) -> UIColor {
        let luminance = MTSKLightWipeTransitionSpec.relativeLuminance(
            of: palette.ui(.inkAccent),
            traitCollection: traitCollection
        ) ?? 0
        return luminance >= 0.5
            ? InkPaperRaw.ink.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
            : .white
    }
    #else
    nonisolated static func arrowForeground(in palette: AppSkinPalette = AppSkinPalette.active) -> Color {
        .white
    }
    #endif

}
