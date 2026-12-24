//
//  XBSBookWorldOrder.swift
//  mtsk
//
//  香色书源在书城里的分类顺序。规范化后的 `bookWorld` 是字典，`DiscoverFilterParser` 按名字排；
//  原版按分类里的 `_sIndex` 排（见 `XBSSource.categoryOrder(of:)`）。解析入口在冻结文件里，
//  所以在视图模型拿到结果之后重排。
//

import Foundation

extension Array where Element == ResolvedDiscoverEntry {
    /// 香色书源按原版顺序稳定重排（同一分类下的筛选项保持原来的相对顺序）；其余书源原样返回。
    func orderedLikeXiangse(_ source: StoredSource) -> [ResolvedDiscoverEntry] {
        guard SourceRuntimeEngine.isNativeXiangse(source.normalized.ruleEngine),
              let parsed = XBSSource(rawJSON: source.rawJSON) else { return self }
        let xbs = XBSSource(raw: XBSSourceMigrator.customSourceModelInfo(parsed.raw)) ?? parsed
        let order = xbs.categoryOrder(of: .bookWorld)
        guard !order.isEmpty else { return self }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return enumerated().sorted { lhs, rhs in
            let l = rank[lhs.element.entry.actionKey] ?? Int.max
            let r = rank[rhs.element.entry.actionKey] ?? Int.max
            return l != r ? l < r : lhs.offset < rhs.offset
        }.map(\.element)
    }
}
