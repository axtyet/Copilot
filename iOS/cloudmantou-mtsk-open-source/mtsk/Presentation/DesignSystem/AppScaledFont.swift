//
//  AppScaledFont.swift
//  mtsk
//
//  跟随系统「动态字体」的字号令牌。
//  原来全是 `.appFont(size: 15)`，系统字号调大后界面纹丝不动。
//  `.appFont(size:)` 保留设计稿里的基准字号（标准档 = 原值），随系统字号等比缩放，
//  并设上限：固定高度的工具栏 / 胶囊条在无障碍特大字号下会被撑坏，所以只放大到上限为止。
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum AppScaledFont {
    /// 普通内容页：放大到系统最大的非无障碍档（xxxLarge，约 +35%）。
    static let contentCap: DynamicTypeSize = .xxxLarge
    /// 阅读器 / 听书等固定高度的 chrome：只放大到 xLarge（约 +12%）。
    static let chromeCap: DynamicTypeSize = .xLarge

    /// 把设计稿字号按 `size` 与系统字号档位换算成实际字号。纯函数，可测试。
    static func scaledSize(_ base: CGFloat, dynamicTypeSize: DynamicTypeSize, cap: DynamicTypeSize) -> CGFloat {
        let effective = min(dynamicTypeSize, cap)
        guard effective != .large else { return base }
        #if canImport(UIKit)
        let traits = UITraitCollection(preferredContentSizeCategory: effective.contentSizeCategory)
        return UIFontMetrics(forTextStyle: textStyle(for: base)).scaledValue(for: base, compatibleWith: traits)
        #else
        return base
        #endif
    }

    #if canImport(UIKit)
    /// 按基准字号选最接近的文字样式，使不同字号的缩放曲线与系统一致。
    static func textStyle(for size: CGFloat) -> UIFont.TextStyle {
        switch size {
        case ..<11.5: return .caption2
        case ..<12.5: return .caption1
        case ..<13.5: return .footnote
        case ..<15.5: return .subheadline
        case ..<16.5: return .callout
        case ..<17.5: return .body
        case ..<20.5: return .title3
        case ..<24: return .title2
        case ..<30: return .title1
        default: return .largeTitle
        }
    }
    #endif
}

extension DynamicTypeSize {
    #if canImport(UIKit)
    var contentSizeCategory: UIContentSizeCategory {
        switch self {
        case .xSmall: return .extraSmall
        case .small: return .small
        case .medium: return .medium
        case .large: return .large
        case .xLarge: return .extraLarge
        case .xxLarge: return .extraExtraLarge
        case .xxxLarge: return .extraExtraExtraLarge
        case .accessibility1: return .accessibilityMedium
        case .accessibility2: return .accessibilityLarge
        case .accessibility3: return .accessibilityExtraLarge
        case .accessibility4: return .accessibilityExtraExtraLarge
        case .accessibility5: return .accessibilityExtraExtraExtraLarge
        @unknown default: return .large
        }
    }
    #endif
}

private struct AppScaledFontModifier: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let size: CGFloat
    let weight: Font.Weight
    let design: Font.Design
    let cap: DynamicTypeSize

    func body(content: Content) -> some View {
        content.font(.system(
            size: AppScaledFont.scaledSize(size, dynamicTypeSize: dynamicTypeSize, cap: cap),
            weight: weight,
            design: design
        ))
    }
}

extension View {
    /// 内容页文字：随系统字号放大，上限 xxxLarge。
    func appFont(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(AppScaledFontModifier(size: size, weight: weight, design: design, cap: AppScaledFont.contentCap))
    }

    /// 固定高度的 chrome（阅读器 / 听书 / 工具栏）文字：随系统字号小幅放大，上限 xLarge。
    func appChromeFont(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(AppScaledFontModifier(size: size, weight: weight, design: design, cap: AppScaledFont.chromeCap))
    }
}
