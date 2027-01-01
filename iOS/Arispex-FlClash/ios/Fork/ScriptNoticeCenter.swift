import UIKit
import UserNotifications

/// The app's side of what `ScriptNotice` in the extension posts.
final class ScriptNoticeCenter: NSObject, UNUserNotificationCenterDelegate {
  @MainActor static let shared = ScriptNoticeCenter()

  @MainActor
  func ask(then done: @escaping @MainActor () -> Void) {
    Task {
      _ = try? await UNUserNotificationCenter.current().requestAuthorization(
        options: [.alert, .sound])
      done()
    }
  }

  /// The app shows a banner of its own while it is open.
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
    let link = response.notification.request.content.userInfo["url"] as? String
    if let url = link.flatMap(URL.init(string:)),
      ["http", "https"].contains(url.scheme?.lowercased())
    {
      UIApplication.shared.open(url)
    }
    completionHandler()
  }
}
