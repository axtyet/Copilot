import Foundation
import SwiftUI
import UIKit

/// 书架自定义页面与字段渲染共用的主题适配入口。
/// 经典主题的 `appTint` 为 `.none`，跟随系统蓝色强调色；其余主题取当前色板的 `appTint`。
@MainActor
enum ShelfCustomizationTheme {
    static func accentUIColor(for palette: AppSkinPalette) -> UIColor {
        guard let tint = palette.optional(.appTint) else { return .systemBlue }
        return UIColor(tint)
    }

    static var accentUIColor: UIColor { accentUIColor(for: AppSkinPalette.active) }
    static var accent: Color { Color(uiColor: accentUIColor) }

    static var canvas: Color { Color.skin(.groupedCanvas) }
    static var page: Color { Color.skin(.pageCanvas) }
    static var card: Color { Color.skin(.cardSurface) }
    static var controlFill: Color { Color.skin(.tertiaryFill) }
    static var text: Color { Color.skin(.primaryText) }
    static var secondaryText: Color { Color.skin(.secondaryText) }
    static var tertiaryText: Color { Color.skin(.tertiaryText) }
    static var separator: Color { Color.skin(.separator) }

    static func customUIColor(hex: String) -> UIColor? {
        guard let rgb = ShelfHexColor.rgb(hex) else { return nil }
        return UIColor(red: CGFloat(rgb.red), green: CGFloat(rgb.green), blue: CGFloat(rgb.blue), alpha: 1)
    }

    static func color(fromHex hex: String) -> Color? {
        guard let rgb = ShelfHexColor.rgb(hex) else { return nil }
        return Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: 1)
    }

    static func hex(from color: Color) -> String? {
        let uiColor = UIColor(color)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        if uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            return format(red: red, green: green, blue: blue)
        }
        var white: CGFloat = 0
        if uiColor.getWhite(&white, alpha: &alpha) {
            return format(red: white, green: white, blue: white)
        }
        return nil
    }

    private static func format(red: CGFloat, green: CGFloat, blue: CGFloat) -> String {
        func channel(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", channel(red), channel(green), channel(blue))
    }
}

struct ShelfCustomizationHairline: View {
    var body: some View {
        Rectangle()
            .fill(ShelfCustomizationTheme.separator)
            .frame(height: 0.5)
    }
}

/// 让 List 页（字体选择器、我的样式）也跟随当前主题页面底色与卡片色。
struct ShelfThemedListBackground: ViewModifier {
    func body(content: Content) -> some View {
        content.appListCanvasBackgroundCompat(ShelfCustomizationTheme.canvas)
    }
}
