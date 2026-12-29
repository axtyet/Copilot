//
//  AppAccessibility.swift
//  mtsk
//
//  无障碍公共能力：降低透明度、增强对比度、VoiceOver 公告、不改布局的扩大点击区域。
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum AppAccessibility {
    /// VoiceOver 是否正在运行。自动轮播等自动运动应据此暂停。
    static var isVoiceOverRunning: Bool {
        #if canImport(UIKit)
        UIAccessibility.isVoiceOverRunning
        #else
        false
        #endif
    }

    /// 让 VoiceOver 朗读一条短暂出现的提示（Toast 没有焦点，不公告就会被漏掉）。
    @MainActor
    static func announce(_ message: String) {
        #if canImport(UIKit)
        guard UIAccessibility.isVoiceOverRunning, !message.isEmpty else { return }
        UIAccessibility.post(notification: .announcement, argument: message)
        #endif
    }
}

extension Color {
    /// 随「增强对比度」切换的颜色：`normal` 为常规值，`increased` 为开启增强对比度时的值。
    static func appContrastAware(normal: UIColor, increased: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.accessibilityContrast == .high ? increased : normal
        })
    }
}

private struct AppBlurBackground<S: InsettableShape>: ViewModifier {
    let shape: S

    func body(content: Content) -> some View {
        content.appGlass(in: shape)
    }
}

private struct SpokenAnnouncementModifier: ViewModifier {
    let message: String

    func body(content: Content) -> some View {
        content
            .onAppear { AppAccessibility.announce(message) }
            .onChange(of: message) { AppAccessibility.announce($0) }
    }
}

extension View {
    /// 毛玻璃背景；系统开启「降低透明度」时换成不透明的次级底色。
    func appBlurBackground<S: InsettableShape>(in shape: S) -> some View {
        modifier(AppBlurBackground(shape: shape))
    }

    /// 出现 / 变化时由 VoiceOver 朗读（用于 Toast、状态提示）。
    func appAnnounces(_ message: String) -> some View {
        modifier(SpokenAnnouncementModifier(message: message))
    }

    /// 把点击区域向四周扩大到至少 44pt，但不改变布局（视觉尺寸、间距都不变）。
    func appExpandedHitArea(visibleSize: CGFloat) -> some View {
        let inset = max((AppControlMetrics.minimumTouchTarget - visibleSize) / 2, 0)
        return padding(inset).contentShape(Rectangle()).padding(-inset)
    }
}
