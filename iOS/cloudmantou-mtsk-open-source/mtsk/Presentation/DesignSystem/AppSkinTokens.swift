import SwiftUI

/// Inspectable descriptions let tests lock down the source values, rather
/// than comparing opaque SwiftUI Animation values or rounded hex labels.
enum AppSkinAnimation: Equatable, Sendable {
    case timingCurve(Double, Double, Double, Double, duration: Double)
    case easeInOut(duration: Double)
    case easeOut(duration: Double)
    case spring(response: Double, damping: Double)
    case interactiveSpring(response: Double, damping: Double, blend: Double)

    var animation: Animation {
        switch self {
        case let .timingCurve(x1, y1, x2, y2, duration):
            return .timingCurve(x1, y1, x2, y2, duration: duration)
        case let .easeInOut(duration): return .easeInOut(duration: duration)
        case let .easeOut(duration): return .easeOut(duration: duration)
        case let .spring(response, damping):
            return .spring(response: response, dampingFraction: damping)
        case let .interactiveSpring(response, damping, blend):
            return .interactiveSpring(response: response, dampingFraction: damping, blendDuration: blend)
        }
    }
}

enum AppSkinColor: Equatable, Sendable {
    case rgb(Double, Double, Double)
    case black(opacity: Double)
    /// 导入主题用：带透明度的 sRGB。
    case rgba(Double, Double, Double, Double)

    var color: Color {
        switch self {
        case let .rgb(red, green, blue): return Color(red: red, green: green, blue: blue)
        case let .black(opacity): return Color.black.opacity(opacity)
        case let .rgba(red, green, blue, alpha): return Color(red: red, green: green, blue: blue, opacity: alpha)
        }
    }
}

struct AppSkinFont: Equatable {
    var size: CGFloat
    var weight: Font.Weight
    var design: Font.Design

    var font: Font { .system(size: size, weight: weight, design: design) }
}

enum AppSkinHUDMaterial: Equatable {
    case none, ultraThin
}

struct AppSkinTokens: Equatable {
    var accent: AppSkinColor
    var readerAccent: AppSkinColor
    var buttonOrange: AppSkinColor
    var drawerBackground: AppSkinColor
    var drawerRow: AppSkinColor
    var hudBackground: AppSkinColor
    var hudMaterial: AppSkinHUDMaterial
    var scrim: AppSkinColor

    var buttonRadius: CGFloat
    var hudRadius: CGFloat
    var smallRadius: CGFloat
    var mediumRadius: CGFloat
    var largeRadius: CGFloat
    var floatingShadowOpacity: Double
    var floatingShadowRadius: CGFloat
    var floatingShadowX: CGFloat
    var floatingShadowY: CGFloat
    var topBarTitle: AppSkinFont

    var pressedOpacity: Double
    var pressedScale: CGFloat
    var animatesPress: Bool
    var pressRelease: AppSkinAnimation
    var pressReleaseReduced: AppSkinAnimation
    var rowHighlight: Color
    var rowPressedOpacity: Double
    var rowRelease: AppSkinAnimation
    var rowReleaseReduced: AppSkinAnimation

    var fast: AppSkinAnimation
    var standard: AppSkinAnimation
    var content: AppSkinAnimation
    var hero: AppSkinAnimation
    var spring: AppSkinAnimation
    var navigation: AppSkinAnimation
    var interactiveNavigation: AppSkinAnimation
    var panel: AppSkinAnimation
    var overlay: AppSkinAnimation
    var drawer: AppSkinAnimation
    var reduced: AppSkinAnimation
    var reducedNavigation: AppSkinAnimation
    var reducedInteractiveNavigation: AppSkinAnimation
    var reducedPanel: AppSkinAnimation
    var reducedOverlay: AppSkinAnimation
    var reducedDrawer: AppSkinAnimation

    // Exact pre-S0 source values. In particular, the reader red, orange and
    // drawer RGB components are deliberately not rounded to their hex comments.
    static let classic = AppSkinTokens(
        accent: .rgb(219.0 / 255.0, 89.0 / 255.0, 60.0 / 255.0),
        readerAccent: .rgb(0.784, 0.145, 0.082),
        buttonOrange: .rgb(0.988344, 0.580456, 0.149036),
        drawerBackground: .rgb(0.10, 0.11, 0.12),
        drawerRow: .rgb(0.16, 0.15, 0.16),
        hudBackground: .black(opacity: 0.75),
        hudMaterial: .none,
        scrim: .black(opacity: 0.2),
        buttonRadius: 5, hudRadius: 5, smallRadius: 8, mediumRadius: 12, largeRadius: 16,
        floatingShadowOpacity: 0.13, floatingShadowRadius: 20,
        floatingShadowX: 0, floatingShadowY: 10,
        topBarTitle: AppSkinFont(size: 20, weight: .semibold, design: .default),
        pressedOpacity: 0.35, pressedScale: 1, animatesPress: false,
        pressRelease: .easeOut(duration: 0.22),
        pressReleaseReduced: .easeOut(duration: 0.22),
        rowHighlight: Color(uiColor: .systemGray5), rowPressedOpacity: 1,
        rowRelease: .easeOut(duration: 0.3),
        rowReleaseReduced: .easeOut(duration: 0.3),
        fast: .timingCurve(0.22, 0.72, 0.18, 1, duration: 0.14),
        standard: .timingCurve(0.25, 0.8, 0.25, 1, duration: 0.2),
        content: .easeInOut(duration: 0.28), hero: .easeInOut(duration: 0.5),
        spring: .spring(response: 0.3, damping: 0.82),
        navigation: .timingCurve(0.32, 0.72, 0, 1, duration: 0.34),
        interactiveNavigation: .interactiveSpring(response: 0.34, damping: 0.86, blend: 0.04),
        panel: .timingCurve(0.25, 0.8, 0.25, 1, duration: 0.22),
        overlay: .easeInOut(duration: 0.18), drawer: .easeInOut(duration: 0.25),
        reduced: .easeOut(duration: 0.1), reducedNavigation: .easeOut(duration: 0.12),
        reducedInteractiveNavigation: .easeOut(duration: 0.12), reducedPanel: .easeOut(duration: 0.1),
        reducedOverlay: .easeOut(duration: 0.08), reducedDrawer: .easeOut(duration: 0.12)
    )

    /// 新版「纸墨」：在经典基础上只覆盖 G0 定稿的外观项，布局常量不在这张表里。
    static let refined: AppSkinTokens = {
        var t = classic
        t.buttonOrange = classic.accent
        // 纸墨只有一个强调色：阅读器的暗红和品牌朱砂并存会显得是两套配色。
        t.readerAccent = classic.accent
        t.hudBackground = .black(opacity: 0.6)
        t.hudMaterial = .ultraThin
        t.scrim = .black(opacity: 0.25)
        t.buttonRadius = 10
        t.hudRadius = 12
        t.smallRadius = 10
        t.mediumRadius = 14
        t.largeRadius = 20
        t.floatingShadowOpacity = 0.10
        t.floatingShadowRadius = 24
        t.floatingShadowY = 12
        t.topBarTitle = AppSkinFont(size: 19, weight: .semibold, design: .rounded)
        t.pressedOpacity = 0.7
        t.pressedScale = 0.97
        t.animatesPress = true
        t.pressRelease = .spring(response: 0.3, damping: 0.7)
        t.rowRelease = .spring(response: 0.32, damping: 0.86)
        t.standard = .spring(response: 0.32, damping: 0.86)
        t.navigation = .spring(response: 0.38, damping: 0.9)
        t.drawer = .spring(response: 0.34, damping: 0.88)
        return t
    }()

    static var active: AppSkinTokens { AppTheme.current.tokens }
}
