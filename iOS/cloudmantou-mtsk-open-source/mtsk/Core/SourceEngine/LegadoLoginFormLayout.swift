//
//  LegadoLoginFormLayout.swift
//  mtsk
//
//  把 loginUi 行按 Android FlexboxLayout（flex-wrap）的规则排成若干行：
//  layout_flexBasisPercent 决定占宽、layout_wrapBefore 强制换行、layout_flexGrow 瓜分行尾剩余宽度。
//  只做布局计算，不依赖 SwiftUI，便于测试。
//

import Foundation

struct LegadoLoginFormItem: Equatable {
    let row: LegadoLoginUIRow
    /// 占整行宽度的比例（0...1）。
    let fraction: Double
}

enum LegadoLoginFormLayout {
    /// 没写 basis 时的默认占宽：输入框与按钮都独占一行，保持无样式书源原来的表现。
    static let defaultFraction = 1.0
    private static let minimumFraction = 0.12

    static func layout(_ rows: [LegadoLoginUIRow]) -> [[LegadoLoginFormItem]] {
        var lines: [[(row: LegadoLoginUIRow, base: Double, grow: Double)]] = []
        var current: [(row: LegadoLoginUIRow, base: Double, grow: Double)] = []
        var used = 0.0

        for row in rows {
            let style = row.style
            let basis = Double(style?.layout_flexBasisPercent ?? -1)
            let base = basis >= 0 ? min(max(basis, minimumFraction), 1) : defaultFraction
            let grow = max(Double(style?.layout_flexGrow ?? 0), 0)
            let wrapsBefore = style?.layout_wrapBefore ?? false

            if !current.isEmpty, wrapsBefore || used + base > 1.0001 {
                lines.append(current)
                current = []
                used = 0
            }
            current.append((row, base, grow))
            used += base
        }
        if !current.isEmpty { lines.append(current) }

        return lines.map { line in
            let total = line.reduce(0) { $0 + $1.base }
            let growSum = line.reduce(0) { $0 + $1.grow }
            let remaining = max(1 - total, 0)
            return line.map { item in
                let extra = growSum > 0 ? remaining * item.grow / growSum : 0
                return LegadoLoginFormItem(row: item.row, fraction: min(item.base + extra, 1))
            }
        }
    }

    /// 按钮没有动作（空、`void 0` 一类占位）时，书源把它当分组标题用，不应画成可点按钮。
    static func isPlaceholderButton(_ row: LegadoLoginUIRow) -> Bool {
        guard row.type.lowercased() == "button" else { return false }
        let action = (row.action ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = action.replacingOccurrences(of: " ", with: "").lowercased()
        return normalized.isEmpty || normalized == "void0;" || normalized == "void0"
    }
}
