import CryptoKit
import Foundation
import UserNotifications

/// What a script says, as a system notification with the permission the app was given.
struct ScriptNotice: Decodable, Sendable {
  static let linkKey = "url"

  let script: String?
  let title: String?
  let subtitle: String?
  let body: String?
  let url: String?

  func post() {
    let parts = [title ?? "", subtitle ?? "", body ?? ""]
    guard parts.contains(where: { !$0.isEmpty }) else {
      return
    }
    let script = script ?? ""
    let content = UNMutableNotificationContent()
    content.title = parts[0].isEmpty ? script : parts[0]
    content.subtitle = parts[1]
    content.body = parts[2]
    content.sound = .default
    content.threadIdentifier = script
    content.userInfo = [Self.linkKey: url ?? ""]
    // The same words again replace the notification that has them.
    let words = SHA256.hash(data: Data(([script] + parts).joined(separator: "\0").utf8))
    let id = words.map { String(format: "%02x", $0) }.joined()
    let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(request)
  }
}
