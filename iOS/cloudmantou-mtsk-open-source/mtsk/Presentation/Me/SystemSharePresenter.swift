import SwiftUI
import UIKit

/// Presents in the window that owns the invoking page, never in another scene.
@MainActor
final class SystemSharePresenter: NSObject, ObservableObject, UIAdaptivePresentationControllerDelegate {
    enum Result { case dismissed, unavailable }

    @Published private(set) var isBusy = false
    private(set) var failureReason: String?
    weak var sourceController: UIViewController?
    private var activityController: UIActivityViewController?
    private var completion: ((Result) -> Void)?

    func present(items: [Any], completion: @escaping (Result) -> Void) {
        guard !isBusy else { return }
        isBusy = true
        failureReason = nil
        self.completion = completion
        Task { @MainActor [self] in
            // SwiftUI's onDismiss can precede the final UIKit transition cleanup.
            // Wait for the original window only; never stack on an unrelated modal.
            for _ in 0..<20 {
                guard let source = sourceController,
                      let window = source.viewIfLoaded?.window,
                      window.windowScene?.activationState == .foregroundActive else {
                    failureReason = "source=\(sourceController != nil), window=\(sourceController?.viewIfLoaded?.window != nil), scene=\(sourceController?.viewIfLoaded?.window?.windowScene?.activationState.rawValue ?? -1)"
                    finish(.unavailable)
                    return
                }
                var host = source
                while let parent = host.parent { host = parent }
                failureReason = "host=\(type(of: host)), modal=\(host.presentedViewController.map { String(describing: type(of: $0)) } ?? "none"), dismissing=\(host.isBeingDismissed), presenting=\(host.isBeingPresented), transition=\(host.transitionCoordinator != nil)"
                if Self.isReady(host) {
                    let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
                    if host.traitCollection.userInterfaceIdiom == .pad,
                       let popover = activity.popoverPresentationController {
                        popover.sourceView = host.view
                        popover.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.midY, width: 1, height: 1)
                        popover.permittedArrowDirections = []
                    }
                    activity.completionWithItemsHandler = { [weak self, weak activity] _, _, _, _ in
                        Task { @MainActor in
                            // The activity callback may precede the dismissal animation.
                            // Keep the duplicate-tap guard until UIKit releases the modal.
                            guard let activity else { return }
                            await self?.finishAfterDismissal(of: activity)
                        }
                    }
                    activityController = activity
                    host.present(activity, animated: true)
                    activity.presentationController?.delegate = self
                    // UIKit can defer native activity presentation to a later run loop.
                    // Do not interpret a nil presentingViewController immediately as failure.
                    // The first share in a process loads the share extensions: on a fresh
                    // simulator that took over 1 s, so slow devices get a 5 s window.
                    for _ in 0..<Self.presentationPollAttempts {
                        guard activity === activityController else { return }
                        if activity.presentingViewController != nil || activity.viewIfLoaded?.window != nil {
                            activity.presentationController?.delegate = self
                            failureReason = nil
                            return
                        }
                        try? await Task.sleep(nanoseconds: 50_000_000)
                    }
                    failureReason = "UIKit rejected presentation"
                    finish(.unavailable)
                    return
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            finish(.unavailable)
        }
    }

    /// 50 ms polls while waiting for the activity sheet to appear (5 s in all).
    static let presentationPollAttempts = 100

    static func isReady(_ controller: UIViewController) -> Bool {
        controller.presentedViewController == nil
            && !controller.isBeingDismissed
            && !controller.isBeingPresented
            && controller.transitionCoordinator == nil
    }

    private func finishAfterDismissal(of activity: UIActivityViewController) async {
        // A chosen activity can keep its controller alive while it completes.
        // Retain the guard until dismissal, without delaying the main thread.
        while activity === activityController, activity.presentingViewController != nil {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard activity === activityController else { return }
        finish(.dismissed)
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard presentationController.presentedViewController === activityController else { return }
        finish(.dismissed)
    }

    private func finish(_ result: Result) {
        guard isBusy else { return }
        let callback = completion
        completion = nil
        activityController = nil
        isBusy = false
        callback?(result)
    }
}

/// Only locates the hosting window; the activity controller is presented natively.
struct SystemShareAnchor: UIViewControllerRepresentable {
    let presenter: SystemSharePresenter

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.isUserInteractionEnabled = false
        presenter.sourceController = controller
        return controller
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        presenter.sourceController = controller
    }
}
