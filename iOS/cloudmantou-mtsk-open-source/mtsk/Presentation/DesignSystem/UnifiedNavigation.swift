//
//  UnifiedNavigation.swift
//  mtsk
//
//  统一导航样式 - 返回按钮、顶栏按钮
//  解决问题: 书源管理(精简箭头) vs 详情页(玻璃圆形) 不一致
//

import SwiftUI

// MARK: - 统一返回按钮样式

/// 返回按钮样式配置
enum AppNavigationBackStyle {
    /// 标准样式: chevron.left + 文字 (默认)
    case standard
    /// 玻璃圆形: 半透明圆形背景 + chevron.left (用于详情页、阅读器覆盖层)
    case glassmorphic

    var showsTitle: Bool {
        switch self {
        case .standard: return true
        case .glassmorphic: return false
        }
    }

    var hasBackground: Bool {
        switch self {
        case .glassmorphic: return true
        case .standard: return false
        }
    }
}

/// 统一返回按钮 - 替代所有自定义实现
struct UnifiedBackButton: View {
    let title: String?
    let style: AppNavigationBackStyle
    var tint: Color?
    let action: () -> Void
    
    init(
        title: String? = nil,
        style: AppNavigationBackStyle = .standard,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.style = style
        self.tint = tint
        self.action = action
    }
    
    private var resolvedTint: Color {
        if let tint { return tint }
        
        switch style {
        case .glassmorphic:
            // 详情页、阅读器用墨色或主题色
            return InkPaper.ink
        case .standard:
            // 标准页面用导航主色
            return AppPalette.navigationTint
        }
    }
    
    private var accessibilityLabel: String {
        if let title, !title.isEmpty, title != "返回" {
            return "返回\(title)"
        }
        return "返回"
    }
    
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                // 统一图标: chevron.left
                Image(systemName: "chevron.left")
                    .font(.system(
                        size: style == .glassmorphic ? 18 : 19,
                        weight: .semibold
                    ))
                
                // 标准样式显示文字
                if style.showsTitle, let title, !title.isEmpty {
                    Text(title)
                        .appFont(size: 17, weight: .medium)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(resolvedTint)
            .frame(
                width: style == .glassmorphic ? 40 : nil,
                height: style == .glassmorphic ? 40 : nil,
                alignment: .center
            )
            .frame(
                minWidth: AppControlMetrics.minimumTouchTarget,
                minHeight: AppControlMetrics.minimumTouchTarget
            )
            // 玻璃圆形背景
            .appCircularTopBarButtonBackground(enabled: style.hasBackground, interactive: false)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPressableButtonStyle())
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - 统一顶栏工具按钮

/// 顶栏工具按钮样式 (分享、编辑、更多等)
enum AppNavigationToolButtonStyle {
    /// 标准: 纯图标
    case standard
    /// 玻璃圆形: 配合详情页、阅读器
    case glassmorphic
}

/// 统一顶栏工具按钮
struct UnifiedToolButton: View {
    let icon: String
    let style: AppNavigationToolButtonStyle
    var tint: Color?
    let action: () -> Void

    init(
        icon: String,
        style: AppNavigationToolButtonStyle = .standard,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) {
        self.icon = icon
        self.style = style
        self.tint = tint
        self.action = action
    }

    private var resolvedTint: Color {
        tint ?? (style == .glassmorphic ? InkPaper.ink : AppPalette.navigationTint)
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(resolvedTint)
                .frame(
                    width: style == .glassmorphic ? 40 : nil,
                    height: style == .glassmorphic ? 40 : nil,
                    alignment: .center
                )
                .frame(
                    minWidth: AppControlMetrics.minimumTouchTarget,
                    minHeight: AppControlMetrics.minimumTouchTarget
                )
                .appCircularTopBarButtonBackground(enabled: style == .glassmorphic, interactive: false)
                .contentShape(Rectangle())
        }
        .buttonStyle(AppPressableButtonStyle())
    }
}

// MARK: - 圆形顶栏按钮背景

private struct AppCircularTopBarButtonBackgroundModifier: ViewModifier {
    let enabled: Bool
    let interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            // 统一走全 App 的 appGlass：iOS 26 原生玻璃 / iOS 18–25 超薄材质 / 更低与「降低透明度」用纸面实底。
            content.appGlass(in: Circle(), interactive: interactive, opaqueFallback: InkPaper.surface)
        } else {
            content
        }
    }
}

// MARK: - View Extension

extension View {
    /// 顶栏圆形按钮（返回、工具按钮、更多菜单）共享背景外观，不含交互或导航状态。
    func appCircularTopBarButtonBackground(enabled: Bool = true, interactive: Bool = false) -> some View {
        modifier(AppCircularTopBarButtonBackgroundModifier(enabled: enabled, interactive: interactive))
    }

}

// MARK: - 兼容性扩展

extension View {
    /// 隐藏导航栏 (兼容多版本)
    @ViewBuilder
    func hidesNavigationBarCompat(_ hidden: Bool) -> some View {
        if #available(iOS 17.0, *) {
            self.toolbar(hidden ? .hidden : .visible, for: .navigationBar)
        } else {
            self.navigationBarHidden(hidden)
        }
    }

    /// 沉浸式顶栏：隐藏系统导航栏背景，内容延伸到栏下。
    func immersiveNavigationBarCompat() -> some View {
        modifier(ImmersiveNavigationModifier())
    }
}
