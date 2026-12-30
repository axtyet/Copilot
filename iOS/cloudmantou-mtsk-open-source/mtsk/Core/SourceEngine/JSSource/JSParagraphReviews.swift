import Foundation

/// 单文件书源的段评协议。只在这里转换段号，阅读器与 XBS 均使用从零起算的非空行。
struct JSParagraphReviews: ParagraphReviewProviding {
    let reviewSourceID: String
    let source: LegadoBookSource
    let runner: JSSourceActionRunner
    private let declaresReplies: Bool

    init(reviewSourceID: String, source: LegadoBookSource, runner: JSSourceActionRunner) {
        self.reviewSourceID = reviewSourceID
        self.source = source
        self.runner = runner
        declaresReplies = source.mainJs?.contains("getReviewReplies") == true
    }

    func counts(for chapter: ParagraphReviewChapter) async throws -> [ParagraphReviewChapter.Count] {
        let result = try await runner.reviewCall("getReviewSummary", source: source, chapter: chapter, arguments: [])
        let json = try JSSourceMarshaller.requiredText(result, function: "getReviewSummary")
        guard let json else { return [] }
        guard let rows = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Any] else {
            throw ReaderError.parserFailure("getReviewSummary 应返回段评数组")
        }
        var counts: [Int: ParagraphReviewChapter.Count] = [:]
        for case let row as [String: Any] in rows {
            try Task.checkCancellation()
            guard let number = Self.integer(row["paraIndex"]), number == -1 || number > 0,
                  let count = Self.integer(row["count"]), count > 0 else { continue }
            let index = number == -1 ? -1 : number - 1
            // 重复段号以后一次为准，数量与回传参数必须来自同一行。
            counts[index] = .init(index: index, count: count, data: JSSourceMarshaller.scalarString(row["paraData"]))
        }
        return counts.values.sorted { $0.index < $1.index }
    }

    func reviews(for chapter: ParagraphReviewChapter, paragraph: ParagraphReviewChapter.Count,
                 text: String, page: Int) async throws -> ParagraphReviewPage {
        try await fetch(chapter: chapter, paragraph: paragraph, page: page, reviewID: nil)
    }

    func canExpand(_ review: SourceReview) -> Bool {
        !review.replies.isEmpty || canRequestReplies(review)
    }

    private func canRequestReplies(_ review: SourceReview) -> Bool {
        guard review.remoteID != nil, declaresReplies else { return false }
        if let count = review.replyCount.flatMap(Int.init) { return count > review.replies.count }
        return true
    }

    func replies(to review: SourceReview, chapter: ParagraphReviewChapter,
                 paragraph: ParagraphReviewChapter.Count, text: String) async throws -> [SourceReview] {
        guard canRequestReplies(review), let id = review.remoteID else { return review.replies }
        let result = try await fetch(chapter: chapter, paragraph: paragraph, page: 1, reviewID: id)
        var seen = Set(review.replies.map(\.id))
        return review.replies + result.items.filter { seen.insert($0.id).inserted }
    }

    private func fetch(chapter: ParagraphReviewChapter, paragraph: ParagraphReviewChapter.Count,
                       page: Int, reviewID: String?) async throws -> ParagraphReviewPage {
        guard page > 0, paragraph.index >= -1, paragraph.index < Int(Int32.max) else {
            throw ReaderError.invalidRequestInfo
        }
        let index = paragraph.index == -1 ? -1 : paragraph.index + 1
        let function = reviewID == nil ? "getReviewDetail" : "getReviewReplies"
        var arguments: [JSSourceEngine.Argument] = [
            .init("paraIndex", index), .init("paraData", paragraph.data ?? String(index))
        ]
        if let reviewID { arguments.append(.init("reviewId", reviewID)) }
        arguments.append(.init("page", page))
        let result = try await runner.reviewCall(function, source: source, chapter: chapter, arguments: arguments)
        if reviewID != nil, result == .missing { return .init(items: [], hasMore: false) }
        guard let json = try JSSourceMarshaller.requiredText(result, function: function) else {
            return .init(items: [], hasMore: false)
        }
        guard let payload = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let rows = payload["items"] as? [Any] else {
            throw ReaderError.parserFailure("\(function) 缺少 items 数组")
        }
        let items = try Self.parse(rows, base: chapter.url, flatten: reviewID != nil)
        guard rows.isEmpty || !items.isEmpty else {
            throw ReaderError.parserFailure("\(function) 没有可显示的评论")
        }
        return .init(items: items, hasMore: !items.isEmpty && Self.text(payload["nextPageUrl"]) != nil)
    }

    /// 详情保留顶层评论，子回复按原顺序展开。以迭代方式访问嵌套数组。
    private static func parse(_ rows: [Any], base: String, flatten: Bool) throws -> [SourceReview] {
        var pending = Array(rows.reversed())
        var result: [SourceReview] = []
        var seen = Set<String>()
        while let row = pending.popLast() {
            try Task.checkCancellation()
            guard let object = row as? [String: Any] else { continue }
            let replies = object["replies"] as? [Any] ?? []
            if flatten { pending.append(contentsOf: replies.reversed()) }
            guard var item = parseItem(object, base: base), seen.insert(item.id).inserted else { continue }
            if !flatten, !replies.isEmpty {
                item.replies = try parse(replies, base: base, flatten: true)
            }
            result.append(item)
        }
        return result
    }

    private static func parseItem(_ item: [String: Any], base: String) -> SourceReview? {
        func url(_ value: Any?) -> URL? {
            guard let raw = text(value), let path = URLNormalizer().absoluteURL(base: base, path: raw),
                  let url = URL(string: path), ["http", "https"].contains(url.scheme?.lowercased()),
                  url.host?.isEmpty == false else { return nil }
            return url
        }
        let raw = text(item["content"])
        var body = item["content"] as? [String: Any]
        if let raw, raw.first == "{",
           let decoded = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
           decoded["text"] != nil || decoded["img"] != nil || decoded["audio"] != nil {
            body = decoded
        }
        let image = url(body?["img"])
        let audio = url(body?["audio"])
        var detail = body == nil ? raw : text(body?["text"])
        guard detail != nil || image != nil || audio != nil else { return nil }
        if let replyTo = text(body?["replyToName"]), let content = detail {
            detail = "回复 \(replyTo)：" + content
        }
        let author = text(item["name"])
        let time = text(body?["time"] ?? item["time"])
        let id = text(item["id"])
        let anonymous = [author, time, detail, image?.absoluteString, audio?.absoluteString].map { $0 ?? "" }.joined(separator: "\n")
        let badges = (item["badge"] as? [Any])?.compactMap(text).joined(separator: " ") ?? text(item["badge"])
        return SourceReview(
            id: id.map { "js:" + $0 } ?? "local:" + anonymous, title: badges, detail: detail,
            author: author, avatar: url(item["avatar"])?.absoluteString, time: time,
            score: integer(body?["likeCount"] ?? item["likeCount"]).map(String.init),
            replyCount: integer(body?["replyCount"] ?? item["replyCount"]).map(String.init),
            remoteID: id, imageURL: image, audioURL: audio
        )
    }

    private static func text(_ value: Any?) -> String? {
        guard let string = JSSourceMarshaller.scalarString(value)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !string.isEmpty else { return nil }
        return string
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let text = text(value), let number = Int32(text) else { return nil }
        return Int(number)
    }
}
