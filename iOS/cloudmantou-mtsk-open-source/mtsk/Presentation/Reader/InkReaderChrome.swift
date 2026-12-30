import SwiftUI
import UIKit

/// 新版「纸墨」阅读器外围：随阅读主题明暗变化的玻璃（浅色主题纸色、夜间主题墨色），
/// 悬浮圆角卡片，朱砂强调。
///
/// 只在纸墨阅读器外框（`AppSkinLayout.readerChrome == .ink`）里使用；经典阅读器外围走原有组件与色板，不读这里。
/// 阅读器已把整棵视图的 colorScheme 设成阅读主题的日夜，这里的颜色都是动态色。
enum InkReader {
    // MARK: - 色彩（动态）

    /// 玻璃上叠的底色。
    static var glassTint: Color { InkChrome.glassTint }
    static var text: Color { ReadingChromeStyle.onChrome(0.92) }
    static var secondary: Color { ReadingChromeStyle.onChrome(0.56) }
    static var tertiary: Color { ReadingChromeStyle.onChrome(0.32) }
    /// 卡片内的控件底。
    static var fill: Color { ReadingChromeStyle.onChrome(0.06) }
    static var fillStrong: Color { ReadingChromeStyle.onChrome(0.11) }
    static var hairline: Color { ReadingChromeStyle.onChrome(0.08) }
    static var accent: Color { ReaderChromeAppearanceKind.active.usesInkLayout ? InkPaper.accent : ReadingChromeStyle.accent }
    static var accentSoft: Color { ReaderChromeAppearanceKind.active.usesInkLayout ? InkPaper.accentSoft : accent.opacity(0.16) }

    // MARK: - 尺寸

    /// 悬浮卡片离屏幕边缘的距离。
    static let cardInset: CGFloat = 10
    static let cardRadius: CGFloat = 26
    /// 面板卡片与底部工具卡片之间的间隙。
    static let stackGap: CGFloat = 8

    // MARK: - 动效

    static let pressSpring = Animation.spring(response: 0.28, dampingFraction: 0.72)
    static let selectSpring = Animation.spring(response: 0.36, dampingFraction: 0.78)

    /// 底栏旧图片图标 → 新版 SF Symbols（底栏图标解析的唯一入口：`ReaderBottomBar.Item.inkSymbol` 读取，文字、本地、漫画底栏共用）。没有映射的回落到原图片。
    static func symbol(forAsset asset: String) -> String? {
        switch asset {
        case "target_mulu", "target_mulu_hl": return "list.bullet"
        case "target_yudu", "target_yudu_hl": return "arrow.down.circle"
        case "target_zihao", "target_zihao_hl": return "textformat.size"
        case "target_shuaxin", "target_shuaxin_hl": return "arrow.triangle.2.circlepath"
        case "target_fanye", "target_fanye_hl": return "book.pages"
        case "target_back", "target_back_hl": return "chevron.left"
        case "target_more", "target_more_hl": return "ellipsis"
        case "target_shoucang", "target_shoucang_hl": return "bookmark"
        default: return nil
        }
    }
}

extension View {
    /// 玻璃底：统一走全 App 的 `appGlass`（iOS 26 原生玻璃 / iOS 18–25 超薄材质 / 更低纯色）。
    /// 灯下保留纸面：固定用不透明纸色底，不铺玻璃。
    func inkGlass<S: InsettableShape>(_ shape: S) -> some View {
        let appearance = ReaderChromeAppearanceKind.active
        return appGlass(
            in: shape,
            fallback: InkReader.glassTint,
            opaqueFallback: InkReader.glassTint,
            forceOpaque: appearance.usesOpaquePaperGlass
        )
    }
}

/// 新版阅读器里所有可点控件的按压：轻微缩小 + 变暗，松手弹回。
struct InkReaderPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        // 灯下按下只变淡，不缩放。
        let appearance = ReaderChromeAppearanceKind.active
        return configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion && appearance.scalesWhenPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? appearance.pressedOpacity : 1)
            .animation(reduceMotion ? nil : (configuration.isPressed ? .easeOut(duration: 0.08) : InkReader.pressSpring),
                       value: configuration.isPressed)
    }
}

/// 阅读器二级面板外壳：经典铺实色底；新版贴边零缝大圆角抽屉，
/// 顶部 0.5pt 暖墨发丝描边，向上投柔影。
struct InkPanelCardShell: ViewModifier {
    func body(content: Content) -> some View {
        if ReaderChromeAppearanceKind.active.usesInkLayout {
            let radius = ReaderChromeAppearanceKind.active.panelCornerRadius
            let shape = InkTopRoundedShape(radius: radius)
            content
                .background(InkChrome.paperBar)
                .clipShape(shape)
                .overlay(
                    shape
                        .stroke(InkReader.hairline, lineWidth: 0.5)
                        .allowsHitTesting(false)
                )
                .shadow(color: .black.opacity(ReaderChromeAppearanceKind.active.panelShadowOpacity),
                        radius: 10, x: 0, y: -3)
        } else {
            content
                .background(ReaderSettingsStyle.panelBackground)
                .clipShape(InkTopRoundedShape(radius: ReaderChromeAppearanceKind.active.panelCornerRadius))
        }
    }
}

/// 新版阅读器底栏按钮（图标 + 下方文字标签，向香色闺阁靠齐）；选中时高亮。
struct InkReaderBarIcon: View {
    let systemImage: String?
    var text: String? = nil
    let accessibilityLabel: String
    let isSelected: Bool
    /// 可选的自定义无障碍标识；不传时沿用按钮名（与经典底栏一致，UI 测试按「设置」「目录」查找）。
    var accessibilityID: String? = nil
    let action: () -> Void

    var body: some View {
        Button {
            AppHaptics.light()
            action()
        } label: {
            VStack(spacing: 3) {
                Group {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(.system(size: min(ReaderChromeAppearanceKind.active.barIconSize, 19),
                                          weight: isSelected ? .semibold : ReaderChromeAppearanceKind.active.barIconWeight))
                    } else if let text {
                        Text(text)
                            .appChromeFont(size: 19, weight: isSelected ? .semibold : .medium)
                    }
                }
                .frame(height: 22)

                Text(accessibilityLabel)
                    .appChromeFont(size: 11, weight: isSelected ? .semibold : .regular)
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? InkReader.accent : ReadingChromeStyle.onChrome(0.78))
            .frame(maxWidth: .infinity, minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(InkReaderPressStyle())
        .accessibilityLabel(accessibilityLabel)
        // 与经典底栏一致：默认标识就是按钮名（UI 测试按「设置」「目录」查找）。
        .accessibilityIdentifier(accessibilityID ?? accessibilityLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 只有上面两个角是圆角的矩形（面板与底栏连成一片时用）。
struct InkTopRoundedShape: Shape {
    let radius: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(UIBezierPath(roundedRect: rect, byRoundingCorners: [.topLeft, .topRight],
                          cornerRadii: CGSize(width: radius, height: radius)).cgPath)
    }
}
