import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 卡片/灵动岛主色的取值与解析。
///
/// 主色现在既能从「常用颜色」挑预设语义色（有名字、跟随深浅模式），也能用取色器
/// 自选任意颜色（存成 `#RRGGBB`）。设置页、控制器、扩展三处共用这一份，避免各写
/// 一份 token→Color 映射——扩展读不到主应用设置，只认算好塞进状态里的字符串。
enum TintPalette {
    /// 「常用颜色」里的预设，顺序即色块排列。`label` 是「随系统」（hex 表达不了的深浅自适应）。
    static let presets: [String] = [
        "systemGreen", "systemBlue", "systemIndigo", "systemPurple", "systemPink",
        "systemRed", "systemOrange", "systemYellow", "systemTeal", "label",
    ]

    /// token 或 hex → Color。认不出时退回绿色（与原默认一致）。
    static func color(for token: String) -> Color {
        switch token {
        case "systemGreen": return .green
        case "systemBlue": return .blue
        case "systemIndigo": return .indigo
        case "systemPurple": return .purple
        case "systemPink": return .pink
        case "systemRed": return .red
        case "systemOrange": return .orange
        case "systemYellow": return .yellow
        case "systemTeal": return .teal
        case "label": return .primary
        default: return color(fromHex: token) ?? .green
        }
    }

    /// 取色器选出的 Color → 存储字符串（`#RRGGBB`）。转不出时退回绿色 token。
    static func storageValue(for color: Color) -> String {
        hex(from: color) ?? "systemGreen"
    }

    private static func color(fromHex hex: String) -> Color? {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return Color(
            .sRGB,
            red: Double((v >> 16) & 0xFF) / 255,
            green: Double((v >> 8) & 0xFF) / 255,
            blue: Double(v & 0xFF) / 255
        )
    }

    private static func hex(from color: Color) -> String? {
        #if canImport(UIKit)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return String(
            format: "#%02X%02X%02X",
            Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())
        )
        #else
        return nil
        #endif
    }
}
