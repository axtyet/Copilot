import UIKit

/// Lets the app finish what it has begun as the user leaves it.
@MainActor
enum BackgroundTime {
    private static let length: TimeInterval = 20
    private static var task = UIBackgroundTaskIdentifier.invalid

    static func take() {
        end()
        let taken = UIApplication.shared.beginBackgroundTask { MainActor.assumeIsolated { end() } }
        task = taken
        DispatchQueue.main.asyncAfter(deadline: .now() + length) { if task == taken { end() } }
    }

    private static func end() {
        if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        task = .invalid
    }
}
