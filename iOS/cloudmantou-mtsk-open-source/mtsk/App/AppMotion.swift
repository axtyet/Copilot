//
//  AppMotion.swift
//  mtsk
//
//  Created by Codex on 2026/5/11.
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum AppMotion {
    // MARK: - 令牌（调用点没有 @Environment 时用；读取系统“减弱动态效果”开关，按下一次动画生效）
    //
    // 时长梯度：fast 0.14 / standard 0.2 / content 0.28 / hero 0.5。新代码只用这些档位，
    // 不再手写 `.easeInOut(duration:)`。

    /// 系统“减弱动态效果”是否开启。
    static var reduceMotionEnabled: Bool {
        #if canImport(UIKit)
        UIAccessibility.isReduceMotionEnabled
        #else
        false
        #endif
    }

    private static func resolved(_ animation: Animation) -> Animation {
        reduceMotionEnabled ? AppSkinTokens.active.reduced.animation : animation
    }

    /// 按下 / 选中态切换等微反馈。
    static var fast: Animation { resolved(AppSkinTokens.active.fast.animation) }
    /// 面板、浮层、列表项的常规出入。
    static var standard: Animation { resolved(AppSkinTokens.active.standard.animation) }
    /// 同一区域内内容切换（如听书封面 / 歌词）。
    static var content: Animation { resolved(AppSkinTokens.active.content.animation) }
    /// 大幅形变（听书播放页模式切换）。
    static var hero: Animation { resolved(AppSkinTokens.active.hero.animation) }
    /// 手势释放后的回弹（滑动行归位、胶囊展开）。
    static var spring: Animation { resolved(AppSkinTokens.active.spring.animation) }

    static func navigation(reduceMotion: Bool) -> Animation {
        let tokens = AppSkinTokens.active
        return (reduceMotion ? tokens.reducedNavigation : tokens.navigation).animation
    }

    static func interactiveNavigation(reduceMotion: Bool) -> Animation {
        let tokens = AppSkinTokens.active
        return (reduceMotion ? tokens.reducedInteractiveNavigation : tokens.interactiveNavigation).animation
    }

    static func panel(reduceMotion: Bool) -> Animation {
        let tokens = AppSkinTokens.active
        return (reduceMotion ? tokens.reducedPanel : tokens.panel).animation
    }

    static func overlay(reduceMotion: Bool) -> Animation {
        let tokens = AppSkinTokens.active
        return (reduceMotion ? tokens.reducedOverlay : tokens.overlay).animation
    }

    /// 香色 CWLateralSlide 标准抽屉过渡动效（0.25s 缓动平移）。
    static func drawer(reduceMotion: Bool) -> Animation {
        let tokens = AppSkinTokens.active
        return (reduceMotion ? tokens.reducedDrawer : tokens.drawer).animation
    }
}

extension AnyTransition {
    static var appPagePush: AnyTransition {
        .asymmetric(
            insertion: .move(edge: .trailing),
            removal: .move(edge: .trailing)
        )
    }

    static var appOverlayFade: AnyTransition {
        .opacity
    }

    /// 从边缘滑入；“减弱动态效果”开启时只淡入淡出。
    static func appMove(edge: Edge) -> AnyTransition {
        AppMotion.reduceMotionEnabled ? .opacity : .move(edge: edge)
    }

    /// 从边缘滑入并淡入；“减弱动态效果”开启时只淡入淡出。
    static func appMoveFade(edge: Edge) -> AnyTransition {
        AppMotion.reduceMotionEnabled ? .opacity : .move(edge: edge).combined(with: .opacity)
    }
}

enum AppHaptics {
    static let userDefaultsKey = "app.haptics.enabled"

    static var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: userDefaultsKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: userDefaultsKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: userDefaultsKey)
        }
    }

    static func light() {
        guard isEnabled else { return }
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }

    static func selection() {
        guard isEnabled else { return }
        #if canImport(UIKit)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }

    static func success() {
        guard isEnabled else { return }
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }

    static func warning() {
        guard isEnabled else { return }
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        #endif
    }
}

/// 按下反馈对齐 UIKit 系统按钮（香色同款）：只变暗、不缩放，按下即暗、松手渐亮。
struct AppPressableButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        let tokens = AppSkinTokens.active
        let release = reduceMotion ? tokens.pressReleaseReduced : tokens.pressRelease
        let content = configuration.label
            .opacity(configuration.isPressed ? tokens.pressedOpacity : 1)
        if tokens.pressedScale == 1 {
            // Even an identity transform can change SF Symbol rasterization.
            // Keep the classic rendering path exactly as it was before skins.
            content.animation(configuration.isPressed && !tokens.animatesPress ? nil : release.animation,
                              value: configuration.isPressed)
        } else {
            content.scaleEffect(configuration.isPressed && !reduceMotion ? tokens.pressedScale : 1)
                .animation(configuration.isPressed && !tokens.animatesPress ? nil : release.animation,
                           value: configuration.isPressed)
        }
    }
}

/// An explicit hit shape keeps the complete row tappable, including Spacer.
struct AppRowHighlightButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        let tokens = AppSkinTokens.active
        let release = reduceMotion ? tokens.rowReleaseReduced : tokens.rowRelease
        if AppSkinLayout.active.rowHighlight.isInk {
            // 新版：按下时浮出内缩 8pt 的圆角纸色高亮，内容轻微下沉；松手弹簧回弹。
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
                .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(InkPaper.fill)
                        .padding(.horizontal, AppSpacing.small)
                        .opacity(configuration.isPressed ? 1 : 0)
                )
                .animation(configuration.isPressed ? .easeOut(duration: 0.08) : release.animation,
                           value: configuration.isPressed)
        } else {
            configuration.label
                .contentShape(Rectangle())
                .background(tokens.rowHighlight.opacity(configuration.isPressed ? tokens.rowPressedOpacity : 0))
                .animation(configuration.isPressed ? nil : release.animation, value: configuration.isPressed)
        }
    }
}
