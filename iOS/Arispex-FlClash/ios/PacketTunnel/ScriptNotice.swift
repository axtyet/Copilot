import CryptoKit
import Foundation
import UserNotifications

/// Posts what a script says as a system notification, with the permission the app was given.
enum ScriptNotice {
    static func post(_ event: [String: Any]) {
        guard event["type"] as? String == "scriptNotification" else { return }
        let text = { (key: String) in event[key] as? String ?? "" }
        let parts = [text("title"), text("subtitle"), text("body")]
        guard parts.contains(where: { !$0.isEmpty }) else { return }
        let content = UNMutableNotificationContent()
        content.title = parts[0].isEmpty ? text("script") : parts[0]
        content.subtitle = parts[1]
        content.body = parts[2]
        content.sound = .default
        content.threadIdentifier = text("script")
        content.userInfo = [Shared.noticeURL: text("url")]
        let words = SHA256.hash(data: Data(([text("script")] + parts).joined(separator: "\0").utf8))
        let id = words.map { String(format: "%02x", $0) }.joined()
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}
