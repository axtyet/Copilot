import SwiftUI
import UIKit

struct BookshelfDragValue {
    let translation: CGSize
    let predictedEndTranslation: CGSize
}

/// Reject vertical touches before recognition. Ignoring onChanged after a
/// SwiftUI drag has begun is too late to give a ScrollView its pan back.
struct BookshelfHorizontalDrag: ViewModifier {
    /// iOS 18 以下走 SwiftUI DragGesture：外层 ScrollView 接管时它会被取消且不调 onEnded，
    /// RootView 靠这个 GestureState 回落到 false 来兜底归位。
    let isActive: GestureState<Bool>
    let canBegin: (CGSize) -> Bool
    let onChanged: (BookshelfDragValue) -> Void
    let onEnded: (BookshelfDragValue) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.gesture(DirectionalPan(canBegin: canBegin, onChanged: onChanged, onEnded: onEnded))
        } else {
            content.simultaneousGesture(
                DragGesture(minimumDistance: 20)
                    .updating(isActive) { _, active, _ in active = true }
                    .onChanged { onChanged(.init(translation: $0.translation, predictedEndTranslation: $0.predictedEndTranslation)) }
                    .onEnded { onEnded(.init(translation: $0.translation, predictedEndTranslation: $0.predictedEndTranslation)) }
            )
        }
    }
}

@available(iOS 18.0, *)
private struct DirectionalPan: UIGestureRecognizerRepresentable {
    let canBegin: (CGSize) -> Bool
    let onChanged: (BookshelfDragValue) -> Void
    let onEnded: (BookshelfDragValue) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(canBegin: canBegin) }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }
    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.canBegin = canBegin
    }
    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let delta = pan.translation(in: pan.view)
        let velocity = pan.velocity(in: pan.view)
        let value = BookshelfDragValue(translation: CGSize(width: delta.x, height: delta.y),
            predictedEndTranslation: CGSize(width: delta.x + velocity.x * 0.2, height: delta.y + velocity.y * 0.2))
        switch pan.state {
        case .began, .changed: onChanged(value)
        case .ended: onEnded(value)
        case .cancelled, .failed:
            onEnded(.init(translation: value.translation, predictedEndTranslation: value.translation))
        default: break
        }
    }
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var canBegin: (CGSize) -> Bool
        init(canBegin: @escaping (CGSize) -> Bool) { self.canBegin = canBegin }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            guard abs(velocity.x) > abs(velocity.y) * BookshelfDrawerPolicy.horizontalDominanceRatio else { return false }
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
