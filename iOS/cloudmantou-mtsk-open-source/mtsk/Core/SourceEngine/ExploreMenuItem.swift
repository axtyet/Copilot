//
//  ExploreMenuItem.swift
//  mtsk
//
//  新版 Legado 发现菜单的一项。除了可点的分类，菜单还可以带控件（select / toggle / button / text）
//  和分组标题；控件的当前值存在脚本里的全局 `infoMap[title]`，`action` 是点击后执行的 JS，
//  脚本常用 `java.refreshExplore()` 要求重新生成菜单。
//

import Foundation

struct ExploreMenuItem: Identifiable, Hashable, Sendable {
    enum Kind: String, Hashable, Sendable {
        /// 没有 url 也没有 type：分组标题/说明文字。
        case header
        /// 有 url：可点的分类。
        case category
        case select
        case toggle
        case button
        case text

        var isControl: Bool {
            switch self {
            case .select, .toggle, .button, .text: return true
            case .header, .category: return false
            }
        }
    }

    let id: String
    let kind: Kind
    let title: String
    /// 仅分类使用。
    let url: String?
    /// select 的选项 / toggle 的循环值。
    let chars: [String]
    let defaultValue: String?
    /// 点击/选择后执行的 JS。
    let action: String?
    /// 显示在控件上的文字，是一个 JS 表达式（如 `'请选择类型'`），解析时原样保留。
    let viewName: String?
    /// `style.layout_flexBasisPercent`，负数或缺失表示未指定。
    let widthPercent: Double?
}

// MARK: - Display logic (pure, unit-tested)

extension ExploreMenuItem {
    /// 控件当前显示的值：用户选过的值 → 脚本给的 default → 第一个选项。
    func displayValue(infoMap: [String: String]) -> String? {
        switch kind {
        case .select, .toggle:
            return infoMap[title].flatMap { $0.isEmpty ? nil : $0 } ?? defaultValue ?? chars.first
        case .text:
            return infoMap[title] ?? ""
        case .button, .header, .category:
            return nil
        }
    }

    /// toggle 点一下后的值：在 `chars` 里循环；当前值不在列表里时从头开始。
    func nextToggleValue(current: String?) -> String? {
        guard !chars.isEmpty else { return nil }
        guard let current, let index = chars.firstIndex(of: current) else { return chars[0] }
        return chars[(index + 1) % chars.count]
    }

    /// `viewName` 是 JS 表达式；这里只认最常见的写法——一个带引号的字面量（如 `'请选择类型'`），
    /// 其余表达式不在客户端求值，返回 nil 让界面回退到标题。
    var viewNameLiteral: String? {
        guard let raw = viewName?.trimmingCharacters(in: .whitespacesAndNewlines), raw.count >= 2,
              let first = raw.first, let last = raw.last, first == last, first == "'" || first == "\"" else {
            return nil
        }
        let inner = String(raw.dropFirst().dropLast())
        return inner.isEmpty ? nil : inner
    }

    /// 在一行里占宽的比例（`layout_flexBasisPercent`）。标题独占一行；缺省的控件按半行排。
    var rowFraction: Double {
        switch kind {
        case .header: return 1
        case .category: return widthPercent ?? 0.25
        case .select, .toggle, .text: return min(max(widthPercent ?? 0.5, 0.2), 1)
        case .button: return min(max(widthPercent ?? 0.25, 0.2), 1)
        }
    }

    /// 按 `rowFraction` 贪心折行：累计超过一行就换行；标题永远单独成行。
    static func layoutRows(_ items: [ExploreMenuItem]) -> [[ExploreMenuItem]] {
        var rows: [[ExploreMenuItem]] = []
        var current: [ExploreMenuItem] = []
        var used = 0.0
        for item in items {
            if item.kind == .header {
                if !current.isEmpty { rows.append(current); current = []; used = 0 }
                rows.append([item])
                continue
            }
            if used + item.rowFraction > 1.0001, !current.isEmpty {
                rows.append(current)
                current = []
                used = 0
            }
            current.append(item)
            used += item.rowFraction
        }
        if !current.isEmpty { rows.append(current) }
        return rows
    }
}
