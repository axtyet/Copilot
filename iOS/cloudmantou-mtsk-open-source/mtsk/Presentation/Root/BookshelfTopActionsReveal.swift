import SwiftUI
import UIKit

enum BookshelfTopActionsRevealPolicy {
    static let revealPullDistance: CGFloat = 28
    /// 橡皮筋阻尼会让越界量小于手指位移；手势取消或刷新接管前也能据此先显示。
    static let revealFingerDistance: CGFloat = 32
    static let hideScrollDistance: CGFloat = 12

    /// `offsetFromTop` 以书架内容停在顶部为 0：向下拉为负，向下浏览内容后为正。
    static func updatedVisibility(previous: Bool, offsetFromTop: CGFloat) -> Bool {
        if offsetFromTop <= -revealPullDistance { return true }
        if offsetFromTop >= hideScrollDistance { return false }
        return previous
    }
}

/// 旁听书架自身的滚动偏移与 pan 手势，不接管滚动代理，也不改变滚动或下拉刷新行为。
struct BookshelfTopActionsScrollProbe: UIViewRepresentable {
    let onOffsetChanged: (CGFloat) -> Void
    let onPullDown: () -> Void

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.onOffsetChanged = onOffsetChanged
        view.onPullDown = onPullDown
        return view
    }

    func updateUIView(_ view: Probe, context: Context) {
        view.onOffsetChanged = onOffsetChanged
        view.onPullDown = onPullDown
        view.scheduleAttach()
    }

    static func dismantleUIView(_ view: Probe, coordinator: ()) {
        view.detach()
    }

    final class Probe: UIView {
        var onOffsetChanged: ((CGFloat) -> Void)?
        var onPullDown: (() -> Void)?
        private weak var scrollView: UIScrollView?
        private weak var pan: UIPanGestureRecognizer?
        private var offsetObservation: NSKeyValueObservation?
        private var panStartedAtTop = false
        private var isAttachScheduled = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detach() }
            else { scheduleAttach() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if scrollView == nil { scheduleAttach() }
        }

        /// SwiftUI 可能先调用 update 再挂入滚动容器，推迟到下一轮布局后附着并补一次重试。
        func scheduleAttach() {
            guard !isAttachScheduled else { return }
            isAttachScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isAttachScheduled = false
                self.attachIfNeeded()
            }
        }

        private func attachIfNeeded() {
            guard window != nil, let scroll = enclosingScrollView() else { return }
            if scroll === scrollView {
                if offsetObservation == nil { startObserving(scroll) }
                return
            }
            detach()
            scrollView = scroll
            panStartedAtTop = false
            pan = scroll.panGestureRecognizer
            scroll.panGestureRecognizer.addTarget(self, action: #selector(handlePan(_:)))
            startObserving(scroll)
        }

        private func startObserving(_ scroll: UIScrollView) {
            offsetObservation = scroll.observe(\.contentOffset, options: [.new]) { [weak self] scroll, _ in
                // UIScrollView 的 contentOffset 只在主线程变化。
                MainActor.assumeIsolated { self?.reportOffset(from: scroll) }
            }
        }

        func detach() {
            offsetObservation?.invalidate()
            offsetObservation = nil
            pan?.removeTarget(self, action: #selector(handlePan(_:)))
            pan = nil
            panStartedAtTop = false
            scrollView = nil
        }

        private func enclosingScrollView() -> UIScrollView? {
            var ancestor = superview
            while let view = ancestor {
                if let scroll = view as? UIScrollView { return scroll }
                ancestor = view.superview
            }
            return nil
        }

        private func offsetFromTop(in scroll: UIScrollView) -> CGFloat {
            scroll.contentOffset.y + scroll.adjustedContentInset.top
        }

        private func reportOffset(from scroll: UIScrollView) {
            onOffsetChanged?(offsetFromTop(in: scroll))
        }

        @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let scroll = scrollView else { return }
            let translation = gesture.translation(in: scroll)
            switch gesture.state {
            case .began:
                panStartedAtTop = offsetFromTop(in: scroll) <= 4
            case .changed, .ended, .cancelled:
                if panStartedAtTop,
                   translation.y >= BookshelfTopActionsRevealPolicy.revealFingerDistance,
                   abs(translation.y) > abs(translation.x) {
                    onPullDown?()
                }
                reportOffset(from: scroll)
                if gesture.state != .changed { panStartedAtTop = false }
            case .failed:
                panStartedAtTop = false
            default:
                break
            }
        }
    }
}
