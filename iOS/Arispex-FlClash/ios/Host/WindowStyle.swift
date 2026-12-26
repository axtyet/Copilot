import UIKit

/// A window's style reaches what the system presents over it: pickers and web pages.
@MainActor
enum WindowStyle {
    /// `mode` is the name of a Dart `ThemeMode`.
    static func set(_ mode: String?) {
        let style: UIUserInterfaceStyle = switch mode {
        case "light": .light
        case "dark": .dark
        default: .unspecified
        }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.overrideUserInterfaceStyle = style }
        }
    }
}
