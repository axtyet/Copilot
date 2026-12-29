import BackgroundTasks
import Foundation
import UserNotifications

/// Updates the subscriptions that are due while Linker is not open, when iOS
/// gives it a moment, and notifies about one that keeps failing, runs low
/// or is about to end. What is due and what is news is decided in Linker
/// (internal/daemon/phonenotes.go).
enum SubscriptionRefresh {
    /// Also in Info.plist, BGTaskSchedulerPermittedIdentifiers.
    static let task = "dev.linker.ios.subscriptions"

    /// iOS picks the time, often much later than this.
    private static let every: TimeInterval = 6 * 60 * 60
    /// iOS gives about 30 seconds.
    private static let seconds = 20

    /// A notification to show; a newer one about the same subject takes its
    /// place.
    struct Note: Decodable, Equatable {
        var subject: String
        var title: String
        var body: String
    }

    /// Asks iOS for the next time. Asking again replaces the last request.
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: task)
        request.earliestBeginDate = Date(timeIntervalSinceNow: every)
        // Fails in the simulator, and with Background App Refresh turned
        // off: the app then updates when it is open, as before.
        try? BGTaskScheduler.shared.submit(request)
    }

    static func run() async {
        schedule()
        let tell = await allowed()
        let notes = await Task.detached { () -> [Note] in
            guard let client = try? LinkerClient.shared() else { return [] }
            return parse(client.backgroundUpdate(languages: Locale.preferredLanguages, tell: tell, seconds: seconds))
        }.value
        for n in notes {
            let content = UNMutableNotificationContent()
            content.title = n.title
            content.body = n.body
            content.sound = .default
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "sub:" + n.subject, content: content, trigger: nil))
        }
    }

    static func parse(_ json: String) -> [Note] {
        (try? JSONDecoder().decode([Note].self, from: Data(json.utf8))) ?? []
    }

    // MARK: Permission

    static func status() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    static func allowed() async -> Bool {
        switch await status() {
        case .authorized, .provisional, .ephemeral: return true
        default: return false
        }
    }

    /// Asks the first time; false when the person said no, now or before.
    static func ask() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }
}

/// A tap on a notification opens Settings, where the subscriptions are.
final class NotificationTaps: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationTaps()

    /// Set once the app shows; a tap that opened the app waits for it.
    @MainActor var onTap: (() -> Void)? {
        didSet {
            guard waiting, let onTap else { return }
            waiting = false
            onTap()
        }
    }
    @MainActor private var waiting = false

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run {
            if let onTap { onTap() } else { waiting = true }
        }
    }
}
