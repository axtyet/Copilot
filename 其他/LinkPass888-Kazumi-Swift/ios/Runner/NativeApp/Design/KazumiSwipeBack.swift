import SwiftUI
import UIKit

struct KazumiWindowRectReader: UIViewRepresentable {
    var onChange: (CGRect) -> Void

    func makeUIView(context: Context) -> ProbeRectView {
        let view = ProbeRectView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onRectChange = onChange
        return view
    }

    func updateUIView(_ uiView: ProbeRectView, context: Context) {
        uiView.onRectChange = onChange
        uiView.reportIfNeeded()
    }

    @MainActor
    final class ProbeRectView: UIView {
        var onRectChange: ((CGRect) -> Void)?
        private var lastReported: CGRect = .null

        override func didMoveToWindow() {
            super.didMoveToWindow()
            reportIfNeeded()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            reportIfNeeded()
        }

        func reportIfNeeded() {
            guard window != nil, bounds.width > 0, bounds.height > 0 else { return }
            let rectInWindow = convert(bounds, to: nil)
            guard rectInWindow != lastReported else { return }
            lastReported = rectInWindow
            onRectChange?(rectInWindow)
        }
    }
}

struct KazumiSwipeBackEnabler: UIViewRepresentable {
    var isEnabled: Bool = true
    var excludedWindowRect: CGRect = .zero

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isEnabled = isEnabled
        view.excludedWindowRect = excludedWindowRect
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.isEnabled = isEnabled
        uiView.excludedWindowRect = excludedWindowRect
        uiView.syncIfNeeded()
    }

    @MainActor
    final class ProbeView: UIView {
        private static let resyncFirstDelay: Duration = .milliseconds(80)
        private static let resyncSecondDelay: Duration = .milliseconds(350)

        var isEnabled: Bool = true
        var excludedWindowRect: CGRect = .zero
        private weak var cachedNavigation: UINavigationController?
        private weak var cachedCoordinator: SwipeBackCoordinator?
        private weak var hookedTransitionCoordinator: (any UIViewControllerTransitionCoordinator)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isOpaque = false
            isUserInteractionEnabled = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            if let navigation = cachedNavigation, let coordinator = cachedCoordinator {
                coordinator.attachIfNeeded(to: navigation)
            }
            return false
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else {
                cachedNavigation = nil
                cachedCoordinator = nil
                hookedTransitionCoordinator = nil
                return
            }
            installAndSync()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.resyncFirstDelay)
                self?.syncIfNeeded()
                try? await Task.sleep(for: Self.resyncSecondDelay)
                self?.syncIfNeeded()
            }
        }

        func syncIfNeeded() {
            guard window != nil else { return }
            if let navigation = cachedNavigation, let coordinator = cachedCoordinator {
                coordinator.attachIfNeeded(to: navigation)
            } else {
                installAndSync()
            }
        }

        func installAndSync() {
            guard window != nil else { return }
            guard let navigation = cachedNavigation ?? resolveNavigationController() else { return }
            cachedNavigation = navigation
            let coordinator = KazumiSwipeBack.install(on: navigation, probe: self)
            cachedCoordinator = coordinator
            if let transition = navigation.transitionCoordinator,
               transition !== hookedTransitionCoordinator {
                hookedTransitionCoordinator = transition
                transition.animate(alongsideTransition: nil) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.syncIfNeeded()
                    }
                }
            }
        }

        func belongs(to topViewController: UIViewController?) -> Bool {
            guard let topView = topViewController?.view, window != nil else { return false }
            return isDescendant(of: topView)
        }

        func shouldExclude(pointInWindow point: CGPoint, windowBounds: CGRect) -> Bool {
            guard !excludedWindowRect.isEmpty else { return false }
            let padded = excludedWindowRect.insetBy(dx: -2, dy: -2)
            if padded.contains(point) { return true }
            if excludedWindowRect.minX <= 2,
               excludedWindowRect.maxX >= windowBounds.width - 2,
               point.y <= excludedWindowRect.maxY + 2 {
                return true
            }
            return false
        }

        private func resolveNavigationController() -> UINavigationController? {
            var responder: UIResponder? = superview
            while let current = responder {
                if let navigation = current as? UINavigationController {
                    return navigation
                }
                if let controller = current as? UIViewController,
                   let navigation = controller.navigationController {
                    return navigation
                }
                responder = current.next
            }
            return nil
        }
    }
}

@MainActor
enum KazumiSwipeBack {
    private static var coordinators: [ObjectIdentifier: SwipeBackCoordinator] = [:]

    @discardableResult
    static func install(
        on navigation: UINavigationController,
        probe: KazumiSwipeBackEnabler.ProbeView? = nil
    ) -> SwipeBackCoordinator {
        coordinators = coordinators.filter { $0.value.navigation != nil }

        let key = ObjectIdentifier(navigation)
        let coordinator: SwipeBackCoordinator
        if let existing = coordinators[key] {
            coordinator = existing
        } else {
            let created = SwipeBackCoordinator(navigation: navigation)
            coordinators[key] = created
            coordinator = created
        }

        if let probe {
            coordinator.register(probe)
        }
        coordinator.attachIfNeeded(to: navigation)
        return coordinator
    }
}

@MainActor
final class SwipeBackCoordinator: NSObject, UIGestureRecognizerDelegate {
    private struct WeakProbe {
        weak var value: KazumiSwipeBackEnabler.ProbeView?
    }

    weak var navigation: UINavigationController?
    private weak var originalEdgeDelegate: UIGestureRecognizerDelegate?
    private weak var originalContentDelegate: UIGestureRecognizerDelegate?
    private var probes: [WeakProbe] = []

    init(navigation: UINavigationController) {
        self.navigation = navigation
        super.init()
    }

    func register(_ probe: KazumiSwipeBackEnabler.ProbeView) {
        probes.removeAll { $0.value == nil || $0.value === probe }
        probes.append(WeakProbe(value: probe))
    }

    func attachIfNeeded(to navigation: UINavigationController) {
        if let edgeGesture = navigation.interactivePopGestureRecognizer {
            if let existing = edgeGesture.delegate, existing !== self {
                originalEdgeDelegate = existing
            }
            if edgeGesture.delegate !== self {
                edgeGesture.delegate = self
            }
            if !edgeGesture.isEnabled {
                edgeGesture.isEnabled = true
            }
        }

        #if !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *),
           let contentGesture = navigation.interactiveContentPopGestureRecognizer {
            if let existing = contentGesture.delegate, existing !== self {
                originalContentDelegate = existing
            }
            if contentGesture.delegate !== self {
                contentGesture.delegate = self
            }
            if !contentGesture.isEnabled {
                contentGesture.isEnabled = true
            }
        }
        #endif
    }

    private func activeProbe() -> KazumiSwipeBackEnabler.ProbeView? {
        probes.removeAll { $0.value == nil }
        guard let top = navigation?.topViewController else { return nil }
        return probes.last { $0.value?.belongs(to: top) == true }?.value
    }

    private func fallbackDelegate(for gestureRecognizer: UIGestureRecognizer) -> UIGestureRecognizerDelegate? {
        if gestureRecognizer === navigation?.interactivePopGestureRecognizer {
            return originalEdgeDelegate
        }
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *),
           gestureRecognizer === navigation?.interactiveContentPopGestureRecognizer {
            return originalContentDelegate
        }
        #endif
        return originalEdgeDelegate
    }

    private func isContentPopGesture(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            return gestureRecognizer === navigation?.interactiveContentPopGestureRecognizer
        }
        #endif
        return false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldReceive touch: UITouch
    ) -> Bool {
        guard let navigation else { return false }
        guard let probe = activeProbe() else {
            if let delegate = fallbackDelegate(for: gestureRecognizer),
               let result = delegate.gestureRecognizer?(gestureRecognizer, shouldReceive: touch) {
                return result
            }
            return navigation.viewControllers.count > 1
        }

        guard navigation.viewControllers.count > 1,
              navigation.transitionCoordinator == nil,
              probe.isEnabled else {
            return false
        }

        if let window = navigation.view.window {
            let point = touch.location(in: window)
            if probe.shouldExclude(pointInWindow: point, windowBounds: window.bounds) {
                return false
            }
        }

        if isContentPopGesture(gestureRecognizer) {
            var view = touch.view
            while let current = view {
                if current is UIControl
                    || current is UITextField
                    || current is UITextView {
                    return false
                }
                view = current.superview
            }
        }

        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let navigation else { return false }
        guard let probe = activeProbe() else {
            if let delegate = fallbackDelegate(for: gestureRecognizer),
               let result = delegate.gestureRecognizerShouldBegin?(gestureRecognizer) {
                return result
            }
            return navigation.viewControllers.count > 1
        }

        guard navigation.viewControllers.count > 1,
              navigation.transitionCoordinator == nil,
              probe.isEnabled else {
            return false
        }

        if let window = navigation.view.window {
            let point = gestureRecognizer.location(in: window)
            if probe.shouldExclude(pointInWindow: point, windowBounds: window.bounds) {
                return false
            }
        }

        if isContentPopGesture(gestureRecognizer),
           let pan = gestureRecognizer as? UIPanGestureRecognizer {
            let velocity = pan.velocity(in: gestureRecognizer.view)
            if velocity.x <= 0 || abs(velocity.y) >= abs(velocity.x) {
                return false
            }
        } else if let pan = gestureRecognizer as? UIPanGestureRecognizer {
            let velocity = pan.velocity(in: gestureRecognizer.view)
            if velocity.x < 0 {
                return false
            }
        }

        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard let navigation else { return false }
        guard let probe = activeProbe() else {
            if let delegate = fallbackDelegate(for: gestureRecognizer),
               let result = delegate.gestureRecognizer?(
                   gestureRecognizer,
                   shouldBeRequiredToFailBy: otherGestureRecognizer
               ) {
                return result
            }
            return false
        }
        guard probe.isEnabled else { return false }

        if gestureRecognizer === navigation.interactivePopGestureRecognizer {
            return otherGestureRecognizer is UIPanGestureRecognizer
        }

        if isContentPopGesture(gestureRecognizer),
           let scrollView = otherGestureRecognizer.view as? UIScrollView {
            let scrollsHorizontally = scrollView.alwaysBounceHorizontal
                || scrollView.contentSize.width > scrollView.bounds.width + 1
            return !scrollsHorizontally
        }

        return false
    }
}
