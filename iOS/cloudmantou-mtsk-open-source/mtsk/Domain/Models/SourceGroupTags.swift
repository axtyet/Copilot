//
//  SourceGroupTags.swift
//  mtsk
//
//  书源分组标签的统一解析、序列化与校验。
//  分组是书源自带的多值字段（legado `bookSourceGroup` / sources 表 `source_group`），
//  以半角/全角逗号、分号与竖线分隔多个标签。解析入口只此一处，避免分隔符集合在各处漂移。
//

import Foundation

enum SourceGroupTags {
    static let separators = CharacterSet(charactersIn: ",，;；|")

    /// 原始分组字符串 → 去首尾空白、去掉空段的标签列表（保持书写顺序）。
    static func parse(_ raw: String?) -> [String] {
        (raw ?? "")
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// 标签列表 → 原始分组字符串。半角逗号连接，与 legado 导出格式一致。
    static func serialize(_ tags: [String]) -> String {
        tags.joined(separator: ",")
    }

    /// 多个书源共有的标签（批量编辑时的预选集），顺序跟随首个书源的书写顺序。
    static func commonTags(among rawGroups: [String?]) -> [String] {
        let parsed = rawGroups.map(parse)
        guard let first = parsed.first, !first.isEmpty else { return [] }
        return first.filter { tag in parsed.dropFirst().allSatisfy { $0.contains(tag) } }
    }

    /// 筛选菜单与设置分组弹层里标签的展示顺序：小说 → 漫画 → 音频 → 视频 → 其他，
    /// 与列表分节顺序一致（标签可能带前缀 emoji 或空格，按关键字包含判断）；同一档内按本地化名称排序。
    static func sortedForDisplay(_ tags: [String]) -> [String] {
        tags.sorted { lhs, rhs in
            let left = displayKeywords.firstIndex { lhs.contains($0) } ?? displayKeywords.count
            let right = displayKeywords.firstIndex { rhs.contains($0) } ?? displayKeywords.count
            return left != right ? left < right : lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
    }

    private static let displayKeywords = ["小说", "漫画", "音频", "视频"]

    /// 新建标签校验：1 至 40 字、不含分隔符。返回 nil 表示合法。
    /// 长度上限与书架自定义分组一致；分隔符一旦混入，解析就会把一个分组拆成多个。
    static func validationError(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 40 else {
            return "请输入 1 至 40 个字的分组名称。"
        }
        if trimmed.unicodeScalars.contains(where: { separators.contains($0) }) {
            return "分组名称不能包含逗号、分号或竖线。"
        }
        return nil
    }
}
