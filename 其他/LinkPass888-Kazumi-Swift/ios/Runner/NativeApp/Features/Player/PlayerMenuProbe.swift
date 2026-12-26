import SwiftUI
import UIKit

@MainActor
enum SystemMenuProbe {
    static var isPresented: Bool {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows where hasMenu(in: window) {
                return true
            }
        }
        return false
    }


    private static func hasMenu(in window: UIWindow) -> Bool {
        if isMenuView(window) { return true }
        if let root = window.rootViewController, isMenuView(root.view) { return true }
        for subview in window.subviews where isMenuView(subview) { return true }
        return false
    }

    private static func isMenuView(_ view: UIView) -> Bool {
        if String(describing: type(of: view)).contains("ContextMenu") { return true }
        for subview in view.subviews where isMenuView(subview) { return true }
        return false
    }
}
