import SwiftUI

/// 原生 API 从 iOS 18 可用。应用统一从 iOS 26 启用，呈现方式和转场修饰符共用此判断。
enum AppZoomTransition {
    static var isSupported: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    /// iOS 27 起，sheet 里的 NavigationStack 用 zoom 推入时会把整个 sheet 藏掉、只露出后面的界面，
    /// 目标页再直接跳出（Apple 论坛 848913 / FB24996035）。模态呈现的导航栈里不再声明 zoom，
    /// 退回系统默认推入转场；普通导航栈和 iOS 26 保持原生缩放。
    static var supportsModalNavigation: Bool {
        if #available(iOS 27.0, *) { return false }
        return true
    }

    /// 当前环境是否允许声明 zoom 推入转场。
    static func allowsNavigationZoom(isModalNavigation: Bool) -> Bool {
        isSupported && (!isModalNavigation || supportsModalNavigation)
    }
}

private struct AppZoomNavigationIsModalKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// 所在导航栈是否由 sheet / fullScreenCover 等模态呈现；由 `CompatibleNavigationRoot` 写入。
    var appZoomNavigationIsModal: Bool {
        get { self[AppZoomNavigationIsModalKey.self] }
        set { self[AppZoomNavigationIsModalKey.self] = newValue }
    }
}

private struct AppZoomSourceModifier<ID: Hashable>: ViewModifier {
    @Environment(\.appZoomNavigationIsModal) private var isModalNavigation
    let id: ID
    let namespace: Namespace.ID
    let cornerRadius: CGFloat?

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), AppZoomTransition.allowsNavigationZoom(isModalNavigation: isModalNavigation) {
            if let cornerRadius {
                content.matchedTransitionSource(id: id, in: namespace) { configuration in
                    configuration.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                }
            } else {
                content.matchedTransitionSource(id: id, in: namespace)
            }
        } else {
            content
        }
    }
}

private struct AppZoomDestinationModifier<ID: Hashable>: ViewModifier {
    @Environment(\.appZoomNavigationIsModal) private var isModalNavigation
    let id: ID
    let namespace: Namespace.ID

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), AppZoomTransition.allowsNavigationZoom(isModalNavigation: isModalNavigation) {
            content.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            content
        }
    }
}

extension View {
    /// 跨视图导航时，来源和目标共用所在页面的命名空间及同一类型的标识。
    func appZoomSource<ID: Hashable>(id: ID, in namespace: Namespace.ID, cornerRadius: CGFloat? = nil) -> some View {
        modifier(AppZoomSourceModifier(id: id, namespace: namespace, cornerRadius: cornerRadius))
    }

    /// 挂在导航目标、sheet 或 fullScreenCover 的根视图上。
    func appZoomDestination<ID: Hashable>(id: ID, in namespace: Namespace.ID) -> some View {
        modifier(AppZoomDestinationModifier(id: id, namespace: namespace))
    }
}

/// 标签和目标由同一个 NavigationLink 持有时，每个链接独立配对，无需向父视图传递标识。
struct AppZoomLink<Destination: View, Label: View>: View {
    var cornerRadius: CGFloat? = nil
    @ViewBuilder let destination: () -> Destination
    @ViewBuilder let label: () -> Label
    @Namespace private var namespace

    var body: some View {
        NavigationLink {
            destination().appZoomDestination(id: namespace, in: namespace)
        } label: {
            label().appZoomSource(id: namespace, in: namespace, cornerRadius: cornerRadius)
        }
    }
}
