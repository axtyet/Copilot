//
//  SearchResultDeduplicator.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Foundation

enum SearchBookIdentity {
    static func key(name: String, author: String?) -> String {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAuthor = (author ?? "")
            .replacingOccurrences(of: #"^\s*作\s*者\s*[:：]\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleanName + "\u{1F}" + cleanAuthor
    }
}

struct SearchResultDeduplicator {
    /// A continuation publishes partial snapshots before returning its final
    /// response. Merge those raw origins once, without collapsing distinct
    /// books that a source reports under the same detail URL.
    func mergeRawItems(_ existing: [SearchBookItem], _ incoming: [SearchBookItem]) -> [SearchBookItem] {
        var seen = Set<RawSearchIdentity>()
        var merged: [SearchBookItem] = []
        merged.reserveCapacity(existing.count + incoming.count)
        for item in [existing, incoming].joined() {
            let identity = RawSearchIdentity(sourceID: item.sourceID, detailURL: item.detailUrl,
                                             bookIdentity: item.searchResultID)
            if seen.insert(identity).inserted { merged.append(item) }
        }
        return merged
    }

    private struct RawSearchIdentity: Hashable {
        let sourceID: String
        let detailURL: String
        let bookIdentity: String
    }

    /// 搜索结果去重（对标安卓 SearchModel.mergeItems 三梯队排序）
    ///
    /// 安卓逻辑（SearchModel.kt:116-181）：
    /// 1. 将已有结果分为三梯队：exact(书名/作者==关键字) > contains(包含关键字) > other
    /// 2. 新结果按相同规则分梯队，在对应梯队内按 (name, author) 去重、合并 origin
    /// 3. 最终排序：exact 按 origin 数降序 → contains 按 origin 数降序 → other（仅 precision=false 时保留）
    ///
    /// - Parameters:
    ///   - items: 所有书源返回的原始搜索结果（未过滤）
    ///   - keyword: 用户搜索关键字
    ///   - mode: 结果过滤模式
    /// - Returns: 去重并按 relevance 梯队排序后的结果
    func deduplicate(
        _ items: [SearchBookItem],
        keyword: String,
        mode: SearchResultFilterMode
    ) -> [SearchBookItem] {
        // 关键字与书名/作者都先做繁简归一：繁体书名也能进入 exact / contains 梯队，
        // 并与简体源的同名书合并来源数。
        let searchKey = TextMatchNormalizer.canonical(keyword)
        let keepsContains = mode != .exactMatch
        let keepsOther = mode == .noFilter

        // 三梯队：对标安卓 equalData / containsData / otherData
        var exactTier: [MergedBook] = []
        var containsTier: [MergedBook] = []
        var otherTier: [MergedBook] = []
        var exactIndices: [String: Int] = [:]
        var containsIndices: [String: Int] = [:]
        var otherIndices: [String: Int] = [:]

        for (index, item) in items.enumerated() {
            let name = item.bookName.trimmingCharacters(in: .whitespacesAndNewlines)
            let author = (item.author ?? "")
                .replacingOccurrences(of: #"^\s*作\s*者\s*[:：]\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let merged = MergedBook(item: item, firstSeenIndex: index)
            let canonicalName = TextMatchNormalizer.canonical(name)
            let canonicalAuthor = TextMatchNormalizer.canonical(author)
            let key = canonicalName + "\u{1F}" + canonicalAuthor

            if canonicalName == searchKey || canonicalAuthor == searchKey {
                insertOrMerge(merged, key: key, into: &exactTier, indices: &exactIndices)
            } else if keepsContains && (canonicalName.contains(searchKey) || canonicalAuthor.contains(searchKey)) {
                insertOrMerge(merged, key: key, into: &containsTier, indices: &containsIndices)
            } else if keepsOther {
                // 安卓：precision=true 时丢弃 otherData；precision=false 时保留
                insertOrMerge(merged, key: key, into: &otherTier, indices: &otherIndices)
            }
        }

        // 对标安卓：exact / contains 仅按 origins.size 降序；相同来源数保留原始顺序。
        exactTier.sort { tierSortPriority($0, over: $1) }
        containsTier.sort { tierSortPriority($0, over: $1) }

        // 最终组装：exact → contains → other（与安卓 searchBooks = equalData 一致）
        var result: [SearchBookItem] = []
        result.append(contentsOf: exactTier.map(\.item))
        result.append(contentsOf: containsTier.map(\.item))
        result.append(contentsOf: otherTier.map(\.item))
        return result
    }

    // MARK: - Private

    /// 在指定梯队内插入或合并（对标安卓内层 hasSame / addOrigin 逻辑）
    private func insertOrMerge(_ candidate: MergedBook, key: String, into tier: inout [MergedBook],
                               indices: inout [String: Int]) {
        if let index = indices[key] {
            tier[index].addOrigins(from: candidate)
        } else {
            indices[key] = tier.count
            tier.append(candidate)
        }
    }

    /// 梯队内排序优先级：来源数(多→少)，同来源数保持先出现的顺序。
    private func tierSortPriority(_ lhs: MergedBook, over rhs: MergedBook) -> Bool {
        if lhs.originCount != rhs.originCount {
            return lhs.originCount > rhs.originCount
        }
        return lhs.firstSeenIndex < rhs.firstSeenIndex
    }
}

/// 追踪同一本书被多少个书源返回（对标安卓 SearchBook.origins.size）
private struct MergedBook {
    let representative: SearchBookItem
    let firstSeenIndex: Int
    private(set) var origins: [String]
    private var originSet: Set<String>

    var originCount: Int {
        origins.count
    }

    var item: SearchBookItem {
        representative.withOrigins(origins)
    }

    init(item: SearchBookItem, firstSeenIndex: Int) {
        self.representative = item
        self.firstSeenIndex = firstSeenIndex
        self.origins = item.origins
        self.originSet = Set(item.origins)
    }

    mutating func addOrigins(from other: MergedBook) {
        for origin in other.origins where originSet.insert(origin).inserted {
            origins.append(origin)
        }
    }
}
