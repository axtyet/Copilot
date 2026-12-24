import Foundation
#if canImport(UIKit)
import UIKit

struct SourceBrowserOptions: Sendable {
    static var commentSheet: SourceBrowserOptions {
        var options = SourceBrowserOptions()
        options.heightPercentage = 0.92
        options.isCustom = true
        return options
    }
    var heightPercentage: CGFloat = 0.85
    var widthPercentage: CGFloat = 1
    var maxWidth: CGFloat = 0
    var cornerRadius: CGFloat = 20
    var isHideable = true
    var dismissOnTouchOutside = true
    var initialScale: CGFloat?
    var userAgent: String?
    var isCustom = false

    init(json: String = "") {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        // Only layout/presentation keys switch to the custom sheet. Web-page
        // configuration such as userAgent must keep the default presentation
        // (system pageSheet / commentSheet) unchanged.
        let layoutKeys: Set<String> = [
            "heightPercentage", "setHalfExpandedRatio", "widthPercentage",
            "maxWidth", "expandedCornersRadius", "isHideable",
            "dismissOnTouchOutside", "webViewInitialScale"
        ]
        isCustom = object.keys.contains { layoutKeys.contains($0) }
        func number(_ key: String) -> CGFloat? {
            if let value = object[key] as? NSNumber { return CGFloat(value.doubleValue) }
            if let value = object[key] as? String, let number = Double(value) { return CGFloat(number) }
            return nil
        }
        func flag(_ key: String, default fallback: Bool) -> Bool {
            if let value = object[key] as? NSNumber { return value.boolValue }
            if let value = object[key] as? String { return ["true", "1"].contains(value.lowercased()) }
            return fallback
        }
        heightPercentage = min(1, max(0.2, number("heightPercentage") ?? number("setHalfExpandedRatio") ?? heightPercentage))
        widthPercentage = min(1, max(0.2, number("widthPercentage") ?? widthPercentage))
        maxWidth = max(0, number("maxWidth") ?? 0)
        cornerRadius = min(60, max(0, number("expandedCornersRadius") ?? cornerRadius))
        isHideable = flag("isHideable", default: true)
        dismissOnTouchOutside = flag("dismissOnTouchOutside", default: true)
        if let scale = number("webViewInitialScale"), scale > 0 { initialScale = min(5, max(0.25, scale / 100)) }
        if let ua = (object["userAgent"] as? String) ?? (object["ua"] as? String),
           !ua.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            userAgent = ua
        }
        // A single resolved height matches skipCollapsed=true. A non-hideable
        // dialog has no dismissal gesture regardless of its Android state.
    }
}

final class SourceBrowserTransition: NSObject, UIViewControllerTransitioningDelegate {
    let options: SourceBrowserOptions
    let requestDismiss: () -> Void
    init(options: SourceBrowserOptions, requestDismiss: @escaping () -> Void) {
        self.options = options; self.requestDismiss = requestDismiss
    }
    func presentationController(forPresented presented: UIViewController, presenting: UIViewController?, source: UIViewController) -> UIPresentationController? {
        SourceBrowserPresentationController(presentedViewController: presented, presenting: presenting,
            options: options, requestDismiss: requestDismiss)
    }
    func animationController(forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        SourceBrowserAnimator(presenting: true)
    }
    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        SourceBrowserAnimator(presenting: false)
    }
}

private final class SourceBrowserPresentationController: UIPresentationController {
    private let options: SourceBrowserOptions
    private let requestDismiss: () -> Void
    private let dimmingView = UIView()
    init(presentedViewController: UIViewController, presenting: UIViewController?, options: SourceBrowserOptions, requestDismiss: @escaping () -> Void) {
        self.options = options; self.requestDismiss = requestDismiss
        super.init(presentedViewController: presentedViewController, presenting: presenting)
        dimmingView.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        dimmingView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(outsideTapped)))
    }
    override var frameOfPresentedViewInContainerView: CGRect {
        guard let containerView else { return .zero }
        let bounds = containerView.bounds
        let width = min(bounds.width * options.widthPercentage, options.maxWidth > 0 ? options.maxWidth : bounds.width)
        let height = bounds.height * options.heightPercentage
        return CGRect(x: bounds.midX - width / 2, y: bounds.maxY - height, width: width, height: height)
    }
    override func presentationTransitionWillBegin() {
        guard let containerView else { return }
        dimmingView.frame = containerView.bounds
        dimmingView.alpha = 0
        containerView.insertSubview(dimmingView, at: 0)
        if options.isHideable, let navigation = presentedViewController as? UINavigationController {
            navigation.navigationBar.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(headerDragged(_:))))
        }
        presentedViewController.transitionCoordinator?.animate(alongsideTransition: { _ in self.dimmingView.alpha = 1 })
    }
    override func dismissalTransitionWillBegin() {
        presentedViewController.transitionCoordinator?.animate(alongsideTransition: { _ in self.dimmingView.alpha = 0 })
    }
    override func containerViewWillLayoutSubviews() {
        dimmingView.frame = containerView?.bounds ?? .zero
        presentedView?.frame = frameOfPresentedViewInContainerView
        presentedView?.layer.cornerRadius = options.cornerRadius
        presentedView?.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        presentedView?.clipsToBounds = true
    }
    @objc private func headerDragged(_ gesture: UIPanGestureRecognizer) {
        guard options.isHideable, let presentedView else { return }
        let distance = max(0, gesture.translation(in: containerView).y)
        switch gesture.state {
        case .changed:
            presentedView.transform = CGAffineTransform(translationX: 0, y: distance)
        case .ended:
            if distance > 80 || gesture.velocity(in: containerView).y > 800 {
                requestDismiss()
            } else {
                UIView.animate(withDuration: 0.2) { presentedView.transform = .identity }
            }
        case .cancelled, .failed:
            UIView.animate(withDuration: 0.2) { presentedView.transform = .identity }
        default: break
        }
    }
    @objc private func outsideTapped() {
        if options.isHideable && options.dismissOnTouchOutside { requestDismiss() }
    }
}

private final class SourceBrowserAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    let presenting: Bool
    init(presenting: Bool) { self.presenting = presenting }
    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval { 0.25 }
    func animateTransition(using context: UIViewControllerContextTransitioning) {
        let key: UITransitionContextViewControllerKey = presenting ? .to : .from
        guard let controller = context.viewController(forKey: key), let view = controller.view else {
            context.completeTransition(false); return
        }
        if presenting {
            context.containerView.addSubview(view)
            view.frame = context.finalFrame(for: controller)
            view.transform = CGAffineTransform(translationX: 0, y: context.containerView.bounds.height - view.frame.minY)
        }
        UIView.animate(withDuration: transitionDuration(using: context), animations: {
            view.transform = self.presenting ? .identity : CGAffineTransform(translationX: 0, y: context.containerView.bounds.height - view.frame.minY)
        }, completion: { _ in context.completeTransition(!context.transitionWasCancelled) })
    }
}
#endif
