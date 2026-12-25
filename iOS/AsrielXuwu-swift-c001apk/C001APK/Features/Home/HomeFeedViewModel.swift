import CoolapkKit
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
public final class HomeFeedViewModel {
    public private(set) var rowsByTab: [HomeTabType: [HomeFeedRow]] = [:]
    public private(set) var subCategoriesByTab: [HomeTabType: [HomeSection]] = [:]
    public private(set) var selectedSubCategoryByTab: [HomeTabType: HomeSection] = [:]
    public private(set) var loadingTabs: Set<HomeTabType> = []
    public private(set) var loadedTabs: Set<HomeTabType> = []
    public private(set) var loadingMoreTabs: Set<HomeTabType> = []
    public private(set) var hasMoreByTab: [HomeTabType: Bool] = [:]
    public private(set) var errorByTab: [HomeTabType: String] = [:]

    public private(set) var serverRowsByID: [String: [HomeFeedRow]] = [:]
    public private(set) var loadingServerTabIDs: Set<String> = []
    public private(set) var loadedServerTabIDs: Set<String> = []
    public private(set) var loadingMoreServerTabIDs: Set<String> = []
    public private(set) var hasMoreByServerTabID: [String: Bool] = [:]
    public private(set) var errorByServerTabID: [String: String] = [:]
    private var pageByServerTabID: [String: Int] = [:]

    private var pageByTab: [HomeTabType: Int] = [:]
    private var sessionMarker = -1
    private var dynamicURLByTab: [HomeTabType: String] = [:]
    private var didLoadDynamicTabs = false
    private var recentBuiltinOrder: [HomeTabType] = []
    private var recentServerOrder: [String] = []
    private let maxCachedTabs = 5

    private func touchBuiltinTab(_ tab: HomeTabType) {
        recentBuiltinOrder.removeAll { $0 == tab }
        recentBuiltinOrder.append(tab)
        while recentBuiltinOrder.count > maxCachedTabs {
            let evicted = recentBuiltinOrder.removeFirst()
            guard evicted != tab else { continue }
            rowsByTab.removeValue(forKey: evicted)
            loadedTabs.remove(evicted)
            pageByTab.removeValue(forKey: evicted)
            hasMoreByTab.removeValue(forKey: evicted)
            errorByTab.removeValue(forKey: evicted)
        }
    }

    private func touchServerTab(_ id: String) {
        recentServerOrder.removeAll { $0 == id }
        recentServerOrder.append(id)
        while recentServerOrder.count > maxCachedTabs {
            let evicted = recentServerOrder.removeFirst()
            guard evicted != id else { continue }
            serverRowsByID.removeValue(forKey: evicted)
            loadedServerTabIDs.remove(evicted)
            pageByServerTabID.removeValue(forKey: evicted)
            hasMoreByServerTabID.removeValue(forKey: evicted)
            errorByServerTabID.removeValue(forKey: evicted)
        }
    }

    public init() {}

    public func syncSessionIfNeeded(appState: AppState) {
        if sessionMarker != appState.sessionVersion {
            sessionMarker = appState.sessionVersion
            rowsByTab.removeAll()
            subCategoriesByTab.removeAll()
            selectedSubCategoryByTab.removeAll()
            loadingTabs.removeAll()
            loadedTabs.removeAll()
            loadingMoreTabs.removeAll()
            hasMoreByTab.removeAll()
            errorByTab.removeAll()
            serverRowsByID.removeAll()
            loadingServerTabIDs.removeAll()
            loadedServerTabIDs.removeAll()
            loadingMoreServerTabIDs.removeAll()
            hasMoreByServerTabID.removeAll()
            errorByServerTabID.removeAll()
            pageByServerTabID.removeAll()
            pageByTab.removeAll()
            recentBuiltinOrder.removeAll()
            recentServerOrder.removeAll()
        }
    }

    public func selectSubCategory(_ section: HomeSection, for tab: HomeTabType, appState: AppState) async {
        selectedSubCategoryByTab[tab] = section
        rowsByTab[tab] = []
        loadedTabs.remove(tab)
        await loadInitial(tab: tab, appState: appState, force: true)
    }

    public func loadInitial(tab: HomeTabType, appState: AppState, force: Bool = false) async {
        syncSessionIfNeeded(appState: appState)
        touchBuiltinTab(tab)
        if !force, loadedTabs.contains(tab), let existing = rowsByTab[tab], !existing.isEmpty { return }
        guard !loadingTabs.contains(tab) else { return }

        loadingTabs.insert(tab)
        errorByTab[tab] = nil
        pageByTab[tab] = 1
        hasMoreByTab[tab] = true

        let expectedSession = appState.sessionVersion
        let succeeded = await fetch(tab: tab, page: 1, append: false, appState: appState, expectedSession: expectedSession)
        loadingTabs.remove(tab)
        if succeeded {
            loadedTabs.insert(tab)
        }
    }

    public func loadMore(tab: HomeTabType, appState: AppState) async {
        guard !loadingTabs.contains(tab),
              !loadingMoreTabs.contains(tab),
              hasMoreByTab[tab] != false else { return }

        loadingMoreTabs.insert(tab)
        let nextPage = (pageByTab[tab] ?? 1) + 1
        let expectedSession = appState.sessionVersion
        _ = await fetch(tab: tab, page: nextPage, append: true, appState: appState, expectedSession: expectedSession)
        loadingMoreTabs.remove(tab)
    }

    public func loadInitialServerTab(_ tab: ServerHomeTab, appState: AppState, force: Bool = false) async {
        syncSessionIfNeeded(appState: appState)
        touchServerTab(tab.id)
        if !force && (loadedServerTabIDs.contains(tab.id) || loadingServerTabIDs.contains(tab.id)) {
            return
        }
        loadingServerTabIDs.insert(tab.id)
        errorByServerTabID[tab.id] = nil
        let expectedSession = appState.sessionVersion
        defer {
            loadingServerTabIDs.remove(tab.id)
            loadedServerTabIDs.insert(tab.id)
        }
        do {
            let loaded = try await API.linkFeed(link: tab.url, page: 1)
            guard expectedSession == appState.sessionVersion else { return }
            withAnimation(.smooth(duration: 0.24)) {
                serverRowsByID[tab.id] = loaded
            }
            pageByServerTabID[tab.id] = 1
            hasMoreByServerTabID[tab.id] = !loaded.isEmpty
        } catch {
            guard expectedSession == appState.sessionVersion else { return }
            _ = await appState.handleAPIError(error)
            errorByServerTabID[tab.id] = error.localizedDescription
        }
    }

    public func loadMoreServerTab(_ tab: ServerHomeTab, appState: AppState) async {
        guard !loadingServerTabIDs.contains(tab.id),
              !loadingMoreServerTabIDs.contains(tab.id),
              hasMoreByServerTabID[tab.id] != false else { return }
        loadingMoreServerTabIDs.insert(tab.id)
        defer { loadingMoreServerTabIDs.remove(tab.id) }
        let nextPage = (pageByServerTabID[tab.id] ?? 1) + 1
        let expectedSession = appState.sessionVersion
        do {
            let loaded = try await API.linkFeed(link: tab.url, page: nextPage)
            guard expectedSession == appState.sessionVersion else { return }
            let current = serverRowsByID[tab.id] ?? []
            var seen = Set(current.map(\.id))
            let unique = loaded.filter { seen.insert($0.id).inserted }
            serverRowsByID[tab.id] = current + unique
            if unique.isEmpty {
                hasMoreByServerTabID[tab.id] = false
                appState.showToast("没有更多新帖子了")
            } else {
                pageByServerTabID[tab.id] = nextPage
            }
        } catch {
            guard expectedSession == appState.sessionVersion else { return }
            _ = await appState.handleAPIError(error)
        }
    }

    private func loadDynamicTabsIfNeeded() async {
        guard !didLoadDynamicTabs else { return }
        didLoadDynamicTabs = true
        guard let map = try? await API.homeTabLinks(), !map.isEmpty else { return }
        var resolved: [HomeTabType: String] = [:]
        for tab in HomeTabType.allCases where tab != .none {
            if let url = map[tab.label], !url.isEmpty {
                resolved[tab] = url
            }
        }
        dynamicURLByTab = resolved
    }

    private func fetch(tab: HomeTabType, page: Int, append: Bool, appState: AppState, expectedSession: Int) async -> Bool {
        await loadDynamicTabsIfNeeded()
        do {
            let loaded: [HomeFeedRow]
            if tab != .feed && tab != .follow && tab != .topic && tab != .product && tab != .none,
               let dynamicURL = dynamicURLByTab[tab], !dynamicURL.isEmpty,
               let dynamicRows = try? await API.linkFeed(link: dynamicURL, page: page),
               !dynamicRows.isEmpty {
                loaded = dynamicRows
            } else {
            switch tab {
            case .feed:
                loaded = try await API.homeFeed(page: page)
            case .hot:
                loaded = try await API.pageFeed(pageName: "V9_HOME_TAB_RANKING", page: page)
            case .headline:
                loaded = try await API.headlineFeed(page: page)
            case .question:
                if append {
                    loaded = try await API.pageFeed(pageName: "V9_HOME_TAB_WENDA", page: page)
                } else {
                    let wenda = (try? await API.pageFeed(pageName: "V9_HOME_TAB_WENDA", page: page)) ?? []
                    if !wenda.isEmpty {
                        loaded = wenda
                    } else {
                        let v11 = (try? await API.pageFeed(pageName: "V11_FIND_QUESTION", page: page)) ?? []
                        if !v11.isEmpty {
                            loaded = v11
                        } else {
                            loaded = try await API.linkFeed(link: "#/feed/questionList", page: page)
                        }
                    }
                }
            case .goods:
                loaded = try await API.goodsRecommendationFeed(page: page)
            case .topic:
                if subCategoriesByTab[.topic]?.isEmpty != false {
                    let categories = try await API.topicVerticalTabs()
                    subCategoriesByTab[.topic] = categories
                    if selectedSubCategoryByTab[.topic] == nil {
                        selectedSubCategoryByTab[.topic] = categories.count > 1 ? categories[1] : categories.first
                    }
                }
                if let sub = selectedSubCategoryByTab[.topic], !sub.url.isEmpty {
                    loaded = try await API.linkFeed(link: sub.url, page: page)
                } else {
                    loaded = try await API.pageFeed(pageName: "V11_VERTICAL_TOPIC", page: page)
                }
            case .product:
                if subCategoriesByTab[.product]?.isEmpty != false {
                    let categories = try await API.productCategoryTabs()
                    subCategoriesByTab[.product] = categories
                    if selectedSubCategoryByTab[.product] == nil {
                        selectedSubCategoryByTab[.product] = categories.first
                    }
                }
                if let sub = selectedSubCategoryByTab[.product], !sub.url.isEmpty {
                    loaded = try await API.linkFeed(link: sub.url, page: page)
                } else {
                    let json = try await CoolapkClient.shared.get("/v6/product/categoryList", ["page": String(page)])
                    loaded = API.rows(from: json.data.array)
                }
            case .dyh:
                loaded = try await API.dyhSubscribe(page: page)
            case .secondHand:
                loaded = try await API.pageFeed(pageName: "V11_FIND_GOOD_GOODS_HOME", page: page)
            case .review:
                loaded = try await API.reviewFeeds(page: page)
            case .game:
                loaded = try await API.appIndex(type: 2, page: page)
            case .coolpic:
                loaded = try await API.pageFeed(pageName: "V11_FIND_COOLPIC", page: page)
            case .app:
                loaded = try await API.appIndex(type: 1, page: page)
            case .album:
                loaded = try await API.albumList(page: page)
            case .follow:
                loaded = try await API.pageFeed(pageName: API.followPageName, page: page)
            case .none:
                loaded = []
            }
            }

            guard expectedSession == appState.sessionVersion else { return false }
            if append {
                let current = rowsByTab[tab] ?? []
                var seen = Set(current.map(\.id))
                let unique = loaded.filter { seen.insert($0.id).inserted }
                rowsByTab[tab] = current + unique
                if unique.isEmpty {
                    hasMoreByTab[tab] = false
                    appState.showToast("没有更多新帖子了")
                } else {
                    pageByTab[tab] = page
                }
            } else {
                withAnimation(.smooth(duration: 0.24)) {
                    rowsByTab[tab] = loaded
                }
                hasMoreByTab[tab] = !loaded.isEmpty
                pageByTab[tab] = page
            }
            return true
        } catch {
            guard expectedSession == appState.sessionVersion else { return false }
            if append, tab == .question, error.localizedDescription.contains("无法加载") {
                hasMoreByTab[tab] = false
                appState.showToast("没有更多新帖子了")
                return false
            }
            if case APIError.sessionChanged = error {
                if !append {
                    return await fetch(tab: tab, page: page, append: false, appState: appState, expectedSession: expectedSession)
                }
                return false
            }
            let retried = await appState.handleAPIError(error)
            if retried && !append {
                return await fetch(tab: tab, page: page, append: false, appState: appState, expectedSession: expectedSession)
            }
            if !append {
                errorByTab[tab] = error.localizedDescription
            }
            return false
        }
    }
}
