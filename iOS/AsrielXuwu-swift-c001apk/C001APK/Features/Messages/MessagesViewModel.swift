import CoolapkKit
import Foundation
import Observation
import SwiftUI

public enum MessagesSegment: String, CaseIterable, Identifiable, Sendable {
    case all = "全部通知"
    case chat = "私信"
    case atComment = "@评论"
    case atMe = "@动态"
    case likes = "赞"
    case follow = "粉丝"

    public var id: String { rawValue }

    var notificationEndpointType: String {
        switch self {
        case .all: return "list"
        case .chat: return ""
        case .atComment: return "atCommentMeList"
        case .atMe: return "atMeList"
        case .likes: return "feedLikeList"
        case .follow: return "contactsFollowList"
        }
    }
}

@MainActor
@Observable
public final class MessagesViewModel {
    public var segment: MessagesSegment = .all
    public private(set) var threads: [MessageThread] = []
    public private(set) var notificationsBySegment: [MessagesSegment: [NotificationItem]] = [:]
    public private(set) var loadingSegments: Set<MessagesSegment> = []
    public private(set) var loadedSegments: Set<MessagesSegment> = []
    public private(set) var loadingMoreSegments: Set<MessagesSegment> = []
    public private(set) var hasMoreBySegment: [MessagesSegment: Bool] = [:]
    public private(set) var errorBySegment: [MessagesSegment: String] = [:]

    private var pageBySegment: [MessagesSegment: Int] = [:]
    private var firstItemBySegment: [MessagesSegment: String] = [:]
    private var lastItemBySegment: [MessagesSegment: String] = [:]
    private var sessionMarker = -1
    private var recentSegmentOrder: [MessagesSegment] = []
    private let maxCachedSegments = 4
    private var activeTasks: [MessagesSegment: Task<Void, Never>] = [:]
    private var fetchTokensBySegment: [MessagesSegment: UUID] = [:]
    private var didRefreshBadgeThisVisit = false

    public init() {}

    private func touchSegment(_ targetSegment: MessagesSegment) {
        recentSegmentOrder.removeAll { $0 == targetSegment }
        recentSegmentOrder.append(targetSegment)
        while recentSegmentOrder.count > maxCachedSegments {
            let evicted = recentSegmentOrder.removeFirst()
            guard evicted != targetSegment else { continue }
            evictSegment(evicted)
        }
    }

    private func evictSegment(_ seg: MessagesSegment) {
        activeTasks[seg]?.cancel()
        activeTasks.removeValue(forKey: seg)
        loadingSegments.remove(seg)
        loadingMoreSegments.remove(seg)
        loadedSegments.remove(seg)
        if seg == .chat {
            threads.removeAll(keepingCapacity: false)
        } else {
            notificationsBySegment.removeValue(forKey: seg)
        }
        pageBySegment.removeValue(forKey: seg)
        firstItemBySegment.removeValue(forKey: seg)
        lastItemBySegment.removeValue(forKey: seg)
        hasMoreBySegment.removeValue(forKey: seg)
        errorBySegment.removeValue(forKey: seg)
    }

    public func handleMemoryWarning() {
        for seg in MessagesSegment.allCases where seg != segment {
            evictSegment(seg)
        }
        recentSegmentOrder = [segment]
    }

    public func syncSessionIfNeeded(appState: AppState) {
        if sessionMarker != appState.sessionVersion {
            sessionMarker = appState.sessionVersion
            activeTasks.values.forEach { $0.cancel() }
            activeTasks.removeAll()
            fetchTokensBySegment.removeAll()
            threads = []
            notificationsBySegment.removeAll()
            loadingSegments.removeAll()
            loadedSegments.removeAll()
            loadingMoreSegments.removeAll()
            hasMoreBySegment.removeAll()
            errorBySegment.removeAll()
            pageBySegment.removeAll()
            firstItemBySegment.removeAll()
            lastItemBySegment.removeAll()
            recentSegmentOrder.removeAll()
            didRefreshBadgeThisVisit = false
        }
    }

    public func unreadCount(for targetSegment: MessagesSegment, appState: AppState) -> Int {
        _ = appState.readStateRevision
        switch targetSegment {
        case .all:
            return appState.badge.notification + appState.badge.commentMe
        case .chat:
            return appState.badge.message
        case .atComment:
            return appState.badge.atCommentMe
        case .atMe:
            return appState.badge.atMe
        case .likes:
            return appState.badge.feedLike
        case .follow:
            return appState.badge.contactsFollow
        }
    }

    public func totalUnreadCount(appState: AppState) -> Int {
        MessagesSegment.allCases.reduce(0) { $0 + unreadCount(for: $1, appState: appState) }
    }

    public func markCurrentSegmentAllRead(appState: AppState) {
        let items = notificationsBySegment[segment] ?? []
        appState.markSegmentRead(
            endpointType: segment.notificationEndpointType,
            threads: threads,
            notifications: items
        )
        appState.showToast("已将「\(segment.rawValue)」标为已读")
    }

    public func markAllSegmentsRead(appState: AppState) {
        var mapped: [String: [NotificationItem]] = [:]
        for (seg, list) in notificationsBySegment {
            mapped[seg.rawValue] = list
        }
        appState.markAllMessagesAndNotificationsRead(
            threads: threads,
            notificationsBySegment: mapped
        )
        appState.showToast("已将全部消息标为已读")
    }

    public func loadInitial(segment targetSegment: MessagesSegment, appState: AppState, force: Bool = false) async {
        syncSessionIfNeeded(appState: appState)
        touchSegment(targetSegment)
        guard appState.accounts.isLoggedIn else {
            threads = []
            notificationsBySegment.removeAll()
            return
        }
        if !force {
            if targetSegment == .chat, loadedSegments.contains(.chat) { return }
            if targetSegment != .chat, loadedSegments.contains(targetSegment), notificationsBySegment[targetSegment] != nil { return }
        }
        activeTasks[targetSegment]?.cancel()
        let token = UUID()
        fetchTokensBySegment[targetSegment] = token
        pageBySegment[targetSegment] = 1
        firstItemBySegment[targetSegment] = nil
        lastItemBySegment[targetSegment] = nil
        hasMoreBySegment[targetSegment] = true
        errorBySegment[targetSegment] = nil
        loadingSegments.insert(targetSegment)

        let shouldSyncBadge = force || !didRefreshBadgeThisVisit
        let task = Task { @MainActor in
            await fetch(
                segment: targetSegment,
                page: 1,
                append: false,
                appState: appState,
                syncBadgeConcurrently: shouldSyncBadge
            )
        }
        activeTasks[targetSegment] = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor in
                task.cancel()
            }
        }
        guard fetchTokensBySegment[targetSegment] == token else { return }
        activeTasks.removeValue(forKey: targetSegment)
        loadingSegments.remove(targetSegment)
        guard !Task.isCancelled, !task.isCancelled else { return }
        if errorBySegment[targetSegment] == nil {
            if shouldSyncBadge {
                didRefreshBadgeThisVisit = true
            }
            loadedSegments.insert(targetSegment)
        } else if notificationsBySegment[targetSegment] != nil || (targetSegment == .chat && !threads.isEmpty) {
            loadedSegments.insert(targetSegment)
        }
    }

    public func loadMore(segment targetSegment: MessagesSegment, appState: AppState) async {
        guard !loadingSegments.contains(targetSegment),
              !loadingMoreSegments.contains(targetSegment),
              hasMoreBySegment[targetSegment] != false,
              appState.accounts.isLoggedIn else { return }
        loadingMoreSegments.insert(targetSegment)
        defer { loadingMoreSegments.remove(targetSegment) }
        let nextPage = (pageBySegment[targetSegment] ?? 1) + 1
        await fetch(segment: targetSegment, page: nextPage, append: true, appState: appState)
    }

    public func deleteThread(_ thread: MessageThread, appState: AppState) async {
        do {
            try await API.deleteMessageThread(ukey: thread.ukey)
            withAnimation(.snappy(duration: 0.22)) {
                threads.removeAll { $0.id == thread.id }
            }
            appState.showToast("已删除会话")
        } catch {
            _ = await appState.handleAPIError(error)
        }
    }

    private func fetch(
        segment targetSegment: MessagesSegment,
        page: Int,
        append: Bool,
        appState: AppState,
        syncBadgeConcurrently: Bool = false
    ) async {
        let expectedSession = appState.sessionVersion
        async let badgeSync: Void = {
            if syncBadgeConcurrently {
                await appState.refreshBadgeOnly()
            }
        }()
        do {
            if targetSegment == .chat {
                let items = try await API.messageThreads(
                    page: page,
                    firstItem: append ? firstItemBySegment[targetSegment] : nil,
                    lastItem: append ? lastItemBySegment[targetSegment] : nil
                )
                _ = await badgeSync
                guard expectedSession == appState.sessionVersion, !Task.isCancelled else { return }
                if !append, let firstID = items.first?.id, !firstID.isEmpty {
                    firstItemBySegment[targetSegment] = firstID
                }
                if let lastID = items.last?.id, !lastID.isEmpty {
                    lastItemBySegment[targetSegment] = lastID
                }
                if append {
                    var seen = Set(threads.map(\.id))
                    let unique = items.filter { seen.insert($0.id).inserted }
                    threads.append(contentsOf: unique)
                    hasMoreBySegment[targetSegment] = !unique.isEmpty
                    preheatThreadMedia(unique, from: -1)
                } else {
                    withAnimation(.smooth(duration: 0.24)) {
                        threads = items
                    }
                    hasMoreBySegment[targetSegment] = !items.isEmpty
                    preheatThreadMedia(items, from: -1)
                }
                pageBySegment[targetSegment] = page
            } else {
                let items = try await API.notifications(
                    type: targetSegment.notificationEndpointType,
                    page: page,
                    lastItem: append ? lastItemBySegment[targetSegment] : nil
                )
                _ = await badgeSync
                guard expectedSession == appState.sessionVersion, !Task.isCancelled else { return }
                if !append, let firstID = items.first?.rawEntityID, !firstID.isEmpty {
                    firstItemBySegment[targetSegment] = firstID
                }
                if let lastID = items.last?.rawEntityID, !lastID.isEmpty {
                    lastItemBySegment[targetSegment] = lastID
                }
                for item in items {
                    if let initialFeed = item.initialFeed {
                        appState.cacheFeedDetail(initialFeed, verified: false)
                    }
                }
                appState.reconcileFetchedNotifications(
                    items,
                    endpointType: targetSegment.notificationEndpointType,
                    append: append
                )
                if append {
                    let current = notificationsBySegment[targetSegment] ?? []
                    var seen = Set(current.map(\.id))
                    let unique = items.filter { seen.insert($0.id).inserted }
                    notificationsBySegment[targetSegment] = current + unique
                    hasMoreBySegment[targetSegment] = !unique.isEmpty
                    preheatNotificationMedia(unique, from: -1)
                } else {
                    withAnimation(.smooth(duration: 0.24)) {
                        notificationsBySegment[targetSegment] = items
                    }
                    hasMoreBySegment[targetSegment] = !items.isEmpty
                    preheatNotificationMedia(items, from: -1)
                }
                pageBySegment[targetSegment] = page
            }
        } catch {
            _ = await badgeSync
            guard expectedSession == appState.sessionVersion, !Task.isCancelled else { return }
            let retried = await appState.handleAPIError(error)
            if retried && !append {
                await fetch(segment: targetSegment, page: page, append: false, appState: appState, syncBadgeConcurrently: false)
                return
            }
            if !append { errorBySegment[targetSegment] = error.localizedDescription }
        }
    }

    public func preheatNotificationMedia(_ items: [NotificationItem], from index: Int) {
        let start = max(0, index + 1)
        let upper = min(items.count, start + 8)
        guard start < upper else { return }
        var urls: [String] = []
        for item in items[start..<upper] {
            if !item.avatar.isEmpty { urls.append(item.avatar) }
            if !item.extraPic.isEmpty { urls.append(item.extraPic) }
        }
        guard !urls.isEmpty else { return }
        Task(priority: .background) {
            await ImagePipeline.shared.preheat(urls: urls, maxPixelSize: 240)
        }
    }

    public func preheatThreadMedia(_ threads: [MessageThread], from index: Int) {
        let start = max(0, index + 1)
        let upper = min(threads.count, start + 8)
        guard start < upper else { return }
        let urls = threads[start..<upper].map(\.avatar).filter { !$0.isEmpty }
        guard !urls.isEmpty else { return }
        Task(priority: .background) {
            await ImagePipeline.shared.preheat(urls: urls, maxPixelSize: 240)
        }
    }
}
