import UIKit

@MainActor
enum PlayerHaptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)

    static func tap() {
        light.prepare()
        light.impactOccurred()
    }

    static func bump() {
        medium.prepare()
        medium.impactOccurred()
    }
}
