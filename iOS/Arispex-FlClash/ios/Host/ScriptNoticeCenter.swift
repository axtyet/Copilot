import UIKit
import UserNotifications

/// The app's side of what `ScriptNotice` posts.
final class ScriptNoticeCenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ScriptNoticeCenter()

    func ask() async throws {
        _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(.list)
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let link = response.notification.request.content.userInfo[Shared.noticeURL] as? String
        if let url = link.flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme?.lowercased()) {
            UIApplication.shared.open(url)
        }
        completionHandler()
    }
}
