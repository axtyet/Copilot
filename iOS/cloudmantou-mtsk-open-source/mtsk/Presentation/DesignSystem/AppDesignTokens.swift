import SwiftUI

/// Small semantic tokens for the product surfaces introduced in C.15 M2.
///
/// These values intentionally stay compact. They establish shared vocabulary
/// for new UI without forcing an unrelated rewrite of existing screens.
enum AppSpacing {
    static let xSmall: CGFloat = 4
    static let small: CGFloat = 8
    static let compact: CGFloat = 12
    static let standard: CGFloat = 16
    static let large: CGFloat = 20
    static let extraLarge: CGFloat = 24

    static let topBarActionGap: CGFloat = 12
    static let topBarHorizontal: CGFloat = 14
    static let topBarTitleInset: CGFloat = 96
    static let topBarTop: CGFloat = 6
    static let topBarBottom: CGFloat = 10
}

enum AppRadius {
    /// 香色全局统一按键圆角（反汇编自 ReadErrorView/LCRmdButton sd_roundedCornerImageWithRadius: 5.0）。
    static var button: CGFloat { AppSkinTokens.active.buttonRadius }
    /// 香色 MBProgressHUD 提示浮层圆角。
    static var hud: CGFloat { AppSkinTokens.active.hudRadius }
    static var small: CGFloat { AppSkinTokens.active.smallRadius }
    static var medium: CGFloat { AppSkinTokens.active.mediumRadius }
    static var large: CGFloat { AppSkinTokens.active.largeRadius }
}

enum AppControlMetrics {
    static let minimumTouchTarget: CGFloat = 44
    static let topBarMinimumHeight: CGFloat = 50
    /// 首页/发现页导航栏内容高度（不含状态栏），与香色一致用 UIKit 标准 44pt。
    static let homeBarHeight: CGFloat = 44
}

/// 香色参考色板：取色自参考截图，只放跨页面复用的值。
enum XiangseStyle {
    /// 发现页选中项与频道指示条（#DB593C，反汇编自 BookStoreBaseCon SGPagingView 选中色：r=219, g=89, b=60）。
    static var accent: Color { AppSkinTokens.active.accent.color }
    /// 筛选项未选中文字：浅色 #646464，深色回落到次级标签色。
    static let filterText = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark { return .secondaryLabel }
        return traits.accessibilityContrast == .high
            ? UIColor(red: 0.2, green: 0.2, blue: 0.2, alpha: 1)
            : UIColor(red: 0.39, green: 0.39, blue: 0.39, alpha: 1)
    })
    /// 筛选项之间的「•」（#9B9B9B）。
    static let filterDot = Color(red: 0.61, green: 0.61, blue: 0.61)

    /// 抽屉底色与分组间隔（#1A1C1E）。
    static var drawerBackground: Color { AppSkinTokens.active.drawerBackground.color }
    /// 抽屉菜单行（#28272A）。
    static var drawerRow: Color { AppSkinTokens.active.drawerRow.color }
    static let drawerRowHeight: CGFloat = 64
    static let drawerGroupGap: CGFloat = 36
    /// 抽屉动画时长（0.25s）。
    static let drawerAnimationDuration: Double = 0.25
    /// 香色阅读器经典强调红（#C82515）。
    static var readerAccent: Color { AppSkinTokens.active.readerAccent.color }
    /// 香色全局操作按键与错误页面按键主色（#FC9426，反汇编自 ReadErrorView: r=0.988344, g=0.580456, b=0.149036）。
    static var buttonOrange: Color { AppSkinTokens.active.buttonOrange.color }
}

enum AppTypography {
    static var topBarTitle: Font { AppSkinTokens.active.topBarTitle.font }
    static let notice = Font.footnote
}

enum AppPalette {
    static let success = Color.green
    static let info = Color.accentColor
    static let warning = Color.orange
    static let error = Color.red

    /// 品牌强调色（选中项、选中指示条）。
    static var accent: Color { XiangseStyle.accent }
    /// 系统控件强调色：经典主题为 `nil`（保持 iOS 原生蓝按钮 + 绿开关），纸墨 / 灯下 / 夜阑取各自 `.appTint` 动态色。
    static var controlTint: Color? { AppSkinPalette.active.optional(.appTint) }
    /// 需显式 Color（前景文字、边框、选中胶囊等）时的交互强调色：经典回落系统蓝，其余主题取各自 `.appTint` 动态色。
    static var interactiveAccent: Color { controlTint ?? Color(uiColor: .systemBlue) }
    /// 列表/卡片勾选与当前激活项强调色（全应用统一）。
    static var selectionAccent: Color { XiangseStyle.readerAccent }
    /// 导航栏返回与操作图标主色（简约克制的 iOS 原生主文字色，消除散装亮蓝）。
    static let navigationTint = Color.primary
    /// 搜索框统一填充底色。
    static let searchFieldBackground = Color(uiColor: .secondarySystemBackground)
    /// 轻提示 / HUD 的深色底（Toast、脚本提示）。
    static var hudBackground: Color { AppSkinTokens.active.hudBackground.color }
    /// 弹层背后的遮罩。
    static var scrim: Color { AppSkinTokens.active.scrim.color }
    /// 卡片 / 气泡的 0.5pt 描边。浅色下等同黑色 6%，深色下自动变成白色 6%，仍然可见。
    static let hairline = Color.appContrastAware(
        normal: UIColor.label.withAlphaComponent(0.06), increased: UIColor.label.withAlphaComponent(0.3))
}

/// 列表行滑动操作的颜色：用系统语义色，深色模式自动适配（原来是两处各写一份固定色值）。
enum AppRowActionColor {
    static let delete = UIColor.systemRed
    static let share = UIColor.systemBlue
    static let pin = UIColor.systemGray
}

extension View {
    /// 悬浮卡片 / 气泡的统一投影（原来各页面各写一套半径与透明度）。
    func appFloatingShadow() -> some View {
        let tokens = AppSkinTokens.active
        return shadow(color: .black.opacity(tokens.floatingShadowOpacity),
                      radius: tokens.floatingShadowRadius, x: tokens.floatingShadowX, y: tokens.floatingShadowY)
    }
}
