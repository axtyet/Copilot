import CoolapkKit
import Foundation
import Observation

public enum FollowSegment: String, CaseIterable, Identifiable, Sendable {
    case all = "全部"
    case users = "关注用户"
    case topics = "话题"
    case forums = "论坛"
    case products = "数码"
    case apps = "应用"
    case dyh = "看看号"
    case collections = "收藏夹"
    case local = "本机关注"

    public var id: String { rawValue }

    public var requiresCloudLogin: Bool {
        switch self {
        case .all, .users, .local:
            return false
        case .topics, .forums, .products, .apps, .dyh, .collections:
            return true
        }
    }
}

@MainActor
@Observable
public final class FollowViewModel {
    public static let allTopicsChipID = "__all_topics__"
    public static let allProductsChipID = "__all_products__"

    public var segment: FollowSegment = .all
    public var followedTopics: [TopicItem] = []
    public var selectedTopicTag: String = FollowViewModel.allTopicsChipID
    public var followedProducts: [ProductItem] = []
    public var selectedProductID: String = FollowViewModel.allProductsChipID

    public private(set) var rowsBySegment: [FollowSegment: [HomeFeedRow]] = [:]
    public private(set) var loadingSegments: Set<FollowSegment> = []
    public private(set) var loadedSegments: Set<FollowSegment> = []
    public private(set) var loadingMoreSegments: Set<FollowSegment> = []
    public private(set) var hasMoreBySegment: [FollowSegment: Bool] = [:]
    public private(set) var errorBySegment: [FollowSegment: String] = [:]

    private var pageBySegment: [FollowSegment: Int] = [:]
    private var activeTasks: [FollowSegment: Task<Void, Never>] = [:]
    private var cachedFollowedUIDs: Set<String> = []
    private var cachedFollowedUsers: [UserBrief] = []
    private var sessionMarker = -1
    private var cloudFollowMarker: Bool?
    private var recentSegmentOrder: [FollowSegment] = []
    private let maxCachedSegments = 5

    private func touchSegment(_ seg: FollowSegment) {
        recentSegmentOrder.removeAll { $0 == seg }
        recentSegmentOrder.append(seg)
        while recentSegmentOrder.count > maxCachedSegments {
            let evicted = recentSegmentOrder.removeFirst()
            guard evicted != seg else { continue }
            activeTasks[evicted]?.cancel()
            activeTasks.removeValue(forKey: evicted)
            rowsBySegment.removeValue(forKey: evicted)
            loadedSegments.remove(evicted)
            pageBySegment.removeValue(forKey: evicted)
            hasMoreBySegment.removeValue(forKey: evicted)
            errorBySegment.removeValue(forKey: evicted)
        }
    }

    public init() {}

    public func syncSessionIfNeeded(appState: AppState) {
        let cloudEnabled = appState.settings.enableCloudFollowLoad
        if sessionMarker != appState.sessionVersion || cloudFollowMarker != cloudEnabled {
            sessionMarker = appState.sessionVersion
            cloudFollowMarker = cloudEnabled
            activeTasks.values.forEach { $0.cancel() }
            activeTasks.removeAll()
            rowsBySegment.removeAll()
            loadingSegments.removeAll()
            loadedSegments.removeAll()
            loadingMoreSegments.removeAll()
            hasMoreBySegment.removeAll()
            errorBySegment.removeAll()
            pageBySegment.removeAll()
            recentSegmentOrder.removeAll()
            followedTopics = []
            selectedTopicTag = Self.allTopicsChipID
            followedProducts = []
            selectedProductID = Self.allProductsChipID
            cachedFollowedUIDs = []
            cachedFollowedUsers = []
        }
    }

    public func loadInitial(segment targetSegment: FollowSegment, appState: AppState, force: Bool = false) async {
        syncSessionIfNeeded(appState: appState)
        touchSegment(targetSegment)
        if !force, let existing = rowsBySegment[targetSegment], !existing.isEmpty {
            return
        }
        activeTasks[targetSegment]?.cancel()
        pageBySegment[targetSegment] = 1
        hasMoreBySegment[targetSegment] = true
        errorBySegment[targetSegment] = nil
        loadingSegments.insert(targetSegment)

        let expectedSession = appState.sessionVersion
        let task = Task {
            await fetchPage(
                segment: targetSegment,
                page: 1,
                append: false,
                appState: appState,
                expectedSession: expectedSession
            )
        }
        activeTasks[targetSegment] = task
        await task.value
    }

    public func loadMore(segment targetSegment: FollowSegment, appState: AppState) async {
        guard !loadingSegments.contains(targetSegment),
              !loadingMoreSegments.contains(targetSegment),
              hasMoreBySegment[targetSegment] != false else { return }
        loadingMoreSegments.insert(targetSegment)
        let nextPage = (pageBySegment[targetSegment] ?? 1) + 1
        let expectedSession = appState.sessionVersion
        await fetchPage(
            segment: targetSegment,
            page: nextPage,
            append: true,
            appState: appState,
            expectedSession: expectedSession
        )
        loadingMoreSegments.remove(targetSegment)
    }

    private func fetchPage(
        segment targetSegment: FollowSegment,
        page: Int,
        append: Bool,
        appState: AppState,
        expectedSession: Int
    ) async {
        defer {
            if !append {
                loadingSegments.remove(targetSegment)
            }
        }
        do {
            let loaded: [HomeFeedRow]
            switch targetSegment {
            case .local:
                loaded = try await fetchLocalFollowRows(page: page, appState: appState)

            case .users:
                let localRows = (try? await fetchLocalFollowRows(page: page, appState: appState)) ?? []
                if appState.settings.enableCloudFollowLoad,
                   appState.accounts.isLoggedIn,
                   let myUID = appState.accounts.activeUID {
                    let cloudRows = try await fetchFollowedUsersRows(myUID: myUID, page: page)
                    loaded = mergeFollowRows(primary: cloudRows, extra: localRows)
                    hasMoreBySegment[targetSegment] = !loaded.isEmpty
                } else {
                    loaded = localRows
                    hasMoreBySegment[targetSegment] = !localRows.isEmpty
                }

            case .topics:
                guard appState.settings.enableCloudFollowLoad, appState.accounts.isLoggedIn else {
                    if !append { rowsBySegment[targetSegment] = [] }
                    hasMoreBySegment[targetSegment] = false
                    return
                }
                if followedTopics.isEmpty || page == 1 {
                    let topics = ((try? await API.followedTopics(page: 1)) ?? []).map { item -> TopicItem in
                        var copy = item
                        copy.isFollowed = true
                        appState.cacheTopicDetail(copy)
                        return copy
                    }
                    if !topics.isEmpty { followedTopics = topics }
                }
                if selectedTopicTag == Self.allTopicsChipID || selectedTopicTag.isEmpty {
                    let list = (page == 1 && !followedTopics.isEmpty)
                        ? followedTopics
                        : (((try? await API.followedTopics(page: page)) ?? []).map { item -> TopicItem in
                            var copy = item
                            copy.isFollowed = true
                            appState.cacheTopicDetail(copy)
                            return copy
                        })
                    loaded = list.map { .topic($0) }
                } else {
                    loaded = try await API.topicFeeds(tag: selectedTopicTag, page: page)
                }

            case .products:
                guard appState.settings.enableCloudFollowLoad, appState.accounts.isLoggedIn else {
                    if !append { rowsBySegment[targetSegment] = [] }
                    hasMoreBySegment[targetSegment] = false
                    return
                }
                if followedProducts.isEmpty || page == 1 {
                    let products = ((try? await API.followedProducts(page: 1)) ?? []).map { item -> ProductItem in
                        var copy = item
                        copy.isFollowed = true
                        appState.cacheProductDetail(copy)
                        return copy
                    }
                    if !products.isEmpty { followedProducts = products }
                }
                if selectedProductID != Self.allProductsChipID,
                   let target = followedProducts.first(where: { $0.id == selectedProductID }) {
                    loaded = try await API.productFeeds(productID: target.id, title: target.title, page: page)
                } else {
                    let list = (page == 1 && !followedProducts.isEmpty)
                        ? followedProducts
                        : (((try? await API.followedProducts(page: page)) ?? []).map { item -> ProductItem in
                            var copy = item
                            copy.isFollowed = true
                            appState.cacheProductDetail(copy)
                            return copy
                        })
                    loaded = list.map { .product($0) }
                }

            case .apps:
                guard appState.settings.enableCloudFollowLoad, appState.accounts.isLoggedIn else {
                    if !append { rowsBySegment[targetSegment] = [] }
                    hasMoreBySegment[targetSegment] = false
                    return
                }
                let apps = try await API.followedApps(uid: appState.accounts.activeUID, page: page).map { item -> AppItem in
                    var copy = item
                    copy.isFollowed = true
                    appState.cacheAppDetail(copy)
                    return copy
                }
                loaded = apps.map { .app($0) }

            case .forums:
                guard appState.settings.enableCloudFollowLoad, appState.accounts.isLoggedIn else {
                    if !append { rowsBySegment[targetSegment] = [] }
                    hasMoreBySegment[targetSegment] = false
                    return
                }
                let forums = try await API.followedForums(uid: appState.accounts.activeUID, page: page).map { item -> TopicItem in
                    var copy = item
                    copy.isFollowed = true
                    appState.cacheTopicDetail(copy)
                    return copy
                }
                loaded = forums.map { .topic($0) }

            case .dyh:
                guard appState.settings.enableCloudFollowLoad, appState.accounts.isLoggedIn else {
                    if !append { rowsBySegment[targetSegment] = [] }
                    hasMoreBySegment[targetSegment] = false
                    return
                }
                let dyhs = try await API.followedDyhs(page: page).map { item -> DyhItem in
                    var copy = item
                    copy.isFollowed = true
                    appState.cacheDyhDetail(copy)
                    return copy
                }
                loaded = dyhs.map { .dyh($0) }

            case .collections:
                guard appState.settings.enableCloudFollowLoad, appState.accounts.isLoggedIn else {
                    if !append { rowsBySegment[targetSegment] = [] }
                    hasMoreBySegment[targetSegment] = false
                    return
                }
                let cols = try await API.followedCollections(uid: appState.accounts.activeUID, page: page).map { item -> CollectionItem in
                    var copy = item
                    copy.isFollowed = true
                    appState.cacheCollectionDetail(copy)
                    return copy
                }
                loaded = cols.map { .collection($0) }

            case .all:
                let localRows = (try? await fetchLocalFollowRows(page: page, appState: appState)) ?? []
                if appState.settings.enableCloudFollowLoad, appState.accounts.isLoggedIn {
                    let raw = try await API.pageFeed(pageName: API.followPageName, page: page)
                    let cloudRows = raw.filter { row in
                        switch row {
                        case .linkBar, .linkList, .columnTabs: return false
                        default: return true
                        }
                    }
                    loaded = page == 1 ? mergeFollowRows(primary: cloudRows, extra: localRows) : cloudRows
                } else {
                    loaded = localRows
                }
            }

            guard !Task.isCancelled, expectedSession == appState.sessionVersion else { return }
            if append {
                let current = rowsBySegment[targetSegment] ?? []
                var existing = Set(current.map(\.id))
                let unique = loaded.filter { existing.insert($0.id).inserted }
                rowsBySegment[targetSegment] = current + unique
                if unique.isEmpty {
                    hasMoreBySegment[targetSegment] = false
                } else {
                    pageBySegment[targetSegment] = page
                }
            } else {
                rowsBySegment[targetSegment] = loaded
                hasMoreBySegment[targetSegment] = !loaded.isEmpty
                pageBySegment[targetSegment] = page
                loadedSegments.insert(targetSegment)
            }
        } catch {
            guard !Task.isCancelled, expectedSession == appState.sessionVersion else { return }
            if case APIError.sessionChanged = error {
                if !append {
                    await fetchPage(
                        segment: targetSegment,
                        page: page,
                        append: false,
                        appState: appState,
                        expectedSession: expectedSession
                    )
                }
                return
            }
            let retried = await appState.handleAPIError(error)
            if retried && !append {
                await fetchPage(
                    segment: targetSegment,
                    page: page,
                    append: false,
                    appState: appState,
                    expectedSession: expectedSession
                )
                return
            }
            if !append { errorBySegment[targetSegment] = error.localizedDescription }
        }
    }

    private func fetchFollowedUsersRows(myUID: String, page: Int) async throws -> [HomeFeedRow] {
        if cachedFollowedUsers.isEmpty || page == 1 {
            let users = try await API.userList(uid: myUID, followers: false, page: 1)
            cachedFollowedUsers = users
            cachedFollowedUIDs = Set(users.map(\.id))
        }
        guard !cachedFollowedUsers.isEmpty else { return [] }

        let candidateRows = (try? await API.pageFeed(pageName: API.followPageName, page: page, type: "user")) ?? []
        let filteredFeeds = candidateRows.filter { row in
            if case let .feed(feed) = row {
                return cachedFollowedUIDs.contains(feed.uid)
            }
            return false
        }
        if filteredFeeds.count >= 3 {
            return filteredFeeds
        }

        var collected: [HomeFeedRow] = filteredFeeds
        await withTaskGroup(of: [HomeFeedRow].self) { group in
            for user in cachedFollowedUsers.prefix(15) {
                group.addTask {
                    (try? await API.userFeeds(uid: user.id, page: page)) ?? []
                }
            }
            for await batch in group {
                collected.append(contentsOf: batch.filter {
                    if case .feed = $0 { return true }
                    return false
                })
            }
        }
        var seen: Set<String> = []
        return collected
            .filter { seen.insert($0.id).inserted }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    private func mergeFollowRows(primary: [HomeFeedRow], extra: [HomeFeedRow]) -> [HomeFeedRow] {
        guard !extra.isEmpty else { return primary }
        var seen = Set<String>()
        var combined: [HomeFeedRow] = []
        for row in primary + extra {
            if seen.insert(row.id).inserted {
                combined.append(row)
            }
        }
        return combined.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    private func fetchLocalFollowRows(page: Int, appState: AppState) async throws -> [HomeFeedRow] {
        let localUsers = appState.localFollow.users
        guard !localUsers.isEmpty else {
            hasMoreBySegment[.local] = false
            return []
        }
        var collected: [HomeFeedRow] = []
        await withTaskGroup(of: [HomeFeedRow].self) { group in
            for user in localUsers.prefix(15) {
                group.addTask {
                    (try? await API.userFeeds(uid: user.uid, page: page)) ?? []
                }
            }
            for await batch in group {
                collected.append(contentsOf: batch)
            }
        }
        var seen: Set<String> = []
        return collected
            .filter { seen.insert($0.id).inserted }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }
}
