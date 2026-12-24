//
//  BookshelfUpdateNotificationService.swift
//  mtsk
//
//  追更提醒 PR1：书架批量检查目录（手动下拉或后台任务）发现新章时，按书各发一条本地通知。
//  只在设置里「更新提醒」打开时才会被调用——调用方负责判断开关，这里不读 UserDefaults，
//  纯逻辑（标题/正文/深链）单独拆成静态方法，方便单测不依赖系统通知权限。
//
//  点击通知复用 RootView 已有的 `mtsk://reader?bookID=...&source=...` 深链路由，
//  不新增一套跳转逻辑；书架封面上的「N 章未读」角标已经是现成基础设施（BookshelfItemViewData.
//  unreadChapterCount），通知只是在后台/下拉时把同一个发现结果多推一步到系统通知中心。
//

import Foundation
import UIKit
import UserNotifications

@MainActor
final class BookshelfUpdateNotificationService: NSObject {
    static let shared = BookshelfUpdateNotificationService()

    private override init() { super.init() }

    func installDelegate() {
        UNUserNotificationCenter.current().delegate = self
    }

    func requestAuthorizationIfNeeded() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// 一本书发现新章时调用。同一本书的上一条提醒会被系统替换掉，不会在通知中心堆积多条。
    func notifyNewChapters(bookID: String, sourceID: String, title: String, newChapters: Int, latestChapterTitle: String?) {
        guard newChapters > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = Self.titleText(bookTitle: title, newChapters: newChapters)
        content.body = Self.bodyText(latestChapterTitle: latestChapterTitle)
        content.sound = .default
        content.userInfo = ["bookID": bookID, "sourceID": sourceID]
        let request = UNNotificationRequest(identifier: Self.identifier(bookID: bookID), content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    nonisolated static func identifier(bookID: String) -> String { "bookshelf.update.\(bookID)" }

    nonisolated static func titleText(bookTitle: String, newChapters: Int) -> String {
        String(localized: "《\(bookTitle)》更新 \(newChapters) 章")
    }

    nonisolated static func bodyText(latestChapterTitle: String?) -> String {
        let trimmed = latestChapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? String(localized: "点击查看最新章节") : String(localized: "最新：\(trimmed)")
    }

    /// 复用 RootView 已有的 mtsk://reader 路由，点通知不用再写一套跳转。
    /// 纯函数、不碰任何实例状态：标 `nonisolated`，这样通知回调（系统在后台线程调用的
    /// nonisolated 委托方法）可以在进 `Task { @MainActor in }` 之前就先同步算出 URL。
    nonisolated static func deepLinkURL(bookID: String, sourceID: String) -> URL? {
        var components = URLComponents()
        components.scheme = "mtsk"
        components.host = "reader"
        components.queryItems = [
            URLQueryItem(name: "bookID", value: bookID),
            URLQueryItem(name: "source", value: sourceID)
        ]
        return components.url
    }
}

extension BookshelfUpdateNotificationService: UNUserNotificationCenterDelegate {
    /// 前台也显示：追更提醒是用户主动打开的功能，不因为 App 在前台就吞掉通知。
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        if let bookID = userInfo["bookID"] as? String,
           let sourceID = userInfo["sourceID"] as? String,
           let url = Self.deepLinkURL(bookID: bookID, sourceID: sourceID) {
            Task { @MainActor in
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }
        }
        completionHandler()
    }
}
