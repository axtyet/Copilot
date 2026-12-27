import SwiftUI
import UIKit

struct BookshelfDragValue {
    let isStartAllowed: Bool
    let translation: CGSize
    let predictedEndTranslation: CGSize
    let isCancelled: Bool
}

private struct HomeSwipeReservedFrames: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    /// 首页中自带横滑操作的控件上报可见区域，不额外添加手势或拦截点击。
    func reservesHomeSwipe() -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: HomeSwipeReservedFrames.self, value: [proxy.frame(in: .global)])
            }
            .allowsHitTesting(false)
        }
    }
}

/// 仅在手势起点查询。滚动改变位置时无需触发首页视图刷新。
private final class HomeSwipeRegions {
    var frames: [CGRect] = []
}

/// Reject vertical touches before recognition. Ignoring onChanged after a
/// SwiftUI drag has begun is too late to give a ScrollView its pan back.
///
/// 调用方必须把它挂在不随抽屉位移、缩放的根容器上，且该容器位于页面、遮罩、抽屉三者的共同祖先
/// （见 `RootView.body`）。识别器绑定在宿主视图上，平移量按宿主视图坐标计算：挂进会被
/// `.offset` / `scaleEffect` 移动的页面里，手指位移会被页面自身的位移抵消而明显落后于手指；
/// 挂进页面里还会漏掉抽屉打开后落在遮罩和抽屉上的触摸，导致无法反向拖动收回。
struct BookshelfHorizontalDrag: ViewModifier {
    /// iOS 18 以下走 SwiftUI DragGesture：外层 ScrollView 接管时它会被取消且不调 onEnded，
    /// RootView 靠这个 GestureState 回落到 false 来兜底归位。
    let isActive: GestureState<Bool>
    let shouldReceiveTouch: (CGPoint, Bool) -> Bool
    let canBegin: (CGSize) -> Bool
    let onChanged: (BookshelfDragValue) -> Void
    let onEnded: (BookshelfDragValue) -> Void
    @State private var regions = HomeSwipeRegions()

    private func acceptsStart(_ point: CGPoint) -> Bool {
        shouldReceiveTouch(point, regions.frames.contains { $0.contains(point) })
    }

    func body(content: Content) -> some View {
        draggable(content)
            .onPreferenceChange(HomeSwipeReservedFrames.self) { [regions] in regions.frames = $0 }
    }

    @ViewBuilder
    private func draggable(_ content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.gesture(DirectionalPan(
                shouldReceiveTouch: acceptsStart,
                canBegin: canBegin,
                onChanged: onChanged,
                onEnded: onEnded
            ))
        } else {
            content.simultaneousGesture(
                DragGesture(minimumDistance: 20, coordinateSpace: .global)
                    .updating(isActive) { _, active, _ in active = true }
                    .onChanged {
                        onChanged(.init(
                            isStartAllowed: acceptsStart($0.startLocation),
                            translation: $0.translation,
                            predictedEndTranslation: $0.predictedEndTranslation,
                            isCancelled: false
                        ))
                    }
                    .onEnded {
                        onEnded(.init(
                            isStartAllowed: acceptsStart($0.startLocation),
                            translation: $0.translation,
                            predictedEndTranslation: $0.predictedEndTranslation,
                            isCancelled: false
                        ))
                    }
            )
        }
    }

    /// 触摸起点是否落在会自行消费横滑的容器（发现页频道栏、筛选项、横向书单等）内：
    /// 取最近的 `UIScrollView` 祖先（含自身）按 `BookshelfDrawerPolicy.isHorizontalScroller` 判定。
    /// 最近的是纵向主滚动页或抽屉自身的纵向菜单时返回 `false`，抽屉手势照常；
    /// 书籍行 `UITableView` 是纵向操作容器，不参与判定（避免单元格取整误差把整行误判成横向滚动区）。
    /// 仅 iOS 18+ 的原生 pan 识别器拿得到触摸起点；iOS 18 以下的 SwiftUI `DragGesture` 不做过滤。
    static func touchStartsInHorizontalScroller(_ view: UIView?) -> Bool {
        var current = view
        while let candidate = current {
            if let scrollView = candidate as? UIScrollView {
                guard !(scrollView is UITableView) else { return false }
                return BookshelfDrawerPolicy.isHorizontalScroller(
                    contentSize: scrollView.contentSize,
                    boundsSize: scrollView.bounds.size
                )
            }
            current = candidate.superview
        }
        return false
    }
}

@available(iOS 18.0, *)
private struct DirectionalPan: UIGestureRecognizerRepresentable {
    let shouldReceiveTouch: (CGPoint) -> Bool
    let canBegin: (CGSize) -> Bool
    let onChanged: (BookshelfDragValue) -> Void
    let onEnded: (BookshelfDragValue) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(shouldReceiveTouch: shouldReceiveTouch, canBegin: canBegin)
    }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }
    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.shouldReceiveTouch = shouldReceiveTouch
        context.coordinator.canBegin = canBegin
    }
    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let delta = pan.translation(in: pan.view)
        let velocity = pan.velocity(in: pan.view)
        let value = BookshelfDragValue(
            isStartAllowed: true,
            translation: CGSize(width: delta.x, height: delta.y),
            predictedEndTranslation: CGSize(width: delta.x + velocity.x * 0.2, height: delta.y + velocity.y * 0.2),
            isCancelled: false
        )
        switch pan.state {
        case .began, .changed:
            onChanged(value)
        case .ended:
            onEnded(value)
        case .cancelled, .failed:
            onEnded(.init(
                isStartAllowed: false,
                translation: value.translation,
                predictedEndTranslation: value.translation,
                isCancelled: true
            ))
        default: break
        }
    }
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var shouldReceiveTouch: (CGPoint) -> Bool
        var canBegin: (CGSize) -> Bool

        init(
            shouldReceiveTouch: @escaping (CGPoint) -> Bool,
            canBegin: @escaping (CGSize) -> Bool
        ) {
            self.shouldReceiveTouch = shouldReceiveTouch
            self.canBegin = canBegin
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard gestureRecognizer.numberOfTouches == 0, let window = gestureRecognizer.view?.window else { return false }
            return shouldReceiveTouch(touch.location(in: window))
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return canBegin(CGSize(width: velocity.x, height: velocity.y))
        }
    }
}

/// Scoped compatibility for iOS 16.0–16.3. It only touches the closest ancestor
/// scroll view; other tabs/readers keep their own scrolling policy.
struct BookshelfVerticalBounceProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.scheduleConfiguration() }
    final class Probe: UIView {
        override func didMoveToWindow() { super.didMoveToWindow(); scheduleConfiguration() }
        func scheduleConfiguration() {
            DispatchQueue.main.async { [weak self] in
                var candidate = self?.superview
                while let view = candidate {
                    if let scroll = view as? UIScrollView {
                        scroll.bounces = true
                        scroll.alwaysBounceVertical = true
                        return
                    }
                    candidate = view.superview
                }
            }
        }
    }
}

extension View {
    @ViewBuilder
    func bookshelfVerticalBounce() -> some View {
        if #available(iOS 16.4, *) { self.scrollBounceBehavior(.always, axes: .vertical) }
        else { self }
    }
}
