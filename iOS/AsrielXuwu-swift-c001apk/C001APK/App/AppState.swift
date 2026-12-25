import CoolapkKit
import Foundation
import Observation
import SwiftUI
import UIKit

public struct CaptchaSessionRequest: Identifiable, Sendable {
    public let id = UUID()
    public let challenge: CaptchaChallenge
}

@MainActor
@Observable
public final class AppState {
    public let accounts = AccountStore()
    public let settings = SettingsStore()
    public let localFollow = LocalFollowStore()
    public let blacklist = BlacklistStore()
    public let contentFilter = ContentFilterService()
    public let historyAndFav = HistoryAndFavStore()

    public var selectedTab: RootTab = .home
    public var homeNavigationPath: [AppRoute] = []
    public var partitionNavigationPath: [AppRoute] = []
    public var followNavigationPath: [AppRoute] = []
    public var swipeNavigationPath: [AppRoute] = []
    public var profileNavigationPath: [AppRoute] = []
    public var searchNavigationPath: [AppRoute] = []

    /// Incremented whenever the active account changes so views/tasks reset cleanly.
    public private(set) var sessionVersion: Int = 0
    public private(set) var isSessionBootstrapped = false
    public var badge = NotificationBadge()
    public var currentUserProfile: UserProfile?

    /// Persistent & session read/unread state tracking for notifications and private message threads.
    public private(set) var readStateRevision: Int = 0
    @ObservationIgnored private var readNotificationIDs: Set<String> = []
    @ObservationIgnored private var readNotificationOrder: [String] = []
    @ObservationIgnored private var unreadOverrideNotificationIDs: Set<String> = []
    @ObservationIgnored private var unreadOverrideBucketByID: [String: String] = [:]
    @ObservationIgnored private var inferredUnreadByBucket: [String: [String]] = [:] {
        didSet { rebuildInferredUnreadIDSet() }
    }
    @ObservationIgnored private var inferredUnreadIDSet: Set<String> = []
    @ObservationIgnored private var readThreadTimestamps: [String: TimeInterval] = [:]
    @ObservationIgnored private var unreadOverrideThreadIDs: Set<String> = []
    @ObservationIgnored private var lastServerBadge = NotificationBadge()
    @ObservationIgnored private var locallyReadByBucket: [String: Int] = [:]

    public var toastMessage: String?
    private var toastTask: Task<Void, Never>?

    public var showLoginSheet = false
    public var showWebLoginSheet = false
    public var showOnboarding = false
    public var composeMode: ComposeMode?
    public var mediaViewer: MediaViewerPresentation?
    public var videoPlayer: VideoPlayerPresentation?
    public var activeCaptchaRequest: CaptchaSessionRequest?
    private var captchaContinuations: [CheckedContinuation<String?, Never>] = []

    public var searchQuery: String = ""
    public var pendingSearchQuery: String?
    public var homeDoubleTapTrigger: Int = 0
    public var followDoubleTapTrigger: Int = 0
    public var swipeDoubleTapTrigger: Int = 0
    public var feedRefreshTrigger: Int = 0
    public var deletedFeedIDs: Set<String> = []
    public var pageTabSelections: [String: String] = [:] {
        didSet {
            if pageTabSelections.count > 120 {
                let overflow = pageTabSelections.count - 80
                for key in pageTabSelections.keys.prefix(overflow) {
                    pageTabSelections.removeValue(forKey: key)
                }
            }
        }
    }
    public var homeSelectedTab: HomeTabType = .feed
    public var homeSelectedDisplayTabID: String?
    @ObservationIgnored public var didSyncServerTabsThisLaunch = false
    public var favoritePickerFeed: FeedItem?

    /// Session-scoped entity caches so navigating across screens pre-fills titles, avatars, and metadata on frame 0.
    @ObservationIgnored private var cachedFeedDetails: [String: FeedItem] = [:]
    @ObservationIgnored private var cachedFeedOrder: [String] = []
    @ObservationIgnored public private(set) var verifiedDetailIDs: Set<String> = []
    @ObservationIgnored private var cachedUserProfiles: [String: UserProfile] = [:]
    @ObservationIgnored private var cachedTopics: [String: TopicItem] = [:]
    @ObservationIgnored private var cachedProducts: [String: ProductItem] = [:]
    @ObservationIgnored private var cachedApps: [String: AppItem] = [:]
    @ObservationIgnored private var cachedCollections: [String: CollectionItem] = [:]
    @ObservationIgnored private var cachedDyhs: [String: DyhItem] = [:]
    @ObservationIgnored private var knownFollowedEntityKeys: Set<String> = []
    @ObservationIgnored private var modalPushStack: [(id: UUID, handler: (AppRoute) -> Void)] = []
    public private(set) var hiddenTabBarSeed: String?
    public private(set) var hiddenTabBarTab: RootTab?

    @ObservationIgnored private var lastCheckedPasteboardChangeCount: Int = -1
    @ObservationIgnored private var lastHandledClipboardLinkKey: String = UserDefaults.standard.string(forKey: "c001apk.lastHandledClipboardLinkKey.v1") ?? ""

    private static let readNotificationsDefaultsPrefix = "c001apk.readNotifications.v2"
    private static let unreadNotificationsDefaultsPrefix = "c001apk.unreadNotifications.v2"
    private static let unreadBucketsDefaultsPrefix = "c001apk.unreadBuckets.v2"
    private static let inferredUnreadDefaultsPrefix = "c001apk.inferredUnread.v2"
    private static let readThreadsDefaultsPrefix = "c001apk.readThreads.v2"
    private static let unreadThreadsDefaultsPrefix = "c001apk.unreadThreads.v2"
    private static let lastServerBadgeDefaultsPrefix = "c001apk.lastServerBadge.v2"
    private static let locallyReadDefaultsPrefix = "c001apk.locallyRead.v2"
    private static let lastClipboardKeyDefaultsKey = "c001apk.lastHandledClipboardLinkKey.v1"

    private static let maxPersistedReadIDs = 500
    private static let maxPersistedUnreadOverrideIDs = 200
    private static let allNotificationBucketKeys = [
        "notification", "commentMe", "atCommentMe", "atMe", "feedLike", "contactsFollow"
    ]
    private static let allBadgeBucketKeys = [
        "notification", "commentMe", "atCommentMe", "atMe", "feedLike", "contactsFollow", "message"
    ]

    public init() {
        self.showOnboarding = !settings.onboardingCompleted
        loadPersistedReadState()
    }

    // MARK: - Cross-Screen Entity Caching

    public func cachedFeedDetail(id: String) -> FeedItem? {
        cachedFeedDetails[id]
    }

    public func cacheFeedDetail(_ feed: FeedItem, verified: Bool) {
        let id = feed.effectiveFeedID
        guard !id.isEmpty else { return }
        if cachedFeedDetails[id] == nil {
            cachedFeedOrder.append(id)
            if cachedFeedOrder.count > 120 {
                let dropCount = cachedFeedOrder.count - 80
                for evicted in cachedFeedOrder.prefix(dropCount) {
                    cachedFeedDetails.removeValue(forKey: evicted)
                    verifiedDetailIDs.remove(evicted)
                }
                cachedFeedOrder.removeFirst(dropCount)
            }
        }
        cachedFeedDetails[id] = feed
        if verified {
            verifiedDetailIDs.insert(id)
        }
    }

    public func invalidateFeedDetailCache(id: String) {
        guard !id.isEmpty else { return }
        cachedFeedDetails.removeValue(forKey: id)
        cachedFeedOrder.removeAll { $0 == id }
        verifiedDetailIDs.remove(id)
    }

    public func markFeedDeleted(id: String) {
        guard !id.isEmpty else { return }
        deletedFeedIDs.insert(id)
        invalidateFeedDetailCache(id: id)
        feedRefreshTrigger += 1
    }

    public func cachedUserProfile(uid: String) -> UserProfile? {
        let clean = (uid.removingPercentEncoding ?? uid).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        if let direct = cachedUserProfiles[clean] {
            return direct
        }
        if let current = currentUserProfile, (current.id == clean || current.username == clean) {
            return current
        }
        return cachedUserProfiles.values.first { $0.username == clean }
    }

    public func cacheUserProfile(_ profile: UserProfile) {
        if cachedUserProfiles.count > 80 {
            cachedUserProfiles.removeAll(keepingCapacity: true)
        }
        if !profile.id.isEmpty {
            cachedUserProfiles[profile.id] = profile
        }
        if !profile.username.isEmpty {
            cachedUserProfiles[profile.username] = profile
        }
    }

    public func purgeTransientCaches() {
        if cachedFeedOrder.count > 24 {
            let dropCount = cachedFeedOrder.count - 24
            for evicted in cachedFeedOrder.prefix(dropCount) {
                cachedFeedDetails.removeValue(forKey: evicted)
                verifiedDetailIDs.remove(evicted)
            }
            cachedFeedOrder.removeFirst(dropCount)
        }
        cachedUserProfiles.removeAll()
        cachedTopics.removeAll()
        cachedProducts.removeAll()
        cachedApps.removeAll()
        cachedCollections.removeAll()
        cachedDyhs.removeAll()
    }

    public func markEntityFollowed(kind: String, keys: [String], isFollowed: Bool) {
        for raw in keys {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let k = "\(kind):\(trimmed.lowercased())"
            if isFollowed {
                knownFollowedEntityKeys.insert(k)
            } else {
                knownFollowedEntityKeys.remove(k)
            }
        }
    }

    public func isEntityKnownFollowed(kind: String, keys: [String]) -> Bool {
        for raw in keys {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if knownFollowedEntityKeys.contains("\(kind):\(trimmed.lowercased())") {
                return true
            }
        }
        return false
    }

    public func cachedTopicDetail(tag: String) -> TopicItem? {
        let clean = TopicItem.cleanTitle(tag)
        if var found = cachedTopics[clean] ?? cachedTopics[tag] {
            if !found.isFollowed && isEntityKnownFollowed(kind: "topic", keys: [found.id, clean, found.title, tag]) {
                found.isFollowed = true
            }
            return found
        }
        return nil
    }

    public func cacheTopicDetail(_ topic: TopicItem, forTag tag: String? = nil, explicitFollowChange: Bool = false) {
        if cachedTopics.count > 80 { cachedTopics.removeAll(keepingCapacity: true) }
        let clean = TopicItem.cleanTitle(topic.title)
        let tagClean = tag.map(TopicItem.cleanTitle) ?? ""
        let keys = [topic.id, clean, topic.title, tagClean].filter { !$0.isEmpty }
        var resolved = topic
        if topic.isFollowed {
            markEntityFollowed(kind: "topic", keys: keys, isFollowed: true)
        } else if explicitFollowChange {
            markEntityFollowed(kind: "topic", keys: keys, isFollowed: false)
        } else if isEntityKnownFollowed(kind: "topic", keys: keys)
            || cachedTopics[clean]?.isFollowed == true
            || (!tagClean.isEmpty && cachedTopics[tagClean]?.isFollowed == true) {
            resolved.isFollowed = true
        }
        if !clean.isEmpty {
            cachedTopics[clean] = resolved
        }
        if !tagClean.isEmpty {
            cachedTopics[tagClean] = resolved
        }
        if !resolved.id.isEmpty {
            cachedTopics[resolved.id] = resolved
        }
    }

    public func cachedProductDetail(id: String) -> ProductItem? {
        if var found = cachedProducts[id] {
            if !found.isFollowed && isEntityKnownFollowed(kind: "product", keys: [id, found.id, found.title]) {
                found.isFollowed = true
            }
            return found
        }
        return nil
    }

    public func cacheProductDetail(_ product: ProductItem, explicitFollowChange: Bool = false) {
        if cachedProducts.count > 80 { cachedProducts.removeAll(keepingCapacity: true) }
        guard !product.id.isEmpty else { return }
        let keys = [product.id, product.title].filter { !$0.isEmpty }
        var resolved = product
        if product.isFollowed {
            markEntityFollowed(kind: "product", keys: keys, isFollowed: true)
        } else if explicitFollowChange {
            markEntityFollowed(kind: "product", keys: keys, isFollowed: false)
        } else if isEntityKnownFollowed(kind: "product", keys: keys)
            || cachedProducts[product.id]?.isFollowed == true {
            resolved.isFollowed = true
        }
        cachedProducts[resolved.id] = resolved
    }

    public func cachedAppDetail(id: String) -> AppItem? {
        if var found = cachedApps[id] {
            if !found.isFollowed && isEntityKnownFollowed(kind: "app", keys: [id, found.id, found.packageName, found.title]) {
                found.isFollowed = true
            }
            return found
        }
        return nil
    }

    public func cacheAppDetail(_ app: AppItem, explicitFollowChange: Bool = false) {
        if cachedApps.count > 80 { cachedApps.removeAll(keepingCapacity: true) }
        let keys = [app.id, app.packageName, app.title].filter { !$0.isEmpty }
        guard !keys.isEmpty else { return }
        var resolved = app
        if app.isFollowed {
            markEntityFollowed(kind: "app", keys: keys, isFollowed: true)
        } else if explicitFollowChange {
            markEntityFollowed(kind: "app", keys: keys, isFollowed: false)
        } else if isEntityKnownFollowed(kind: "app", keys: keys)
            || (!app.id.isEmpty && cachedApps[app.id]?.isFollowed == true)
            || (!app.packageName.isEmpty && cachedApps[app.packageName]?.isFollowed == true) {
            resolved.isFollowed = true
        }
        if !resolved.id.isEmpty {
            cachedApps[resolved.id] = resolved
        }
        if !resolved.packageName.isEmpty {
            cachedApps[resolved.packageName] = resolved
        }
    }

    public func cachedCollectionDetail(id: String) -> CollectionItem? {
        if var found = cachedCollections[id] {
            if !found.isFollowed && isEntityKnownFollowed(kind: "collection", keys: [id, found.id, found.title]) {
                found.isFollowed = true
            }
            return found
        }
        return nil
    }

    public func cacheCollectionDetail(_ collection: CollectionItem, explicitFollowChange: Bool = false) {
        if cachedCollections.count > 80 { cachedCollections.removeAll(keepingCapacity: true) }
        guard !collection.id.isEmpty else { return }
        let keys = [collection.id, collection.title].filter { !$0.isEmpty }
        var resolved = collection
        if resolved.logo.isEmpty {
            if let existingLogo = cachedCollections[collection.id]?.logo, !existingLogo.isEmpty {
                resolved.logo = existingLogo
            } else if let cachedCloudLogo = historyAndFav.cachedCloudCollections.first(where: { $0.id == collection.id })?.logo, !cachedCloudLogo.isEmpty {
                resolved.logo = cachedCloudLogo
            }
        }
        if collection.isFollowed {
            markEntityFollowed(kind: "collection", keys: keys, isFollowed: true)
        } else if explicitFollowChange {
            markEntityFollowed(kind: "collection", keys: keys, isFollowed: false)
        } else if isEntityKnownFollowed(kind: "collection", keys: keys)
            || cachedCollections[collection.id]?.isFollowed == true {
            resolved.isFollowed = true
        }
        cachedCollections[resolved.id] = resolved
    }

    public func cachedDyhDetail(id: String) -> DyhItem? {
        if var found = cachedDyhs[id] {
            if !found.isFollowed && isEntityKnownFollowed(kind: "dyh", keys: [id, found.id, found.title]) {
                found.isFollowed = true
            }
            return found
        }
        return nil
    }

    public func cacheDyhDetail(_ dyh: DyhItem, explicitFollowChange: Bool = false) {
        if cachedDyhs.count > 80 { cachedDyhs.removeAll(keepingCapacity: true) }
        guard !dyh.id.isEmpty else { return }
        let keys = [dyh.id, dyh.title].filter { !$0.isEmpty }
        var resolved = dyh
        if dyh.isFollowed {
            markEntityFollowed(kind: "dyh", keys: keys, isFollowed: true)
        } else if explicitFollowChange {
            markEntityFollowed(kind: "dyh", keys: keys, isFollowed: false)
        } else if isEntityKnownFollowed(kind: "dyh", keys: keys)
            || cachedDyhs[dyh.id]?.isFollowed == true {
            resolved.isFollowed = true
        }
        cachedDyhs[resolved.id] = resolved
    }

    // MARK: - Message & Notification Read / Unread State

    private func currentReadStorageUID() -> String {
        let uid = accounts.activeAccount?.uid.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return uid.isEmpty ? "guest" : uid
    }

    private func scopedKey(_ prefix: String, uid: String) -> String {
        "\(prefix).\(uid)"
    }

    private func resetInMemoryReadState() {
        readNotificationIDs.removeAll()
        readNotificationOrder.removeAll()
        unreadOverrideNotificationIDs.removeAll()
        unreadOverrideBucketByID.removeAll()
        inferredUnreadByBucket.removeAll()
        readThreadTimestamps.removeAll()
        unreadOverrideThreadIDs.removeAll()
        lastServerBadge = NotificationBadge()
        locallyReadByBucket.removeAll()
    }

    private func loadPersistedReadState() {
        resetInMemoryReadState()
        let defaults = UserDefaults.standard
        let uid = currentReadStorageUID()

        if let arr = defaults.stringArray(forKey: scopedKey(Self.readNotificationsDefaultsPrefix, uid: uid)) {
            let trimmed = Array(arr.suffix(Self.maxPersistedReadIDs))
            readNotificationOrder = trimmed
            readNotificationIDs = Set(trimmed)
        }
        if let arr = defaults.stringArray(forKey: scopedKey(Self.unreadNotificationsDefaultsPrefix, uid: uid)) {
            unreadOverrideNotificationIDs = Set(arr.suffix(Self.maxPersistedUnreadOverrideIDs))
        }
        if let dict = defaults.dictionary(forKey: scopedKey(Self.unreadBucketsDefaultsPrefix, uid: uid)) as? [String: String] {
            unreadOverrideBucketByID = dict.filter { unreadOverrideNotificationIDs.contains($0.key) }
        }
        if let dict = defaults.dictionary(forKey: scopedKey(Self.inferredUnreadDefaultsPrefix, uid: uid)) as? [String: [String]] {
            var filtered: [String: [String]] = [:]
            for (bucket, ids) in dict {
                let clean = ids.filter { !readNotificationIDs.contains($0) }
                if !clean.isEmpty {
                    filtered[bucket] = Array(clean.prefix(200))
                }
            }
            inferredUnreadByBucket = filtered
        }
        if let dict = defaults.dictionary(forKey: scopedKey(Self.readThreadsDefaultsPrefix, uid: uid)) as? [String: TimeInterval] {
            readThreadTimestamps = dict
        }
        if let arr = defaults.stringArray(forKey: scopedKey(Self.unreadThreadsDefaultsPrefix, uid: uid)) {
            unreadOverrideThreadIDs = Set(arr.suffix(Self.maxPersistedUnreadOverrideIDs))
        }
        if let serverDict = defaults.dictionary(forKey: scopedKey(Self.lastServerBadgeDefaultsPrefix, uid: uid)) as? [String: Int] {
            var restored = NotificationBadge()
            for bucket in Self.allBadgeBucketKeys {
                if let count = serverDict[bucket], count > 0 {
                    setCount(count, in: &restored, bucket: bucket)
                }
            }
            lastServerBadge = restored
        }
        if let localDict = defaults.dictionary(forKey: scopedKey(Self.locallyReadDefaultsPrefix, uid: uid)) as? [String: Int] {
            locallyReadByBucket = localDict.filter { $0.value > 0 }
        }
        recomputeEffectiveBadge()
    }

    private func persistReadState() {
        let defaults = UserDefaults.standard
        let uid = currentReadStorageUID()

        if readNotificationOrder.count > Self.maxPersistedReadIDs {
            readNotificationOrder = Array(readNotificationOrder.suffix(Self.maxPersistedReadIDs))
            readNotificationIDs = Set(readNotificationOrder)
        }
        defaults.set(readNotificationOrder, forKey: scopedKey(Self.readNotificationsDefaultsPrefix, uid: uid))

        let trimmedOverrides = Array(unreadOverrideNotificationIDs.prefix(Self.maxPersistedUnreadOverrideIDs))
        if trimmedOverrides.count != unreadOverrideNotificationIDs.count {
            unreadOverrideNotificationIDs = Set(trimmedOverrides)
            unreadOverrideBucketByID = unreadOverrideBucketByID.filter { unreadOverrideNotificationIDs.contains($0.key) }
        }
        defaults.set(trimmedOverrides, forKey: scopedKey(Self.unreadNotificationsDefaultsPrefix, uid: uid))
        defaults.set(unreadOverrideBucketByID, forKey: scopedKey(Self.unreadBucketsDefaultsPrefix, uid: uid))
        defaults.set(inferredUnreadByBucket, forKey: scopedKey(Self.inferredUnreadDefaultsPrefix, uid: uid))
        defaults.set(readThreadTimestamps, forKey: scopedKey(Self.readThreadsDefaultsPrefix, uid: uid))
        defaults.set(Array(unreadOverrideThreadIDs.prefix(Self.maxPersistedUnreadOverrideIDs)), forKey: scopedKey(Self.unreadThreadsDefaultsPrefix, uid: uid))

        var serverDict: [String: Int] = [:]
        for bucket in Self.allBadgeBucketKeys {
            let val = rawCount(in: lastServerBadge, bucket: bucket)
            if val > 0 { serverDict[bucket] = val }
        }
        defaults.set(serverDict, forKey: scopedKey(Self.lastServerBadgeDefaultsPrefix, uid: uid))
        defaults.set(locallyReadByBucket.filter { $0.value > 0 }, forKey: scopedKey(Self.locallyReadDefaultsPrefix, uid: uid))
    }

    private func recordReadNotificationID(_ id: String) {
        guard !id.isEmpty else { return }
        if readNotificationIDs.insert(id).inserted {
            readNotificationOrder.append(id)
            if readNotificationOrder.count > Self.maxPersistedReadIDs {
                let overflow = readNotificationOrder.count - Self.maxPersistedReadIDs
                for removed in readNotificationOrder.prefix(overflow) {
                    readNotificationIDs.remove(removed)
                }
                readNotificationOrder.removeFirst(overflow)
            }
        }
    }

    private func rawCount(in target: NotificationBadge, bucket: String) -> Int {
        switch bucket {
        case "notification": return max(0, target.notification)
        case "commentMe": return max(0, target.commentMe)
        case "atCommentMe": return max(0, target.atCommentMe)
        case "atMe": return max(0, target.atMe)
        case "feedLike": return max(0, target.feedLike)
        case "contactsFollow": return max(0, target.contactsFollow)
        case "message": return max(0, target.message)
        default: return 0
        }
    }

    private func setCount(_ value: Int, in target: inout NotificationBadge, bucket: String) {
        let clamped = max(0, value)
        switch bucket {
        case "notification": target.notification = clamped
        case "commentMe": target.commentMe = clamped
        case "atCommentMe": target.atCommentMe = clamped
        case "atMe": target.atMe = clamped
        case "feedLike": target.feedLike = clamped
        case "contactsFollow": target.contactsFollow = clamped
        case "message": target.message = clamped
        default: break
        }
    }

    private func effectiveServerUnreadCount(for bucket: String) -> Int {
        let server = rawCount(in: lastServerBadge, bucket: bucket)
        let local = min(server, max(0, locallyReadByBucket[bucket] ?? 0))
        return max(0, server - local)
    }

    private func manualExtraUnreadCount(for bucket: String) -> Int {
        unreadOverrideBucketByID.reduce(0) { count, entry in
            (entry.value == bucket && unreadOverrideNotificationIDs.contains(entry.key)) ? count + 1 : count
        }
    }

    private func recomputeEffectiveBadge() {
        var next = NotificationBadge()
        for bucket in Self.allNotificationBucketKeys {
            let count = effectiveServerUnreadCount(for: bucket) + manualExtraUnreadCount(for: bucket)
            setCount(count, in: &next, bucket: bucket)
        }
        var msgCount = effectiveServerUnreadCount(for: "message")
        if !unreadOverrideThreadIDs.isEmpty {
            msgCount = max(msgCount, unreadOverrideThreadIDs.count)
        }
        next.message = msgCount
        badge = next
    }

    private func applyServerBadge(_ incoming: NotificationBadge) {
        for bucket in Self.allBadgeBucketKeys {
            let previousServer = rawCount(in: lastServerBadge, bucket: bucket)
            let currentServer = rawCount(in: incoming, bucket: bucket)
            let prevLocal = max(0, locallyReadByBucket[bucket] ?? 0)
            let serverDecrease = max(0, previousServer - currentServer)
            let nextLocal = min(currentServer, max(0, prevLocal - serverDecrease))
            if nextLocal > 0 {
                locallyReadByBucket[bucket] = nextLocal
            } else {
                locallyReadByBucket.removeValue(forKey: bucket)
            }
            if currentServer == 0 {
                inferredUnreadByBucket.removeValue(forKey: bucket)
            }
        }
        lastServerBadge = incoming
        recomputeEffectiveBadge()
        readStateRevision &+= 1
        persistReadState()
    }

    private func removeFromAllInferred(_ itemID: String) {
        for bucket in Array(inferredUnreadByBucket.keys) {
            if var list = inferredUnreadByBucket[bucket], let idx = list.firstIndex(of: itemID) {
                list.remove(at: idx)
                if list.isEmpty {
                    inferredUnreadByBucket.removeValue(forKey: bucket)
                } else {
                    inferredUnreadByBucket[bucket] = list
                }
            }
        }
    }

    private func rebuildInferredUnreadIDSet() {
        var next = Set<String>()
        for ids in inferredUnreadByBucket.values {
            next.formUnion(ids)
        }
        inferredUnreadIDSet = next
    }

    private func bucketKey(forEndpointType endpointType: String) -> String? {
        switch endpointType {
        case "": return "message"
        case "atCommentMeList", "atCommentMe": return "atCommentMe"
        case "atMeList", "atMe": return "atMe"
        case "feedLikeList", "feedLike": return "feedLike"
        case "contactsFollowList", "contactsFollow": return "contactsFollow"
        case "notification": return "notification"
        case "commentMeList", "commentMe": return "commentMe"
        default: return nil
        }
    }

    private func resolvedTargetBucket(for item: NotificationItem, segmentEndpoint: String, preferPositive: Bool = true) -> String {
        if let direct = bucketKey(forEndpointType: segmentEndpoint), !direct.isEmpty, segmentEndpoint != "list" {
            return direct
        }
        let itemBucket = item.badgeCategoryKey
        if ["atCommentMe", "atMe", "feedLike", "contactsFollow"].contains(itemBucket) {
            if !preferPositive
                || effectiveServerUnreadCount(for: itemBucket) > 0
                || (inferredUnreadByBucket[itemBucket]?.contains(item.id) == true) {
                return itemBucket
            }
        }
        if itemBucket == "notification" {
            if !preferPositive
                || effectiveServerUnreadCount(for: "notification") > 0
                || (inferredUnreadByBucket["notification"]?.contains(item.id) == true) {
                return "notification"
            }
            if effectiveServerUnreadCount(for: "commentMe") > 0 {
                return "commentMe"
            }
            return "notification"
        }
        if !preferPositive
            || effectiveServerUnreadCount(for: "commentMe") > 0
            || (inferredUnreadByBucket["commentMe"]?.contains(item.id) == true) {
            return "commentMe"
        }
        if effectiveServerUnreadCount(for: "notification") > 0
            || (inferredUnreadByBucket["notification"]?.contains(item.id) == true) {
            return "notification"
        }
        return itemBucket.isEmpty ? "commentMe" : itemBucket
    }

    public func isNotificationRead(_ item: NotificationItem) -> Bool {
        _ = readStateRevision
        if unreadOverrideNotificationIDs.contains(item.id) {
            return false
        }
        if readNotificationIDs.contains(item.id) {
            return true
        }
        if inferredUnreadIDSet.contains(item.id) {
            return false
        }
        return true
    }

    public func reconcileFetchedNotifications(_ items: [NotificationItem], endpointType: String, append: Bool = false) {
        guard !endpointType.isEmpty else { return }

        if endpointType == "list" {
            let generalTarget = effectiveServerUnreadCount(for: "notification") + effectiveServerUnreadCount(for: "commentMe")
            if !append {
                if generalTarget == 0 {
                    inferredUnreadByBucket.removeValue(forKey: "notification")
                    inferredUnreadByBucket.removeValue(forKey: "commentMe")
                } else {
                    let generalItems = items.filter { $0.badgeCategoryKey == "notification" || $0.badgeCategoryKey == "commentMe" }
                    let existingIDs = Set((inferredUnreadByBucket["notification"] ?? []) + (inferredUnreadByBucket["commentMe"] ?? []))
                    let selected = selectUnreadIDs(
                        from: generalItems,
                        targetCount: generalTarget,
                        existingIDs: existingIDs,
                        appendTo: []
                    )
                    var nIDs: [String] = []
                    var cIDs: [String] = []
                    let itemMap = Dictionary(uniqueKeysWithValues: generalItems.map { ($0.id, $0) })
                    for id in selected {
                        if itemMap[id]?.badgeCategoryKey == "notification" {
                            nIDs.append(id)
                        } else {
                            cIDs.append(id)
                        }
                    }
                    inferredUnreadByBucket["notification"] = nIDs.isEmpty ? nil : nIDs
                    inferredUnreadByBucket["commentMe"] = cIDs.isEmpty ? nil : cIDs
                }
            } else if generalTarget > 0 {
                let generalItems = items.filter { $0.badgeCategoryKey == "notification" || $0.badgeCategoryKey == "commentMe" }
                let existingOrdered = (inferredUnreadByBucket["notification"] ?? []) + (inferredUnreadByBucket["commentMe"] ?? [])
                if existingOrdered.count < generalTarget {
                    let nextIDs = selectUnreadIDs(
                        from: generalItems,
                        targetCount: generalTarget,
                        existingIDs: Set(existingOrdered),
                        appendTo: existingOrdered
                    )
                    let itemMap = Dictionary(uniqueKeysWithValues: generalItems.map { ($0.id, $0) })
                    var nIDs = inferredUnreadByBucket["notification"] ?? []
                    var cIDs = inferredUnreadByBucket["commentMe"] ?? []
                    for id in nextIDs where !existingOrdered.contains(id) {
                        if itemMap[id]?.badgeCategoryKey == "notification" {
                            nIDs.append(id)
                        } else {
                            cIDs.append(id)
                        }
                    }
                    inferredUnreadByBucket["notification"] = nIDs.isEmpty ? nil : nIDs
                    inferredUnreadByBucket["commentMe"] = cIDs.isEmpty ? nil : cIDs
                }
            }

            for subBucket in ["atCommentMe", "atMe", "feedLike", "contactsFollow"] {
                let subTarget = effectiveServerUnreadCount(for: subBucket)
                if subTarget == 0 {
                    inferredUnreadByBucket.removeValue(forKey: subBucket)
                } else if !append && (inferredUnreadByBucket[subBucket]?.isEmpty ?? true) {
                    let subItems = items.filter { $0.badgeCategoryKey == subBucket }
                    if !subItems.isEmpty {
                        let selected = selectUnreadIDs(
                            from: subItems,
                            targetCount: subTarget,
                            existingIDs: [],
                            appendTo: []
                        )
                        if !selected.isEmpty {
                            inferredUnreadByBucket[subBucket] = selected
                        }
                    }
                }
            }
        } else if let bucket = bucketKey(forEndpointType: endpointType) {
            let target = effectiveServerUnreadCount(for: bucket)
            if !append {
                if target == 0 {
                    inferredUnreadByBucket.removeValue(forKey: bucket)
                } else {
                    let existingIDs = Set(inferredUnreadByBucket[bucket] ?? [])
                    let selected = selectUnreadIDs(
                        from: items,
                        targetCount: target,
                        existingIDs: existingIDs,
                        appendTo: []
                    )
                    inferredUnreadByBucket[bucket] = selected.isEmpty ? nil : selected
                }
            } else if target > 0 {
                let existingOrdered = inferredUnreadByBucket[bucket] ?? []
                if existingOrdered.count < target {
                    let selected = selectUnreadIDs(
                        from: items,
                        targetCount: target,
                        existingIDs: Set(existingOrdered),
                        appendTo: existingOrdered
                    )
                    inferredUnreadByBucket[bucket] = selected.isEmpty ? nil : selected
                }
            }
        }

        recomputeEffectiveBadge()
        readStateRevision &+= 1
        persistReadState()
    }

    private func selectUnreadIDs(
        from items: [NotificationItem],
        targetCount: Int,
        existingIDs: Set<String>,
        appendTo baseIDs: [String]
    ) -> [String] {
        guard targetCount > 0 else { return [] }
        var result = baseIDs
        var chosen = Set(baseIDs)
        let eligible = items.filter { !readNotificationIDs.contains($0.id) && !unreadOverrideNotificationIDs.contains($0.id) }

        for item in eligible where chosen.count < targetCount && existingIDs.contains(item.id) {
            if chosen.insert(item.id).inserted {
                result.append(item.id)
            }
        }
        for item in eligible where chosen.count < targetCount && item.hasExplicitUnreadFlag {
            if chosen.insert(item.id).inserted {
                result.append(item.id)
            }
        }
        for item in eligible where chosen.count < targetCount {
            if chosen.insert(item.id).inserted {
                result.append(item.id)
            }
        }
        return result
    }

    public func setNotificationRead(_ item: NotificationItem, isRead: Bool, endpointType: String = "") {
        if isRead {
            let wasUnread = !isNotificationRead(item)
            let wasManualOverride = unreadOverrideNotificationIDs.remove(item.id) != nil
            unreadOverrideBucketByID.removeValue(forKey: item.id)
            removeFromAllInferred(item.id)
            recordReadNotificationID(item.id)
            if wasUnread && !wasManualOverride {
                let bucket = resolvedTargetBucket(for: item, segmentEndpoint: endpointType, preferPositive: true)
                let serverCount = rawCount(in: lastServerBadge, bucket: bucket)
                let currentLocal = max(0, locallyReadByBucket[bucket] ?? 0)
                if currentLocal < serverCount {
                    locallyReadByBucket[bucket] = currentLocal + 1
                }
            }
        } else {
            let wasRead = isNotificationRead(item)
            readNotificationIDs.remove(item.id)
            readNotificationOrder.removeAll { $0 == item.id }
            if wasRead {
                let bucket = resolvedTargetBucket(for: item, segmentEndpoint: endpointType, preferPositive: false)
                let currentLocal = max(0, locallyReadByBucket[bucket] ?? 0)
                if currentLocal > 0 {
                    // Reclaim one locally-read credit so server - local restores +1 cleanly.
                    if currentLocal == 1 {
                        locallyReadByBucket.removeValue(forKey: bucket)
                    } else {
                        locallyReadByBucket[bucket] = currentLocal - 1
                    }
                    var list = inferredUnreadByBucket[bucket] ?? []
                    if !list.contains(item.id) {
                        list.insert(item.id, at: 0)
                        inferredUnreadByBucket[bucket] = list
                    }
                } else {
                    unreadOverrideNotificationIDs.insert(item.id)
                    unreadOverrideBucketByID[item.id] = bucket
                }
            }
        }
        recomputeEffectiveBadge()
        readStateRevision &+= 1
        persistReadState()
    }

    public func effectiveThreadUnreadCount(_ thread: MessageThread) -> Int {
        _ = readStateRevision
        let keys = [thread.id, thread.ukey, thread.uid].filter { !$0.isEmpty }
        if keys.contains(where: { unreadOverrideThreadIDs.contains($0) }) {
            return max(1, thread.unreadNum)
        }
        let threadTime = thread.dateline?.timeIntervalSince1970 ?? 0
        for key in keys {
            if let readAt = readThreadTimestamps[key], readAt >= threadTime {
                return 0
            }
        }
        return max(0, thread.unreadNum)
    }

    public func isThreadRead(_ thread: MessageThread) -> Bool {
        effectiveThreadUnreadCount(thread) == 0
    }

    public func setThreadRead(_ thread: MessageThread, isRead: Bool) {
        let prevUnread = effectiveThreadUnreadCount(thread)
        let keys = [thread.id, thread.ukey, thread.uid].filter { !$0.isEmpty }
        if isRead {
            let stamp = max(Date().timeIntervalSince1970, (thread.dateline?.timeIntervalSince1970 ?? 0) + 1)
            let hadManualOverride = keys.contains(where: { unreadOverrideThreadIDs.contains($0) })
            for key in keys {
                unreadOverrideThreadIDs.remove(key)
                readThreadTimestamps[key] = stamp
            }
            if prevUnread > 0 && !hadManualOverride {
                let serverMsg = lastServerBadge.message
                let currentLocal = max(0, locallyReadByBucket["message"] ?? 0)
                locallyReadByBucket["message"] = min(serverMsg, currentLocal + prevUnread)
            }
            Task { await API.markMessageThreadRead(ukey: thread.ukey) }
        } else {
            for key in keys {
                readThreadTimestamps.removeValue(forKey: key)
                unreadOverrideThreadIDs.insert(key)
            }
        }
        recomputeEffectiveBadge()
        readStateRevision &+= 1
        persistReadState()
    }

    public func markThreadReadByUkey(ukey: String, uid: String) {
        let keys = [ukey, uid].filter { !$0.isEmpty }
        guard !keys.isEmpty else { return }
        let stamp = Date().timeIntervalSince1970 + 1
        let hadOverride = keys.contains(where: { unreadOverrideThreadIDs.contains($0) })
        for key in keys {
            unreadOverrideThreadIDs.remove(key)
            readThreadTimestamps[key] = stamp
        }
        if !hadOverride && (badge.message > 0) {
            let serverMsg = lastServerBadge.message
            let currentLocal = max(0, locallyReadByBucket["message"] ?? 0)
            if currentLocal < serverMsg {
                locallyReadByBucket["message"] = currentLocal + 1
            }
        }
        recomputeEffectiveBadge()
        readStateRevision &+= 1
        persistReadState()
        Task { await API.markMessageThreadRead(ukey: ukey) }
    }

    public func markSegmentRead(
        endpointType: String,
        threads: [MessageThread],
        notifications: [NotificationItem]
    ) {
        if endpointType.isEmpty {
            let now = Date().timeIntervalSince1970 + 1
            for thread in threads {
                for key in [thread.id, thread.ukey, thread.uid] where !key.isEmpty {
                    unreadOverrideThreadIDs.remove(key)
                    readThreadTimestamps[key] = max(now, (thread.dateline?.timeIntervalSince1970 ?? 0) + 1)
                }
                if thread.unreadNum > 0 {
                    Task { await API.markMessageThreadRead(ukey: thread.ukey) }
                }
            }
            unreadOverrideThreadIDs.removeAll()
            locallyReadByBucket["message"] = lastServerBadge.message
        } else {
            let targetBuckets: [String] = endpointType == "list"
                ? ["notification", "commentMe"]
                : (bucketKey(forEndpointType: endpointType).map { [$0] } ?? [])
            for item in notifications {
                unreadOverrideNotificationIDs.remove(item.id)
                unreadOverrideBucketByID.removeValue(forKey: item.id)
                removeFromAllInferred(item.id)
                recordReadNotificationID(item.id)
            }
            for bucket in targetBuckets {
                inferredUnreadByBucket.removeValue(forKey: bucket)
                locallyReadByBucket[bucket] = rawCount(in: lastServerBadge, bucket: bucket)
                let matchingOverrides = unreadOverrideBucketByID.filter { $0.value == bucket }.map(\.key)
                for oid in matchingOverrides {
                    unreadOverrideNotificationIDs.remove(oid)
                    unreadOverrideBucketByID.removeValue(forKey: oid)
                }
            }
            Task { await API.clearNotificationCount(type: endpointType) }
        }
        recomputeEffectiveBadge()
        readStateRevision &+= 1
        persistReadState()
    }

    public func markAllMessagesAndNotificationsRead(
        threads: [MessageThread],
        notificationsBySegment: [String: [NotificationItem]]
    ) {
        let now = Date().timeIntervalSince1970 + 1
        for thread in threads {
            for key in [thread.id, thread.ukey, thread.uid] where !key.isEmpty {
                unreadOverrideThreadIDs.remove(key)
                readThreadTimestamps[key] = max(now, (thread.dateline?.timeIntervalSince1970 ?? 0) + 1)
            }
            if thread.unreadNum > 0 {
                Task { await API.markMessageThreadRead(ukey: thread.ukey) }
            }
        }
        unreadOverrideThreadIDs.removeAll()
        for (_, items) in notificationsBySegment {
            for item in items {
                unreadOverrideNotificationIDs.remove(item.id)
                unreadOverrideBucketByID.removeValue(forKey: item.id)
                recordReadNotificationID(item.id)
            }
        }
        unreadOverrideNotificationIDs.removeAll()
        unreadOverrideBucketByID.removeAll()
        inferredUnreadByBucket.removeAll()
        for bucket in Self.allBadgeBucketKeys {
            locallyReadByBucket[bucket] = rawCount(in: lastServerBadge, bucket: bucket)
        }
        recomputeEffectiveBadge()
        readStateRevision &+= 1
        persistReadState()
        Task {
            await API.clearNotificationCount()
        }
    }

    public var hasUnreadMessages: Bool {
        _ = readStateRevision
        if !unreadOverrideNotificationIDs.isEmpty || !unreadOverrideThreadIDs.isEmpty {
            return true
        }
        return badge.total > 0
    }

    public func registerModalPush(id: UUID, handler: @escaping (AppRoute) -> Void) {
        modalPushStack.removeAll { $0.id == id }
        modalPushStack.append((id: id, handler: handler))
    }

    public func unregisterModalPush(id: UUID) {
        modalPushStack.removeAll { $0.id == id }
    }

    public func bootstrap() async {
        await ImagePipeline.shared.updateUserAgent(settings.protocolParameters.userAgent)
        await ImagePipeline.shared.updateMaxDiskBytes(Int64(max(50, settings.maxImageCacheMB)) * 1024 * 1024)
        await ImagePipeline.shared.updatePruneTargetRatio(Double(settings.cachePruneTargetPercent) / 100.0)
        await accounts.restoreActiveSessionIntoClient(
            parameters: settings.protocolParameters,
            isInitialBootstrap: true
        )
        isSessionBootstrapped = true
        await refreshLoginAndBadge()
    }

    public func refreshLoginAndBadge() async {
        guard let active = accounts.activeAccount else {
            currentUserProfile = nil
            badge = NotificationBadge()
            return
        }
        do {
            let check = try await API.checkLoginInfo(expectedUID: active.uid)
            if check.explicitlyInvalid {
                await accounts.expireCurrent()
                currentUserProfile = nil
                badge = NotificationBadge()
                notifyAccountSessionChanged()
                showToast("登录状态已过期，请重新登录")
                return
            }
            if !check.token.isEmpty {
                await accounts.refreshActiveCredentials(
                    uid: check.uid.isEmpty ? active.uid : check.uid,
                    username: check.username,
                    token: check.token
                )
            }
            async let profileTask = API.userProfile(uid: active.uid)
            async let badgeTask = API.badge()
            if let profile = try? await profileTask {
                currentUserProfile = profile
                cacheUserProfile(profile)
                accounts.updateProfile(profile)
            }
            if let newBadge = try? await badgeTask {
                applyServerBadge(newBadge)
            }
        } catch APIError.expired, APIError.unauthorized {
            await accounts.expireCurrent()
            currentUserProfile = nil
            badge = NotificationBadge()
            notifyAccountSessionChanged()
            showToast("登录状态已过期，请重新登录")
        } catch {
            // Keep existing cached session on transient offline startup or captcha challenge.
        }
    }

    public func refreshBadgeOnly() async {
        guard accounts.isLoggedIn else {
            badge = NotificationBadge()
            return
        }
        if let updated = try? await API.badge() {
            applyServerBadge(updated)
        }
    }

    public func notifyAccountSessionChanged() {
        sessionVersion += 1
        cachedFeedDetails.removeAll()
        cachedFeedOrder.removeAll()
        verifiedDetailIDs.removeAll()
        cachedUserProfiles.removeAll()
        cachedTopics.removeAll()
        cachedProducts.removeAll()
        cachedApps.removeAll()
        cachedCollections.removeAll()
        cachedDyhs.removeAll()
        loadPersistedReadState()
        homeNavigationPath.removeAll()
        partitionNavigationPath.removeAll()
        followNavigationPath.removeAll()
        swipeNavigationPath.removeAll()
        profileNavigationPath.removeAll()
        searchNavigationPath.removeAll()
        Task { await refreshLoginAndBadge() }
    }

    // MARK: - Navigation & Link Routing

    private func isSameLogicalRoute(_ lhs: AppRoute, _ rhs: AppRoute) -> Bool {
        switch (lhs, rhs) {
        case let (.feed(a, _, _, s1), .feed(b, _, _, s2)): return a == b && s1 == s2
        case let (.user(a, _, _, _, t1), .user(b, _, _, _, t2)): return a == b && t1 == t2
        case let (.topic(a, _), .topic(b, _)): return a == b
        case let (.product(a, _, _), .product(b, _, _)): return a == b
        case let (.app(a, _, _), .app(b, _, _)): return a == b
        case let (.collection(a, _, _), .collection(b, _, _)): return a == b
        case let (.album(a, _, _), .album(b, _, _)): return a == b
        case let (.dyh(a, _, _), .dyh(b, _, _)): return a == b
        case let (.event(a, _, _), .event(b, _, _)): return a == b
        case let (.page(a, _, _), .page(b, _, _)): return a == b
        case let (.scopedSearch(a, _), .scopedSearch(b, _)): return a == b
        default: return false
        }
    }

    public func push(_ route: AppRoute) {
        if let activeModal = modalPushStack.last {
            activeModal.handler(route)
            return
        }
        if let top = currentActiveNavigationPath().last, isSameLogicalRoute(top, route) {
            return
        }
        switch route {
        case .messages, .chat, .web:
            if hiddenTabBarTab != selectedTab || hiddenTabBarSeed == nil {
                setTabBarHidden(seed: "__pending_route__", tab: selectedTab)
            }
        default:
            if hiddenTabBarTab == selectedTab && hiddenTabBarSeed != nil {
                clearTabBarHiddenForTab(selectedTab)
            }
        }
        switch selectedTab {
        case .home: homeNavigationPath.append(route)
        case .partition: partitionNavigationPath.append(route)
        case .follow: followNavigationPath.append(route)
        case .swipe: swipeNavigationPath.append(route)
        case .profile: profileNavigationPath.append(route)
        case .search: searchNavigationPath.append(route)
        }
    }

    public func replaceTopProductCategoryBrowser(with raw: String, title: String? = nil) {
        guard let resolved = FeedLink.resolve(raw) else { return }
        let newRoute = AppRoute.from(feedLink: resolved, preferredTitle: title, transitionID: nil)
        func replaceLast(in path: inout [AppRoute]) -> Bool {
            guard let last = path.last, case .productCategoryBrowser = last else { return false }
            path[path.count - 1] = newRoute
            return true
        }
        switch selectedTab {
        case .home: if replaceLast(in: &homeNavigationPath) { return }
        case .partition: if replaceLast(in: &partitionNavigationPath) { return }
        case .follow: if replaceLast(in: &followNavigationPath) { return }
        case .swipe: if replaceLast(in: &swipeNavigationPath) { return }
        case .profile: if replaceLast(in: &profileNavigationPath) { return }
        case .search: if replaceLast(in: &searchNavigationPath) { return }
        }
        push(newRoute)
    }

    public func openSearch(query: String) {
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        searchQuery = cleaned
        pendingSearchQuery = cleaned
        searchNavigationPath = []
        selectedTab = .search
    }

    public func openRawLink(_ raw: String, title: String? = nil, transitionID: String? = nil) {
        if raw.hasPrefix("coolapk-internal://route?target="),
           let comp = URLComponents(string: raw),
           let target = comp.queryItems?.first(where: { $0.name == "target" })?.value {
            openRawLink(target, title: title, transitionID: transitionID)
            return
        }
        let trimmedRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerRaw = trimmedRaw.lowercased()
        if lowerRaw.hasPrefix("/search") || lowerRaw.hasPrefix("#/search") || lowerRaw.hasPrefix("search?") || lowerRaw.contains("://search") || lowerRaw.contains("url=/search") {
            let normalizedSearch = trimmedRaw.hasPrefix("#/") ? String(trimmedRaw.dropFirst(1)) : trimmedRaw
            let comp = URLComponents(string: normalizedSearch)
                ?? normalizedSearch.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap(URLComponents.init(string:))
            let keyword = ["q", "keyword", "searchValue", "key", "title"]
                .compactMap { key in
                    comp?.queryItems?.first(where: { $0.name.caseInsensitiveCompare(key) == .orderedSame })?.value
                }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
                ?? title?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let keyword, !keyword.isEmpty {
                openSearch(query: keyword)
                return
            }
        }
        guard let resolved = FeedLink.resolve(raw) else { return }
        let route = AppRoute.from(feedLink: resolved, preferredTitle: title, transitionID: transitionID)
        if case let .productCategoryBrowser(initialCat, _) = route,
           let child = ProductCategoryBrowserView.cachedChildItem(for: initialCat),
           !child.url.lowercased().contains("/product/categorylist"),
           child.url != raw {
            openRawLink(child.url, title: child.title, transitionID: transitionID)
            return
        }
        if case let .web(url, _) = route, Self.isSupportedVideoURL(url.absoluteString) {
            openVideo(url: url, title: title ?? "", sourceID: transitionID)
            return
        }
        if case let .web(url, _) = route, settings.openInBrowser {
            UIApplication.shared.open(url)
            return
        }
        if isCurrentTopRouteMatching(resolved) {
            return
        }
        push(route)
    }

    public var activeTopRoute: AppRoute? {
        currentActiveNavigationPath().last
    }

    public func isTabBarHidden(for tab: RootTab) -> Bool {
        hiddenTabBarTab == tab && hiddenTabBarSeed != nil
    }

    public var previousRouteBeforeTop: AppRoute? {
        currentActiveNavigationPath().dropLast().last
    }

    public func setTabBarHidden(seed: String, tab: RootTab) {
        if hiddenTabBarTab == tab && hiddenTabBarSeed == seed { return }
        hiddenTabBarTab = tab
        hiddenTabBarSeed = seed
    }

    public func clearTabBarHidden(seed: String) {
        guard hiddenTabBarSeed == seed else { return }
        hiddenTabBarSeed = nil
        hiddenTabBarTab = nil
    }

    public func clearTabBarHiddenForTab(_ tab: RootTab) {
        guard hiddenTabBarTab == tab else { return }
        hiddenTabBarSeed = nil
        hiddenTabBarTab = nil
    }

    private func currentActiveNavigationPath() -> [AppRoute] {
        switch selectedTab {
        case .home: return homeNavigationPath
        case .partition: return partitionNavigationPath
        case .follow: return followNavigationPath
        case .swipe: return swipeNavigationPath
        case .profile: return profileNavigationPath
        case .search: return searchNavigationPath
        }
    }

    private func isCurrentTopRouteMatching(_ link: FeedLink) -> Bool {
        guard let top = currentActiveNavigationPath().last else { return false }
        switch (top, link) {
        case let (.feed(id1, _, _, _), .feed(id2)),
             let (.feed(id1, _, _, _), .question(id2)),
             let (.feed(id1, _, _, _), .vote(id2)):
            return id1 == id2
        case let (.topic(t1, _), .topic(t2)):
            return TopicItem.cleanTitle(t1).lowercased() == TopicItem.cleanTitle(t2).lowercased()
        case let (.user(u1, _, _, _, _), .user(u2)):
            return u1.lowercased() == u2.lowercased()
        case let (.product(p1, _, _), .product(p2)):
            return p1 == p2
        case let (.app(a1, _, _), .app(a2)):
            return a1.lowercased() == a2.lowercased()
        case let (.collection(c1, _, _), .collection(c2)):
            return c1 == c2
        case let (.dyh(d1, _, _), .dyh(d2)):
            return d1 == d2
        case let (.event(e1, _, _), .event(e2)):
            return e1 == e2
        default:
            return false
        }
    }

    public func copyLinkToPasteboard(_ urlString: String, toastMessage: String = "已复制链接") {
        if let extracted = FeedLink.extractFirstCoolapkLink(from: urlString) {
            lastHandledClipboardLinkKey = extracted.link.canonicalKey
            UserDefaults.standard.set(lastHandledClipboardLinkKey, forKey: Self.lastClipboardKeyDefaultsKey)
        }
        UIPasteboard.general.string = urlString
        lastCheckedPasteboardChangeCount = UIPasteboard.general.changeCount
        showToast(toastMessage)
    }

    public func handleIncomingOpenURL(_ url: URL) {
        let raw = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        if let extracted = FeedLink.extractFirstCoolapkLink(from: raw) {
            lastHandledClipboardLinkKey = extracted.link.canonicalKey
            UserDefaults.standard.set(lastHandledClipboardLinkKey, forKey: Self.lastClipboardKeyDefaultsKey)
        }
        if mediaViewer != nil {
            mediaViewer = nil
        }
        if composeMode != nil {
            composeMode = nil
        }
        openRawLink(raw)
    }

    public func checkClipboardForCoolapkLink() {
        guard settings.autoDetectClipboardLink, !showOnboarding else { return }
        let pb = UIPasteboard.general
        let currentCount = pb.changeCount
        guard currentCount != lastCheckedPasteboardChangeCount else { return }
        lastCheckedPasteboardChangeCount = currentCount

        guard pb.hasStrings || pb.hasURLs else { return }
        let candidateText: String = {
            if let str = pb.string, !str.isEmpty { return str }
            if let url = pb.url { return url.absoluteString }
            return ""
        }()
        guard !candidateText.isEmpty,
              let extracted = FeedLink.extractFirstCoolapkLink(from: candidateText) else {
            return
        }

        let key = extracted.link.canonicalKey
        guard !key.isEmpty, key != lastHandledClipboardLinkKey else { return }
        lastHandledClipboardLinkKey = key
        UserDefaults.standard.set(key, forKey: Self.lastClipboardKeyDefaultsKey)

        guard !isCurrentTopRouteMatching(extracted.link) else { return }
        openRawLink(extracted.rawURL)
        showToast("已从剪贴板打开酷安链接")
    }

    public func openMedia(
        _ items: [FeedMedia],
        at index: Int,
        sourcePrefix: String? = nil,
        chatContextsByIndex: [Int: ChatMediaContext] = [:]
    ) {
        guard !items.isEmpty else { return }
        mediaViewer = MediaViewerPresentation(
            items: items,
            initialIndex: index,
            sourcePrefix: sourcePrefix,
            chatContextsByIndex: chatContextsByIndex
        )
    }

    public func openVideo(url: URL, title: String = "", sourceID: String? = nil) {
        videoPlayer = VideoPlayerPresentation(url: url, title: title, sourceID: sourceID)
    }

    public static func isDirectVideoURL(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return false }
        return lower.contains(".mp4")
            || lower.contains(".m3u8")
            || lower.contains(".mov")
            || lower.contains("video-qc.coolapk.com")
            || lower.contains("video.coolapk.com")
            || lower.contains("f.video.weibocdn.com")
            || lower.contains("mime=video")
    }

    public static func isSupportedVideoURL(_ raw: String) -> Bool {
        if isDirectVideoURL(raw) { return true }
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasPrefix("bilibili://video/") { return true }
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return false }
        return lower.contains("bilibili.com/video/")
            || lower.contains("bilibili.com/s/video/")
            || lower.contains("bilibili.com/bangumi/play/")
            || lower.contains("bilibili.com/festival/")
            || lower.contains("bilibili.com/medialist/play/")
            || lower.contains("player.bilibili.com")
            || lower.contains("b23.tv/")
            || lower.contains("bili2233.cn/")
            || lower.contains("acg.tv/")
            || lower.contains("video.weibo.com")
            || lower.contains("h5.video.weibo.com")
            || lower.contains("weibo.com/tv/")
            || lower.contains("m.weibo.cn/s/video")
            || lower.contains("miaopai.com/")
            || (lower.contains("weibo.com") && (lower.contains("1034:") || lower.contains("fid=") || lower.contains("object_id=")))
    }

    // MARK: - Error & Captcha Handling

    @discardableResult
    public func handleAPIError(_ error: Error, allowCaptchaPrompt: Bool = true) async -> Bool {
        if error is CancellationError || (error as? APIError).map({
            if case .sessionChanged = $0 { return true }
            return false
        }) == true {
            return false
        }

        if case let APIError.captchaRequired(challenge, _) = error {
            guard allowCaptchaPrompt else { return false }
            let proof = await requestCaptchaVerification(challenge: challenge)
            if let proof, !proof.isEmpty {
                await CoolapkClient.shared.setCaptchaProof(proof, field: challenge.field)
                return true // Caller can retry request immediately.
            }
            return false
        }

        if case APIError.unauthorized = error {
            showToast("请先登录酷安账号")
            showLoginSheet = true
            return false
        }

        if case APIError.expired = error {
            await accounts.expireCurrent()
            notifyAccountSessionChanged()
            showToast("登录状态已过期，请重新登录")
            showLoginSheet = true
            return false
        }

        showToast(error.localizedDescription)
        return false
    }

    public func requestCaptchaVerification(challenge: CaptchaChallenge) async -> String? {
        await withCheckedContinuation { continuation in
            captchaContinuations.append(continuation)
            if activeCaptchaRequest == nil {
                activeCaptchaRequest = CaptchaSessionRequest(challenge: challenge)
            }
        }
    }

    public func completeCaptcha(validateToken: String?) {
        let challenge = activeCaptchaRequest?.challenge
        activeCaptchaRequest = nil
        let proof = validateToken.flatMap { challenge?.proof(from: $0) }
        let pending = captchaContinuations
        captchaContinuations.removeAll()
        for continuation in pending {
            continuation.resume(returning: proof)
        }
    }

    // MARK: - Toast

    public func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }
}
