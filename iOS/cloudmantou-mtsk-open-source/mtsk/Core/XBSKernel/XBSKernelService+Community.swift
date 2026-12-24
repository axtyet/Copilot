//
//  XBSKernelService+Community.swift
//  mtsk
//
//  书单与书评（白皮书 §4.1）：
//  - `shudanList` 书单广场（二级字典：分类名 → 动作）、`searchShudan` 按关键词搜书单、`shudanDetail` 书单里的书；
//  - `shupingHome` 书评广场（常配 `requestFilters` 分版块）、`shupingList` 某本书的书评（`queryInfo` 是整本书的字典）。
//  `searchShudan` / `shudanDetail` / `shupingList` / `shupingHome` 首次请求的 `result` 是 `queryInfo.id`（`upstreamResult`）。
//  1084 源实测：书单项多用 `title` / `detail` / `cover` / `url`，书评项多用 `title` / `detail` / `createdTime` /
//  `fromUserName` / `fromUserCover` / `url`，所以条目保留整份字典，下一步请求原样作为 `queryInfo` 传回去。
//

import Foundation

/// 一个书单（或作者等书单式条目）。`info` 是解析出的整份字典，打开书单时作为 `queryInfo`。
struct XBSBookList: Identifiable, Hashable, @unchecked Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let detail: String?
    let cover: String?
    let count: String?
    let info: [String: String]
}

/// 一条书评或帖子。
struct XBSReview: Identifiable, Hashable, Sendable {
    let id: String
    let title: String?
    let detail: String?
    let author: String?
    let avatar: String?
    let time: String?
    let score: String?
    let replyCount: String?
}

/// `moreKeys.requestFilters` 的第一组：书评广场的版块。
struct XBSFilterOption: Identifiable, Hashable, Sendable {
    let title: String
    let value: String
    var id: String { value }
}

extension XBSActionConfig {
    /// 1084 源里绝大多数书源只写了 `{actionID, parserID}` 占位。只有真的配了请求或解析规则才算支持。
    var isConfigured: Bool {
        raw.contains { key, value in
            !["actionID", "parserID", "_sIndex", "validConfig", "moreKeys", "responseFormatType", "host", "httpHeaders"].contains(key)
                && value.nonEmptyString != nil
        }
    }
}

extension XBSSource {
    var supportsBookLists: Bool {
        categories(of: .shudanList).values.contains(where: \.isConfigured) || (action(.searchShudan)?.isConfigured ?? false)
    }
    var supportsReviewHome: Bool { action(.shupingHome)?.isConfigured ?? false }
    var supportsBookReviews: Bool { action(.shupingList)?.isConfigured ?? false }

    /// 配置过的书单分类，按书城同样的顺序。
    var bookListCategories: [String] {
        let configured = categories(of: .shudanList).filter { $0.value.isConfigured }
        return categoryOrder(of: .shudanList).filter { configured[$0] != nil }
    }

    func reviewFilters() -> [XBSFilterOption] {
        guard let config = action(.shupingHome) else { return [] }
        return Self.filterOptions(config.moreKeys["requestFilters"]?.foundationValue)
    }

    /// 两种写法：`[{key, items: [{title, value}]}]`，或每行 `名称::值` 的字符串（白皮书 §6）。只取第一组。
    static func filterOptions(_ value: Any?) -> [XBSFilterOption] {
        if let groups = value as? [Any], let group = groups.first as? [String: Any], let items = group["items"] as? [Any] {
            return items.compactMap { item in
                guard let item = item as? [String: Any], let title = XBSKernelService.text(item["title"]) else { return nil }
                return XBSFilterOption(title: title, value: XBSKernelService.text(item["value"]) ?? title)
            }
        }
        guard let text = value as? String else { return [] }
        let firstGroup = text.components(separatedBy: "\n\n").first ?? text
        return firstGroup.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.components(separatedBy: "::")
            let title = parts[0].trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty else { return nil }
            return XBSFilterOption(title: title, value: parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : title)
        }
    }
}

extension XBSKernelService {
    func bookLists(source: XBSSource, normalized: NormalizedBookSource, category: String, page: Int) async throws -> [XBSBookList] {
        guard let config = source.categories(of: .shudanList)[category] else { throw XBSKernelError.actionMissing("书单「\(category)」") }
        let params = XBSParserParams(actionID: .shudanList, pageIndex: page)
        return Self.bookLists(from: try await fetchPage(config, source, normalized, params))
    }

    func searchBookLists(source: XBSSource, normalized: NormalizedBookSource, keyword: String, page: Int) async throws -> [XBSBookList] {
        guard let config = source.action(.searchShudan) else { throw XBSKernelError.actionMissing("搜索书单") }
        let params = XBSParserParams(actionID: .searchShudan, keyWord: keyword, pageIndex: page)
        return Self.bookLists(from: try await fetchPage(config, source, normalized, params))
    }

    /// 书单里的书，和搜索结果一样能直接打开详情。
    func bookListBooks(source: XBSSource, normalized: NormalizedBookSource, list: XBSBookList, page: Int) async throws -> [SearchBookItem] {
        guard let config = source.action(.shudanDetail) else { throw XBSKernelError.actionMissing("书单详情") }
        let params = XBSParserParams(actionID: .shudanDetail, pageIndex: page, queryInfo: list.info)
        return books(from: try await fetchPage(config, source, normalized, params) ?? [:], source: source, normalized: normalized)
    }

    func reviewHome(source: XBSSource, normalized: NormalizedBookSource, filter: String?, page: Int) async throws -> [XBSReview] {
        guard let config = source.action(.shupingHome) else { throw XBSKernelError.actionMissing("书评广场") }
        let params = XBSParserParams(actionID: .shupingHome, filter: filter, pageIndex: page)
        return Self.reviews(from: try await fetchPage(config, source, normalized, params))
    }

    /// 一本书的书评：`queryInfo` 是这本书的整份字典（书源脚本读 `params.queryInfo.detailUrl`）。
    func bookReviews(source: XBSSource, normalized: NormalizedBookSource, detailURL: String, book: [String: String], page: Int) async throws -> [XBSReview] {
        guard let config = source.action(.shupingList) else { throw XBSKernelError.actionMissing("书评") }
        let params = XBSParserParams(actionID: .shupingList, pageIndex: page,
                                     queryInfo: queryInfo(alias: normalized.alias, detailURL: detailURL, book: book))
        return Self.reviews(from: try await fetchPage(config, source, normalized, params))
    }

    /// 只取一页：列表页由界面逐页加载。
    private func fetchPage(_ config: XBSActionConfig, _ source: XBSSource, _ normalized: NormalizedBookSource,
                      _ params: XBSParserParams) async throws -> Any? {
        try await perform(config, source: source, normalized: normalized, params: params, requestURL: nil, pageLimit: 1).0.value
    }

    static func bookLists(from value: Any?) -> [XBSBookList] {
        items(from: value).enumerated().compactMap { index, item in
            let info = item.compactMapValues { text($0) }
            guard let title = info["title"] ?? info["bookName"] else { return nil }
            let key = info["id"] ?? info["url"] ?? "\(index):\(title)"
            return XBSBookList(id: key, title: title, subtitle: info["subTitle"], detail: info["detail"] ?? info["desc"],
                               cover: info["cover"], count: info["commentsCount"], info: info)
        }
    }

    static func reviews(from value: Any?) -> [XBSReview] {
        items(from: value).enumerated().compactMap { index, item in
            let title = text(item["title"])
            let detail = text(item["detail"]) ?? text(item["content"]) ?? text(item["desc"])
            guard title != nil || detail != nil else { return nil }
            return XBSReview(
                id: text(item["url"]) ?? text(item["id"]) ?? "\(index):\(title ?? "")\(detail?.prefix(40) ?? "")",
                title: title, detail: detail,
                author: text(item["fromUserName"]), avatar: text(item["fromUserCover"]),
                time: text(item["createdTime"]) ?? text(item["date"]),
                score: text(item["score"]), replyCount: text(item["replyCount"]) ?? text(item["commentsCount"])
            )
        }
    }

    private static func items(from value: Any?) -> [[String: Any]] {
        let list = (value as? [String: Any])?["list"] as? [Any] ?? (value as? [Any]) ?? []
        return list.compactMap { $0 as? [String: Any] }
    }
}
