import SwiftUI

struct ReaderParagraphSource {
    let sourceID: String
    let context: XBSCommunityContext
}

struct ReaderParagraphSelection: Identifiable {
    let id = UUID()
    let context: XBSCommunityContext
    let chapter: XBSParagraphChapter
    let mark: ReaderParagraphMark
}

/// 段评条目子回复的按需加载状态机。
/// 用请求代次隔离过期回调，避免快速收起/重开同一条时的旧结果覆盖新结果。
@MainActor
final class ReaderParagraphReplyLoader: ObservableObject {
    @Published private(set) var expandedReviewID: String?
    @Published private(set) var replies: [XBSReview]?
    @Published private(set) var isLoading = false
    @Published private(set) var failed = false
    /// 仅用于测试断言：记录已发出的子回复请求次数。
    private(set) var requestCount = 0

    private var generation = 0
    private var currentTask: Task<Void, Never>?

    func isExpanded(_ review: XBSReview) -> Bool { expandedReviewID == review.id }

    func toggle(_ review: XBSReview, context: XBSCommunityContext,
                chapter: XBSParagraphChapter, mark: ReaderParagraphMark) {
        if expandedReviewID == review.id {
            collapse()
        } else {
            load(review, context: context, chapter: chapter, mark: mark)
        }
    }

    /// 失败后「轻点重试」：保持展开态，直接发起新请求，不先收起。
    func retry(_ review: XBSReview, context: XBSCommunityContext,
               chapter: XBSParagraphChapter, mark: ReaderParagraphMark) {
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

    private func load(_ review: XBSReview, context: XBSCommunityContext,
                      chapter: XBSParagraphChapter, mark: ReaderParagraphMark) {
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
                let items = try await context.kernel.paragraphReplies(
                    source: context.source, normalized: context.normalized, chapter: chapter,
                    index: mark.index, text: mark.text, review: review
                )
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
    @State private var reviews: [XBSReview]?
    @State private var failed = false
    @StateObject private var replyLoader = ReaderParagraphReplyLoader()

    private var canExpandReplies: Bool {
        selection.context.source.paragraphRules?.hasReplyRules == true
    }

    var body: some View {
        NavigationView {
            List {
                Text(selection.mark.text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .accessibilityIdentifier("paragraph.excerpt")
                if failed {
                    Button("加载段评失败，轻点重试") { attempt += 1 }
                } else if let reviews {
                    if reviews.isEmpty {
                        Text("暂无段评").foregroundStyle(.secondary)
                    } else {
                        ForEach(reviews.indices, id: \.self) { index in
                            let review = reviews[index]
                            let expanded = replyLoader.isExpanded(review)
                            XBSReviewRow(sourceID: selection.context.normalized.alias, review: review, isParagraph: true,
                                         replies: expanded ? replyLoader.replies : nil,
                                         isLoadingReplies: expanded && replyLoader.isLoading,
                                         repliesFailed: expanded && replyLoader.failed,
                                         showsReplyToggle: canExpandReplies,
                                         repliesExpanded: expanded) {
                                guard canExpandReplies else { return }
                                replyLoader.toggle(review, context: selection.context,
                                                   chapter: selection.chapter, mark: selection.mark)
                            } onRetryReplies: {
                                guard canExpandReplies else { return }
                                replyLoader.retry(review, context: selection.context,
                                                  chapter: selection.chapter, mark: selection.mark)
                            }
                                .accessibilityElement(children: .contain)
                        }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .listStyle(.plain)
            .navigationTitle("段评")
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
            let context = selection.context
            do {
                let items = try await context.kernel.paragraphReviews(
                    source: context.source, normalized: context.normalized, chapter: selection.chapter,
                    index: selection.mark.index, text: selection.mark.text
                )
                guard !Task.isCancelled else { return }
                reviews = items
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
