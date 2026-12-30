import Foundation

/// 一条书评或帖子。
struct SourceReview: Identifiable, Hashable, Sendable {
    let id: String
    let title: String?
    let detail: String?
    let author: String?
    let avatar: String?
    let time: String?
    let score: String?
    let replyCount: String?
    var remoteID: String? = nil
    var replies: [SourceReview] = []
    var imageURL: URL? = nil
    var audioURL: URL? = nil
}

/// 用目录项原始信息构造请求，章 ID 全程保留字符串（可能超过 JS 的安全整数范围）。
struct ParagraphReviewChapter: Sendable {
    let url: String
    let title: String
    let index: Int
    let book: [String: String]
    let variables: [String: String]

    var nextChapterURL: String? = nil

    /// 段号及其可选评论数。计数解析仍可只输出逗号段号串，也可以输出数量（见 `entries`）。
    struct Count: Equatable, Sendable {
        let index: Int
        let count: Int?
        /// 仅传回产生这个计数的书源。段号已转换为从零开始的正文行号，-1 表示章评。
        var data: String? = nil
    }
}

struct ParagraphReviewPage: Sendable {
    let items: [SourceReview]
    let hasMore: Bool
}

/// 阅读器只关心段号、可展示的评论和下一页。来源各自解释请求参数与返回格式。
protocol ParagraphReviewProviding {
    var reviewSourceID: String { get }
    func counts(for chapter: ParagraphReviewChapter) async throws -> [ParagraphReviewChapter.Count]
    func reviews(for chapter: ParagraphReviewChapter, paragraph: ParagraphReviewChapter.Count,
                 text: String, page: Int) async throws -> ParagraphReviewPage
    func canExpand(_ review: SourceReview) -> Bool
    func replies(to review: SourceReview, chapter: ParagraphReviewChapter,
                 paragraph: ParagraphReviewChapter.Count, text: String) async throws -> [SourceReview]
}
