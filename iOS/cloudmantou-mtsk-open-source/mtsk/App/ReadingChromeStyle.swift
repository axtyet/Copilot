//
//  ReadingChromeStyle.swift
//  mtsk
//
//  阅读器 chrome 共享色板（文字 / 漫画共用，禁止各端私有复刻）。
//  动效统一走 AppMotion.panel + AppHaptics，与文字阅读器同语言。
//
//  经典皮肤：深色 chrome，取值与改动前完全相同。
//  新版「纸墨」：chrome 跟随阅读器所在的明暗（阅读器把 colorScheme 设成阅读主题的日夜），
//  浅色主题下是纸色、深色主题下是墨色，所以这里的新版取值都是随明暗变化的动态色。
//

import SwiftUI
import UIKit

/// 阅读器顶栏/底栏/浮层共享色板。
enum ReadingChromeStyle {
    private static var palette: AppSkinPalette { AppSkinPalette.active }

    /// 栏背景（顶栏/底栏/深色浮层）。
    static var background: Color { palette[.chromeBackground] }
    /// 浮层遮住正文，保留导入主题的深浅色，并要求背景不透光。
    static func opaquePanelColor(using palette: AppSkinPalette = .active) -> UIColor {
        let background = palette.ui(.chromeBackground)
        return UIColor { traits in
            background.resolvedColor(with: traits).withAlphaComponent(1)
        }
    }
    /// 栏内控件背景（胶囊/按钮底）。
    static var controlBackground: Color { palette[.chromeControl] }
    /// 非选中态文字/图标。
    static var inactive: Color { palette[.chromeInactive] }
    /// 顶栏/底栏图标与文字的灰（香色 #A0A0A0 一档）。
    static var iconTint: Color { palette[.chromeIcon] }
    /// 面板分组标题等次级文字（比 iconTint 再暗一档）。
    static var secondaryText: Color { palette[.chromeSecondaryText] }
    /// 香色阅读器强调色：进度条、选中项、「更多>」（#C82515）。新版阅读器外围统一用朱砂。
    static var accent: Color { palette[.chromeAccent] }
    /// 深色 chrome 上的分隔线 / 描边。
    static var hairline: Color { palette[.chromeHairline] }
    /// 深色 chrome 上的浅色填充（按下 / 轨道 / 圆钮底）。
    static var subtleFill: Color { palette[.chromeSubtleFill] }
    /// 深色 chrome 里的凹槽底（滑块轨道、内嵌条）。
    static var wellFill: Color { palette[.chromeWell] }

    /// chrome 上的「前景色 × 透明度」。经典恒为白色（与原来的 `.white.opacity(x)` 完全相同）；
    /// 新版浅色主题下是墨色、深色主题下是白色。阅读器面板里原先写死的白色都改走这里。
    static func onChrome(_ opacity: Double) -> Color {
        palette[.chromeForeground].opacity(opacity)
    }

    /// 顶栏内容高（不含状态栏），UIKit 标准 44pt。
    static let topBarHeight: CGFloat = 44
    /// 「上一章 | 进度 | 下一章」行高。
    static let stepperHeight: CGFloat = 44
    /// 底部图标栏高（不含 Home 指示条）。
    static let toolbarHeight: CGFloat = 56

    /// 正文右侧悬浮圆钮（段评/夜间）与左上「?」。
    static let floatingButtonSize: CGFloat = 40
    static var floatingButtonBackground: Color { palette[.chromeFloatingButton] }
}

/// 经典阅读器 chrome 的原始取值（与改动前逐字相同），只用来构造 `AppSkinPalette.classic`。
enum ReadingChromeClassic {
    static let background = Color(red: 0.16, green: 0.16, blue: 0.16)
    static let controlBackground = Color(red: 0.20, green: 0.20, blue: 0.20)
    static let inactive = Color.appContrastAware(
        normal: UIColor.white.withAlphaComponent(0.55), increased: UIColor.white.withAlphaComponent(0.85))
    static let iconTint = Color.appContrastAware(
        normal: UIColor.white.withAlphaComponent(0.62), increased: UIColor.white.withAlphaComponent(0.9))
    static let secondaryText = Color.appContrastAware(
        normal: UIColor.white.withAlphaComponent(0.58), increased: UIColor.white.withAlphaComponent(0.88))
    static let hairline = Color.appContrastAware(
        normal: UIColor.white.withAlphaComponent(0.06), increased: UIColor.white.withAlphaComponent(0.3))
    static let subtleFill = Color.white.opacity(0.08)
    static let wellFill = Color.black.opacity(0.58)
    static let floatingButtonBackground = Color(red: 0.22, green: 0.22, blue: 0.22).opacity(0.94)
}

/// 新版阅读器 chrome 的明暗动态色（读当前皮肤色板；原始值在 `InkChromeRaw`）。
enum InkChrome {
    private static var palette: AppSkinPalette { AppSkinPalette.active }
    /// 前景：浅色主题墨色、深色主题白色。
    static var foreground: Color { palette[.inkChromeForeground] }
    /// 实色栏底（漫画、本地书等仍用实色栏的阅读器）：纸色 / 墨色。
    static var paperBar: Color { palette[.inkChromePaperBar] }
    /// 玻璃上叠的底色：纸色半透明 / 暖墨半透明。
    static var glassTint: Color { palette[.inkChromeGlassTint] }
    /// 凹槽：浅色淡墨 / 深色压暗。
    static var well: Color { palette[.inkChromeWell] }
}

/// 纸墨阅读器 chrome 的原始取值，只用来构造 `AppSkinPalette` 的基础表。
enum InkChromeRaw {
    static let foreground = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? .white
            : UIColor(red: 0.114, green: 0.106, blue: 0.094, alpha: 1)
    }
    static let paperBar = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.118, green: 0.110, blue: 0.102, alpha: 1)
            : UIColor(red: 0.965, green: 0.953, blue: 0.929, alpha: 1)
    }
    static let glassTint = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.11, green: 0.10, blue: 0.09, alpha: 0.74)
            : UIColor(red: 0.985, green: 0.975, blue: 0.955, alpha: 0.66)
    }
    static let well = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.black.withAlphaComponent(0.4)
            : UIColor(red: 0.114, green: 0.106, blue: 0.094, alpha: 0.08)
    }
    static let rim = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.09)
            : UIColor.white.withAlphaComponent(0.7)
    }
}
