import SwiftUI

/// 蓝色主题色（系统蓝）。App 图标保持金色，与界面强调色各自独立。
enum WlocPalette {
    /// 主色填充。
    static let accent = Color.blue
    /// 文字/图标强调用的主色（系统蓝随深浅模式自适应）。
    static let accentDeep = Color.blue
    /// 蓝色按钮/填充上的文字与图标。
    static let onAccent = Color.white
}

extension Color {
    static let wlocAccent = WlocPalette.accent
    static let wlocAccentDeep = WlocPalette.accentDeep
    static let wlocOnAccent = WlocPalette.onAccent
}

/// 让 `.foregroundStyle(.wlocAccentDeep)` / `.tint(.wlocOnAccent)` 等前导点写法可用
/// （前导点在 `ShapeStyle` 上查找，而不是 `Color`）。
extension ShapeStyle where Self == Color {
    static var wlocAccent: Color { WlocPalette.accent }
    static var wlocAccentDeep: Color { WlocPalette.accentDeep }
    static var wlocOnAccent: Color { WlocPalette.onAccent }
}
