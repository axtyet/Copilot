import SwiftUI

/// 全 App 唯一的「液态玻璃」入口。
///
/// 设计原则（所有主题共用，新增主题自动继承）：
/// 1. 质感只用系统原生材质，不叠任何手绘描边、投影或默认光泽；
/// 2. 按系统版本自适应——iOS 26 及以上用 `.glassEffect`，iOS 18–25 用 `.ultraThinMaterial`
///    兜底，更低版本用不透明底色；调用方无感；
/// 3. 颜色只从当前主题的强调色来（由调用方传 `tint`），玻璃本身保持中性，
///    所以换主题、导入主题包、以后新增主题都不需要改这里，也无法关掉玻璃；
/// 4. 开启「降低透明度」时统一退回不透明底，保证可读性。
private struct AppGlassModifier<S: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S
    let tint: Color?
    let tintOpacity: Double
    let fallback: Color?
    let interactive: Bool
    let opaqueFallback: Color?
    let forceOpaque: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if forceOpaque || reduceTransparency {
            opaque(content)
        } else if #available(iOS 26.0, *) {
            nativeGlass(content)
        } else if #available(iOS 18.0, *) {
            materialGlass(content)
        } else {
            legacy(content)
        }
    }

    /// iOS 26+：系统原生玻璃，边缘折射与按压高光都交给系统。
    @available(iOS 26.0, *)
    @ViewBuilder
    private func nativeGlass(_ content: Content) -> some View {
        if let tint {
            content.glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            content.glassEffect(.regular.interactive(interactive), in: shape)
        }
    }

    /// iOS 18–25：超薄材质模拟，版式与原生玻璃一致，只差质感。
    @ViewBuilder
    private func materialGlass(_ content: Content) -> some View {
        content.background {
            ZStack {
                shape.fill(.ultraThinMaterial)
                if let tint { shape.fill(tint.opacity(tintOpacity)) }
            }
            .compositingGroup()
        }
    }

    /// iOS 17 及以下：不做玻璃，退回纯色底。
    @ViewBuilder
    private func legacy(_ content: Content) -> some View {
        if let fallback {
            content.background(shape.fill(fallback))
        } else {
            content.background(shape.fill(Color(.secondarySystemBackground)))
        }
    }

    /// 降低透明度：统一用不透明底。
    @ViewBuilder
    private func opaque(_ content: Content) -> some View {
        if let opaqueFallback {
            content.background(shape.fill(opaqueFallback))
        } else if let fallback {
            content.background {
                ZStack {
                    Color(.secondarySystemBackground)
                    fallback
                }
                .compositingGroup()
                .clipShape(shape)
            }
        } else {
            content.background(shape.fill(Color(.secondarySystemBackground)))
        }
    }
}

extension View {
    /// 给视图加上玻璃背景。
    /// - Parameters:
    ///   - shape: 玻璃的形状（胶囊、圆角矩形等）。
    ///   - tint: 彩色玻璃的主色；为 nil 时是普通玻璃。
    ///   - fallback: 纯色兜底；为 nil 时用系统次级底色。
    ///   - interactive: 按下时有系统的光效反馈（用于可点击的控件）。
    ///   - opaqueFallback: 开启「降低透明度」时使用的不透明实底。
    ///   - forceOpaque: 固定用不透明底（如灯下主题的纸面），不走玻璃。
    ///   - tintOpacity: iOS 18–25 兜底时叠在超薄材质上的主色浓度，默认 0.16。
    func appGlass<S: Shape>(
        in shape: S,
        tint: Color? = nil,
        fallback: Color? = nil,
        interactive: Bool = false,
        opaqueFallback: Color? = nil,
        forceOpaque: Bool = false,
        tintOpacity: Double = 0.16
    ) -> some View {
        modifier(
            AppGlassModifier(
                shape: shape,
                tint: tint,
                tintOpacity: tintOpacity,
                fallback: fallback,
                interactive: interactive,
                opaqueFallback: opaqueFallback,
                forceOpaque: forceOpaque
            )
        )
    }

    /// 沉浸式滚动：iOS 26 起系统会给贴顶滚动的 ScrollView 自动叠一层滚动边缘效果，
    /// 真正沉浸时显式关掉，让内容从状态栏下直接透出来。
    @ViewBuilder
    func hideTopScrollEdgeWhenImmersive(_ immersive: Bool) -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectHidden(immersive, for: .top)
        } else {
            self
        }
    }

    /// 侧边抽屉的玻璃背景：系统玻璃（iOS 26）/ 超薄材质（低版本），透出后面的书架内容。
    func drawerGlassBackground() -> some View {
        modifier(DrawerGlassBackgroundModifier())
    }
}

/// 把相邻的玻璃元素放进同一个容器：iOS 26 上它们会共享采样、靠近时融合；低版本或降低透明度时原样排版。
struct AppGlassGroup<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(iOS 26.0, *), !reduceTransparency {
            GlassEffectContainer(spacing: spacing, content: content)
        } else {
            content()
        }
    }
}

/// 抽屉玻璃背景实现。
private struct DrawerGlassBackgroundModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background { Rectangle().fill(Color(.secondarySystemBackground)).ignoresSafeArea() }
        } else if #available(iOS 26.0, *) {
            content.background {
                Rectangle()
                    .fill(.clear)
                    .glassEffect(.regular, in: Rectangle())
                    .ignoresSafeArea()
            }
        } else {
            content.background {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
            }
        }
    }
}

/// 沉浸式顶栏：隐藏导航栏背景、内容延伸到栏下（上滑不被白 bar 截断）。
struct ImmersiveNavigationModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.toolbarBackground(.hidden, for: .navigationBar)
        } else {
            content
        }
    }
}
