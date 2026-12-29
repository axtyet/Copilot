import Foundation

/// 用目录项原始信息构造请求，章 ID 全程保留字符串（可能超过 JS 的安全整数范围）。
struct XBSParagraphChapter: Sendable {
    let url: String
    let title: String
    let index: Int
    let book: [String: String]
    let variables: [String: String]

    private static func identifierField(_ value: Any?) -> String? {
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return number.stringValue
        }
        return nil
    }

    static func identifier(_ url: String, queryInfo: [String: Any] = [:]) -> String {
        let value = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }) { return value }
        if value.hasPrefix("{"),
           let object = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any],
           let explicit = identifierField(object["chapterId"]) ?? identifierField(object["id"]) {
            return explicit
        }
        // 无网址的旧式书源使用内核生成的目录定位符，哈希和内嵌页面中的数字不是章节号。
        if let explicit = identifierField(queryInfo["chapterId"]) ?? identifierField(queryInfo["cid"]) {
            return explicit
        }
        if !value.hasPrefix("xbs-chapter://"), !value.hasPrefix("data:"), !value.hasPrefix("{") {
            let digits = value.utf8.split { !(48...57).contains($0) }
            if let last = digits.last(where: { $0.count >= 6 }) { return String(decoding: last, as: UTF8.self) }
        }
        return identifierField(queryInfo["id"]) ?? ""
    }

    /// 段号及其可选评论数。计数解析仍可只输出逗号段号串，也可以输出数量（见 `entries`）。
    struct Count: Equatable, Sendable {
        let index: Int
        let count: Int?
    }

    /// 兼容三种计数解析输出：`0,2`、`0:8,2:4` / `0=8,2=4`，以及 JSON 对象/数组。
    static func entries(_ string: String) -> [Count] {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("["),
           let data = trimmed.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) {
            var result: [Count] = []
            if let dict = object as? [String: Any] {
                for (key, value) in dict {
                    guard let index = Int(key), index >= 0 else { continue }
                    result.append(Count(index: index, count: countValue(value)))
                }
            } else if let array = object as? [Any] {
                for item in array {
                    if let row = item as? [String: Any],
                       let index = countValue(row["index"] ?? row["para"] ?? row["paragraph"]), index >= 0 {
                        let count = countValue(row["count"] ?? row["total"] ?? row["num"])
                        result.append(Count(index: index, count: count))
                    } else if let index = countValue(item), index >= 0 {
                        result.append(Count(index: index, count: nil))
                    }
                }
            }
            return uniqueEntries(result).sorted { $0.index < $1.index }
        }
        var result: [Count] = []
        for token in trimmed.split(separator: ",") {
            let raw = token.trimmingCharacters(in: .whitespacesAndNewlines)
            let pair = raw.split(maxSplits: 1, omittingEmptySubsequences: false) { $0 == ":" || $0 == "=" }
            guard let first = pair.first, let index = Int(first.trimmingCharacters(in: .whitespacesAndNewlines)),
                  index >= 0 else { continue }
            let count = pair.count == 2 ? countValue(String(pair[1])) : nil
            result.append(Count(index: index, count: count))
        }
        return uniqueEntries(result)
    }

    /// 同一段只生成一个气泡。保留首次出现的顺序和最大的有效计数，避免重复累加。
    private static func uniqueEntries(_ entries: [Count]) -> [Count] {
        var positions: [Int: Int] = [:]
        var result: [Count] = []
        for entry in entries {
            if let count = entry.count, count <= 0 { continue }
            if let position = positions[entry.index] {
                if let count = entry.count, count > (result[position].count ?? 0) {
                    result[position] = entry
                }
            } else {
                positions[entry.index] = result.count
                result.append(entry)
            }
        }
        return result
    }

    static func indexes(_ string: String) -> Set<Int> {
        Set(entries(string).map(\.index))
    }

    private static func countValue(_ value: Any?) -> Int? {
        guard let value else { return nil }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return number.intValue
        }
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.range(of: #"^[0-9]+$"#, options: .regularExpression) != nil else { return nil }
            return Int(trimmed)
        }
        if let dict = value as? [String: Any] {
            for key in ["count", "total", "num", "commentsCount", "commentCount"] {
                if let count = countValue(dict[key]) { return count }
            }
        }
        return nil
    }

    /// 计数解析只给段号串时，从原始计数响应里按「段号 → 数量」字典尽力补全评论数。
    static func recoverCounts(from raw: String, indexes: Set<Int>) -> [Int: Int] {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return [:] }
        var best: [Int: Int] = [:]
        func walk(_ node: Any, depth: Int) {
            guard depth < 6, let dict = node as? [String: Any] else { return }
            var current: [Int: Int] = [:]
            for (key, value) in dict {
                guard let index = Int(key), indexes.contains(index), let count = countValue(value), count > 0 else { continue }
                current[index] = count
            }
            if current.count > best.count { best = current }
            for value in dict.values { walk(value, depth: depth + 1) }
        }
        walk(object, depth: 0)
        return best
    }
}

extension XBSSource {
    var paragraphRules: XBSParagraphRules? {
        guard sourceType == "text", let chapter = action(.chapterContent), chapter.raw["validConfig"] != nil else { return nil }
        return XBSParagraphRules(chapter)
    }
}

/// 文档提供的是表单名。把导入键名的兼容集中在这里，不改变原始字典、正文或书评配置。
struct XBSParagraphRules: Sendable {
    private let count: [String: SourceScalar]
    private let reviews: [String: SourceScalar]
    private let replies: [String: SourceScalar]?

    /// 书源是否配置了「段评·回复请求 + 段评·回复列表」，决定段评条目能否点开加载子回复。
    var hasReplyRules: Bool { replies != nil }

    init?(_ chapter: XBSActionConfig) {
        let settings = chapter.raw.merging(chapter.moreKeys) { current, _ in current }
        func field(_ label: String, _ names: String...) -> String? {
            var keys = ["段评·" + label, "段评" + label]
            for prefix in ["para", "paraComment", "paragraph", "paragraphComment"] {
                keys += names.map { prefix + $0 }
            }
            for key in keys {
                if case .string(let value) = settings[key], !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return value
                }
            }
            return nil
        }
        guard let countRequest = field("计数请求", "CountRequestInfo", "CountRequest"),
              let parser = field("计数解析", "CountParser", "CountContent", "CountParse", "CountRule"),
              let request = field("请求信息", "RequestInfo") else { return nil }
        let list = field("列表", "List")
        let body = field("正文", "Content")
        guard (list != nil && body != nil) || chapter.jsParser != nil else { return nil }

        var base = chapter.raw
        // 保留传输参数与 JSParser。章节标题、正文提取及下一章链接不能参与评论字段求值。
        for key in XBSRuleKeys.normal + ["list", "content", "nextPageUrl"] { base[key] = nil }
        base["parserID"] = .string("DOM")
        base["cacheTime"] = .int(0)
        var count = base
        count["requestInfo"] = .string(countRequest)
        count["content"] = .string(parser)
        self.count = count
        base["requestInfo"] = .string(request)
        base["list"] = list.map(SourceScalar.string)
        base["content"] = body.map(SourceScalar.string)
        base["fromUserName"] = field("昵称", "FromUserName", "UserName", "Nickname").map(SourceScalar.string)
        base["fromUserCover"] = field("头像", "FromUserCover", "UserCover", "Avatar").map(SourceScalar.string)
        base["createdTime"] = field("时间", "CreatedTime", "Time").map(SourceScalar.string)
        base["score"] = field("点赞数", "Score", "LikeCount").map(SourceScalar.string)
        base["replyCount"] = field("回复数", "ReplyCount").map(SourceScalar.string)
        base["id"] = field("编号", "ReviewId", "ReviewID", "Id", "ID").map(SourceScalar.string)
        reviews = base
        // 子回复是可选能力：配了「段评·回复请求」与「段评·回复列表」后，
        // 点开段评条目才能按需加载该条下的回复。未配置时行为与之前完全一致。
        if let replyRequest = field("回复请求", "ReplyRequestInfo", "ReplyRequest", "RepliesRequestInfo"),
           let replyList = field("回复列表", "ReplyList", "RepliesList") {
            var replyBase = base
            replyBase["requestInfo"] = .string(replyRequest)
            replyBase["list"] = .string(replyList)
            replyBase["content"] = field("回复正文", "ReplyContent", "ReplyBody").map(SourceScalar.string) ?? body.map(SourceScalar.string)
            replyBase["fromUserName"] = field("回复昵称", "ReplyFromUserName", "ReplyUserName", "ReplyNickname").map(SourceScalar.string) ?? base["fromUserName"]
            replyBase["fromUserCover"] = field("回复头像", "ReplyFromUserCover", "ReplyAvatar").map(SourceScalar.string) ?? base["fromUserCover"]
            replyBase["createdTime"] = field("回复时间", "ReplyCreatedTime", "ReplyTime").map(SourceScalar.string) ?? base["createdTime"]
            replyBase["score"] = field("回复点赞数", "ReplyScore", "ReplyLikeCount").map(SourceScalar.string) ?? base["score"]
            replyBase["replyCount"] = field("回复条数", "ReplyReplyCount").map(SourceScalar.string)
            replies = replyBase
        } else {
            replies = nil
        }
    }

    private func fields(source: XBSSource, chapter: XBSParagraphChapter, bookKey: String,
                        index: Int?, text: String, extra: [String: String]) -> [String: String] {
        var query = chapter.variables[XBSKernelService.chapterInfoKey]
            .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
        let chapterID = XBSParagraphChapter.identifier(chapter.url, queryInfo: query)
        var result = [
            "bookName": chapter.book["bookName"] ?? chapter.book["name"] ?? "",
            "bookAuthor": chapter.book["bookAuthor"] ?? chapter.book["author"] ?? "",
            "bookKey": bookKey,
            "chapterName": chapter.title, "chapterIndex": String(chapter.index), "chapterId": chapterID,
            "paragraph": index.map(String.init) ?? "", "paraText": text, "sourceUrl": source.sourceUrl,
            "reviewId": "", "replyId": "", "replyCount": ""
        ]
        for (key, value) in extra { result[key] = value }
        return result
    }

    func action(source: XBSSource, chapter: XBSParagraphChapter, bookKey: String,
                index: Int?, text: String) -> (XBSActionConfig, XBSParserParams) {
        makeAction(source: source, chapter: chapter, bookKey: bookKey, index: index, text: text,
                   raw: index == nil ? count : reviews, extras: [:])
    }

    func replyAction(source: XBSSource, chapter: XBSParagraphChapter, bookKey: String,
                     index: Int, text: String, review: XBSReview) -> (XBSActionConfig, XBSParserParams)? {
        guard let replies else { return nil }
        return makeAction(source: source, chapter: chapter, bookKey: bookKey, index: index, text: text,
                          raw: replies,
                          extras: ["reviewId": review.id, "replyId": review.id, "replyCount": review.replyCount ?? ""])
    }

    private func makeAction(source: XBSSource, chapter: XBSParagraphChapter, bookKey: String,
                            index: Int?, text: String, raw template: [String: SourceScalar],
                            extras: [String: String]) -> (XBSActionConfig, XBSParserParams) {
        var query = chapter.variables[XBSKernelService.chapterInfoKey]
            .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
        let actionID: XBSActionID = index == nil ? .paraCount : .shupingList
        let fields = self.fields(source: source, chapter: chapter, bookKey: bookKey,
                                 index: index, text: text, extra: extras)
        var raw = template
        raw["actionID"] = .string(actionID.rawValue)
        for key in ["requestInfo", "JSParser", "list", "content", "fromUserName", "fromUserCover",
                    "createdTime", "score", "replyCount", "id"] {
            guard case .string(let rule) = raw[key], rule.contains("%@") else { continue }
            raw[key] = .string(Self.expand(rule, fields: fields, script: key == "JSParser"))
        }
        for (key, value) in fields { query[key] = value }
        query["url"] = chapter.url
        query["title"] = chapter.title
        let chapterID = XBSParagraphChapter.identifier(chapter.url, queryInfo: query)
        let result = chapterID.isEmpty ? chapter.url : chapterID
        if query["id"] == nil || query["id"] is NSNull { query["id"] = result }
        let params = XBSParserParams(actionID: actionID, pageIndex: 1, queryInfo: query,
                                     extra: ["result": result])
        return (XBSActionConfig(actionID: actionID, raw: raw, isParagraphList: index != nil), params)
    }

    /// 单次展开，URL 参数逐字节编码，脚本中的数据转义为 JS 字符串内容，避免引号、分隔符或嵌套占位符被求值。
    private static func expand(_ template: String, fields: [String: String], script: Bool) -> String {
        let jsStart = script ? template.startIndex : template.range(of: "@js:")?.upperBound ?? template.endIndex
        var output = ""
        var start = template.startIndex
        while let token = template.range(of: "%@", range: start..<template.endIndex) {
            output += template[start..<token.lowerBound]
            start = token.upperBound
            guard let key = fields.keys.first(where: { template[start...].hasPrefix($0) }), let value = fields[key] else {
                output += "%@"
                continue
            }
            start = template.index(start, offsetBy: key.count)
            if token.lowerBound >= jsStart {
                for u in value.utf16 {
                    switch u {
                    case 48...57, 65...90, 97...122, 95:
                        if let scalar = UnicodeScalar(u) { output.unicodeScalars.append(scalar) }
                    default:
                        output += String(format: "\\u%04x", u)
                    }
                }
            } else if key == "sourceUrl" {
                output += value
            } else {
                let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
                output += value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
            }
        }
        return output + template[start...]
    }
}

extension XBSKernelService {
    private func paragraphBookKey(_ chapter: XBSParagraphChapter, alias: String) -> String {
        if let explicit = Self.text(chapter.book["bookKey"]) { return explicit }
        guard let url = Self.text(chapter.book["bookUrl"]) else { return "" }
        let info = queryInfo(alias: alias, detailURL: url, book: chapter.book)
        return Self.text(info["bookKey"]) ?? url
    }

    func paragraphIndexes(source: XBSSource, normalized: NormalizedBookSource,
                          chapter: XBSParagraphChapter) async throws -> Set<Int> {
        Set(try await paragraphCounts(source: source, normalized: normalized, chapter: chapter).map(\.index))
    }

    func paragraphCounts(source: XBSSource, normalized: NormalizedBookSource,
                         chapter: XBSParagraphChapter) async throws -> [XBSParagraphChapter.Count] {
        guard let rules = source.paragraphRules else { return [] }
        let (config, params) = rules.action(
            source: source, chapter: chapter, bookKey: paragraphBookKey(chapter, alias: normalized.alias),
            index: nil, text: ""
        )
        let output = try await perform(config, source: source, normalized: normalized, params: params,
                                       requestURL: nil, pageLimit: 1).0
        let content = (output.value as? [String: Any])?["content"] ?? output.value
        var items = XBSParagraphChapter.entries(Self.text(content) ?? "")
        guard !items.isEmpty else { return [] }
        if items.contains(where: { $0.count == nil }), let raw = output.lastResponseText {
            let recovered = XBSParagraphChapter.recoverCounts(from: raw, indexes: Set(items.map(\.index)))
            if !recovered.isEmpty {
                items = items.map { item in
                    item.count == nil ? XBSParagraphChapter.Count(index: item.index, count: recovered[item.index]) : item
                }
            }
        }
        return items
    }

    func paragraphReviews(source: XBSSource, normalized: NormalizedBookSource,
                          chapter: XBSParagraphChapter, index: Int, text: String) async throws -> [XBSReview] {
        guard index >= 0, let rules = source.paragraphRules else { return [] }
        let (config, params) = rules.action(
            source: source, chapter: chapter, bookKey: paragraphBookKey(chapter, alias: normalized.alias),
            index: index, text: text
        )
        let output = try await perform(config, source: source, normalized: normalized, params: params,
                                       requestURL: nil, pageLimit: 1).0
        let reviews = Self.reviews(from: output.value)
        if reviews.isEmpty {
            let parsedRows = (output.value as? [String: Any])?["list"] as? [Any]
            // JSParser 可以主动过滤列表。普通规则取到了行却没有可显示字段时应允许重试。
            if parsedRows?.isEmpty == false || (config.jsParser == nil && output.rawListNodes > 0) {
                throw XBSActionError.invalidResponse("段评列表没有可显示的内容")
            }
        }
        return reviews
    }

    func paragraphReplies(source: XBSSource, normalized: NormalizedBookSource,
                          chapter: XBSParagraphChapter, index: Int, text: String,
                          review: XBSReview) async throws -> [XBSReview] {
        guard index >= 0, let rules = source.paragraphRules,
              let (config, params) = rules.replyAction(
                  source: source, chapter: chapter,
                  bookKey: paragraphBookKey(chapter, alias: normalized.alias),
                  index: index, text: text, review: review
              ) else { return [] }
        let output = try await perform(config, source: source, normalized: normalized, params: params,
                                       requestURL: nil, pageLimit: 1).0
        let replies = Self.reviews(from: output.value)
        if replies.isEmpty {
            let parsedRows = (output.value as? [String: Any])?["list"] as? [Any]
            if parsedRows?.isEmpty == false || (config.jsParser == nil && output.rawListNodes > 0) {
                throw XBSActionError.invalidResponse("回复列表没有可显示的内容")
            }
        }
        return replies
    }
}
