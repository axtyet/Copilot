import SwiftUI

extension XBSCommunityContext: ParagraphReviewProviding {
    var reviewSourceID: String { normalized.alias }

    func counts(for chapter: ParagraphReviewChapter) async throws -> [ParagraphReviewChapter.Count] {
        try await kernel.paragraphCounts(source: source, normalized: normalized, chapter: chapter)
    }

    func reviews(for chapter: ParagraphReviewChapter, paragraph: ParagraphReviewChapter.Count,
                 text: String, page: Int) async throws -> ParagraphReviewPage {
        let items = try await kernel.paragraphReviews(source: source, normalized: normalized, chapter: chapter,
                                                       index: paragraph.index, text: text)
        return ParagraphReviewPage(items: items, hasMore: false)
    }

    func canExpand(_ review: SourceReview) -> Bool { source.paragraphRules?.hasReplyRules == true }

    func replies(to review: SourceReview, chapter: ParagraphReviewChapter,
                 paragraph: ParagraphReviewChapter.Count, text: String) async throws -> [SourceReview] {
        try await kernel.paragraphReplies(source: source, normalized: normalized, chapter: chapter,
                                           index: paragraph.index, text: text, review: review)
    }
}

struct ReaderParagraphSource {
    let sourceID: String
    let context: any ParagraphReviewProviding
}

/// 段评预查与缓存策略：只查可见章和下一可读章，上一章靠缓存；
/// 气泡层按最近使用保留有限章数，翻回去不重复请求。
enum ReaderParagraphPrefetchPolicy {
    static let cacheLimit = 8

    /// 从页面窗口候选下标里选目标：可见章 + 下一可读章（跳过卷等不可读下标）。
    /// 可见章不在候选里时（目录跳章后可见状态还没更新）以打开时的当前章为准。
    static func targetChapterIndexes(visibleIndex: Int, currentIndex: Int, candidateIndexes: [Int]) -> [Int] {
        let base = candidateIndexes.contains(visibleIndex) ? visibleIndex : currentIndex
        var result: [Int] = []
        if candidateIndexes.contains(base) { result.append(base) }
        if let next = candidateIndexes.filter({ $0 > base }).min() { result.append(next) }
        return result
    }

    /// 把本次用到的章节移到最近使用末尾，淘汰超出上限的最旧章节。
    /// 返回淘汰后的顺序（旧 → 新）；keeping 里的章节永不淘汰。
    static func updatedOrder(_ order: [String], touching: [String], keeping: Set<String>,
                             limit: Int = cacheLimit) -> [String] {
        var result = order.filter { !touching.contains($0) }
        result.append(contentsOf: touching)
        while result.count > limit, let victim = result.firstIndex(where: { !keeping.contains($0) }) {
            result.remove(at: victim)
        }
        return result
    }
}

struct ReaderParagraphSelection: Identifiable {
    let id = UUID()
    let context: any ParagraphReviewProviding
    let chapter: ParagraphReviewChapter
    let mark: ReaderParagraphMark

    /// 章评和同书其他来源没有本页正文坐标。使用目标书源自己的段号，不传入当前来源的正文。
    static func summary(context: any ParagraphReviewProviding, chapter: ParagraphReviewChapter,
                        count: ParagraphReviewChapter.Count) -> Self {
        let text = count.index == -1 ? chapter.title : String(localized: "第 \(count.index + 1) 段")
        let mark = ReaderParagraphMark(index: count.index, end: 0, text: text, count: count.count, data: count.data)
        return .init(context: context, chapter: chapter, mark: mark)
    }
}

/// 段评条目子回复的按需加载状态机。
/// 用请求代次隔离过期回调，避免快速收起/重开同一条时的旧结果覆盖新结果。
@MainActor
final class ReaderParagraphReplyLoader: ObservableObject {
    @Published private(set) var expandedReviewID: String?
    @Published private(set) var replies: [SourceReview]?
    @Published private(set) var isLoading = false
    @Published private(set) var failed = false
    /// 仅用于测试断言：记录已发出的子回复请求次数。
    private(set) var requestCount = 0

    private var generation = 0
    private var currentTask: Task<Void, Never>?

    func isExpanded(_ review: SourceReview) -> Bool { expandedReviewID == review.id }

    func toggle(_ review: SourceReview, context: any ParagraphReviewProviding,
                chapter: ParagraphReviewChapter, mark: ReaderParagraphMark) {
        if expandedReviewID == review.id {
            collapse()
        } else {
            load(review, context: context, chapter: chapter, mark: mark)
        }
    }

    /// 失败后「轻点重试」：保持展开态，直接发起新请求，不先收起。
    func retry(_ review: SourceReview, context: any ParagraphReviewProviding,
               chapter: ParagraphReviewChapter, mark: ReaderParagraphMark) {
        load(review, context: context, chapter: chapter, mark: mark)
    }

    func collapse() {
        generation += 1
        currentTask?.cancel()
        currentTask = nil
        expandedReviewID = nil
        replies = nil
        isLoading = false
        failed = false
    }

    private func load(_ review: SourceReview, context: any ParagraphReviewProviding,
                      chapter: ParagraphReviewChapter, mark: ReaderParagraphMark) {
        generation += 1
        let token = generation
        currentTask?.cancel()
        expandedReviewID = review.id
        replies = nil
        failed = false
        isLoading = true
        requestCount += 1
        currentTask = Task { [weak self] in
            do {
                let items = try await context.replies(to: review, chapter: chapter, paragraph: mark.paragraph, text: mark.text)
                guard let self, !Task.isCancelled, token == self.generation,
                      self.expandedReviewID == review.id else { return }
                self.replies = items
                self.isLoading = false
                self.failed = false
            } catch {
                guard let self, !Task.isCancelled, token == self.generation,
                      self.expandedReviewID == review.id else { return }
                self.failed = true
                self.isLoading = false
            }
        }
    }
}

/// 列表在用户点击后按需加载，关闭弹窗时 SwiftUI 取消当前任务。
struct ReaderParagraphReviewSheet: View {
    let selection: ReaderParagraphSelection
    @Environment(\.dismiss) private var dismiss
    @State private var attempt = 0
    @State private var reviews: [SourceReview]?
    @State private var failed = false
    @StateObject private var replyLoader = ReaderParagraphReplyLoader()

    @State private var page = 1
    @State private var hasMore = false
    @State private var loading = false

    var body: some View {
        NavigationView {
            List {
                Text(selection.mark.text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .accessibilityIdentifier("paragraph.excerpt")
                if let reviews {
                    if reviews.isEmpty {
                        Text("暂无段评").foregroundStyle(.secondary)
                    } else {
                        ForEach(reviews.indices, id: \.self) { index in
                            ReaderParagraphReviewRow(selection: selection, review: reviews[index], replyLoader: replyLoader)
                                .accessibilityElement(children: .contain)
                        }
                    }
                }
                if failed {
                    Button("加载段评失败，轻点重试") { attempt += 1 }
                } else if loading || reviews == nil {
                    ProgressView().frame(maxWidth: .infinity)
                } else if hasMore {
                    Button("加载更多段评") { attempt += 1 }
                        .accessibilityIdentifier("paragraph.more")
                }
            }
            .listStyle(.plain)
            .navigationTitle(selection.mark.index == -1 ? "章评" : "段评")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .task(id: attempt) {
            failed = false
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                let result = try await selection.context.reviews(
                    for: selection.chapter, paragraph: selection.mark.paragraph, text: selection.mark.text, page: page
                )
                guard !Task.isCancelled else { return }
                var existing = reviews ?? []
                var seen = Set(existing.map(\.id))
                let nextItems = page == 1 ? result.items : result.items.filter { seen.insert($0.id).inserted }
                existing.append(contentsOf: nextItems)
                reviews = existing
                hasMore = result.hasMore && !nextItems.isEmpty
                page += 1
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .onDisappear { replyLoader.collapse() }
    }
}

/// List 会复用正文未变的行，回复状态在行内直接观察。
private struct ReaderParagraphReviewRow: View {
    let selection: ReaderParagraphSelection
    let review: SourceReview
    @ObservedObject var replyLoader: ReaderParagraphReplyLoader

    var body: some View {
        let expanded = replyLoader.isExpanded(review)
        XBSReviewRow(sourceID: selection.context.reviewSourceID, review: review, isParagraph: true,
                     replies: expanded ? replyLoader.replies : nil,
                     isLoadingReplies: expanded && replyLoader.isLoading,
                     repliesFailed: expanded && replyLoader.failed,
                     showsReplyToggle: selection.context.canExpand(review),
                     repliesExpanded: expanded) {
            replyLoader.toggle(review, context: selection.context,
                               chapter: selection.chapter, mark: selection.mark)
        } onRetryReplies: {
            replyLoader.retry(review, context: selection.context,
                              chapter: selection.chapter, mark: selection.mark)
        }
    }
}
