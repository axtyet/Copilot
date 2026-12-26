import SwiftUI
import UIKit

private struct KazumiWindowStyleModifier: ViewModifier {
    let mode: KazumiThemeMode

    func body(content: Content) -> some View {
        content
            .background {
                KazumiWindowStyleSync(style: mode.uiStyle)
                    .frame(width: 0, height: 0)
            }
    }
}

extension View {
    func kazumiWindowStyle(_ mode: KazumiThemeMode) -> some View {
        modifier(KazumiWindowStyleModifier(mode: mode))
    }
}

private extension KazumiThemeMode {
    var uiStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
}

private struct KazumiWindowStyleSync: UIViewControllerRepresentable {
    let style: UIUserInterfaceStyle

    func makeUIViewController(context: Context) -> Controller {
        Controller(style: style)
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.apply(style)
    }

    final class Controller: UIViewController {
        private var style: UIUserInterfaceStyle

        init(style: UIUserInterfaceStyle) {
            self.style = style
            super.init(nibName: nil, bundle: nil)
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            apply(style)
        }

        override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                guard let self else { return }
                self.apply(self.style)
            }
        }

        func apply(_ style: UIUserInterfaceStyle) {
            self.style = style
            for scene in UIApplication.shared.connectedScenes {
                guard let windowScene = scene as? UIWindowScene else { continue }
                for window in windowScene.windows {
                    window.overrideUserInterfaceStyle = style
                }
            }
        }
    }
}
