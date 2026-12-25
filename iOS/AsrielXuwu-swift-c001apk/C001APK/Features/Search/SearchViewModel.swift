import CoolapkKit
import Foundation
import Observation
import SwiftUI

public enum SearchCategory: String, CaseIterable, Identifiable, Sendable {
    case all = "feed"
    case app = "apk"
    case game = "game"
    case topic = "feedTopic"
    case product = "product"
    case user = "user"
    case dyh = "dyh"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return "动态"
        case .app: return "应用"
        case .game: return "游戏"
        case .topic: return "话题"
        case .product: return "数码"
        case .user: return "用户"
        case .dyh: return "看看号"
        }
    }
}

public enum SearchFeedFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "all"
    case feed = "feed"
    case feedArticle = "feedArticle"
    case picture = "picture"
    case video = "video"
    case ershou = "ershou"
    case question = "question"
    case answer = "answer"
    case vote = "vote"
    case rating = "rating"
    case goods = "goods"
    case comment = "comment"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return "全部"
        case .feed: return "动态"
        case .feedArticle: return "文章"
        case .picture: return "酷图"
        case .video: return "视频"
        case .ershou: return "二手"
        case .question: return "问答"
        case .answer: return "回答"
        case .vote: return "投票"
        case .rating: return "评分"
        case .goods: return "好物"
        case .comment: return "评论"
        }
    }

    public static func options(for scopeKind: ScopedSearchContext.Kind?) -> [SearchFeedFilter] {
        switch scopeKind {
        case .product:
            return [.all, .feed, .feedArticle, .rating, .goods, .picture, .question, .answer, .comment, .video, .ershou, .vote]
        default:
            return [.all, .feed, .feedArticle, .picture, .question, .answer, .comment, .video, .ershou, .vote, .rating]
        }
    }
}

public enum SearchSortOrder: String, CaseIterable, Identifiable, Sendable {
    case defaultOrder = "default"
    case hot = "hot"
    case dateline = "dateline"
    case reply = "reply"
    case strict = "strict"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .defaultOrder: return "综合"
        case .hot: return "热门"
        case .dateline: return "最新"
        case .reply: return "最新回复"
        case .strict: return "精确匹配"
        }
    }

    public var isStrict: Bool { self == .strict }

    public var apiSortValue: String {
        self == .strict ? "" : rawValue
    }
}

@MainActor
@Observable
public final class SearchViewModel {
    public var category: SearchCategory = .all
    public var feedFilter: SearchFeedFilter = .all
    public var sortOrder: SearchSortOrder = .defaultOrder
    public var hotWords: [String] = []
    public var hotRankingRows: [HomeFeedRow] = []
    public var isLoadingDiscovery = false
    public var suggestions: [String] = []
    public var submittedKeyword: String = ""

    public private(set) var rowsByCategory: [SearchCategory: [HomeFeedRow]] = [:]
    public private(set) var dyhResults: [DyhItem] = []
    public private(set) var searchingCategories: Set<SearchCategory> = []
    public private(set) var loadingMoreCategories: Set<SearchCategory> = []
    public private(set) var searchedQueryKeyByCategory: [SearchCategory: String] = [:]
    public private(set) var hasMoreByCategory: [SearchCategory: Bool] = [:]

    private var pageByCategory: [SearchCategory: Int] = [:]
    private var debounceTask: Task<Void, Never>?

    public init() {}

    public func currentQueryKey(for keyword: String, category target: SearchCategory) -> String {
        if target == .all {
            return "\(keyword)|\(feedFilter.rawValue)|\(sortOrder.rawValue)"
        }
        return keyword
    }

    public func loadDiscoveryIfNeeded(
        force: Bool = false,
        loadHotWords: Bool = true,
        loadHotRanking: Bool = true
    ) async {
        if !loadHotWords && !hotWords.isEmpty {
            hotWords = []
        }
        if !loadHotRanking && !hotRankingRows.isEmpty {
            hotRankingRows = []
        }
        let shouldLoadWords = loadHotWords && (force || hotWords.isEmpty)
        let shouldLoadRanking = loadHotRanking && (force || hotRankingRows.isEmpty)
        guard shouldLoadWords || shouldLoadRanking else { return }

        isLoadingDiscovery = true
        defer { isLoadingDiscovery = false }

        if shouldLoadWords {
            hotWords = (try? await API.hotSearchWords()) ?? []
        }
        if shouldLoadRanking {
            let fetched = (try? await API.pageFeed(pageName: "V9_HOME_TAB_RANKING", page: 1)) ?? []
            hotRankingRows = fetched.filter { row in
                switch row {
                case .feed, .product, .topic, .app, .collection, .dyh, .event:
                    return true
                default:
                    return false
                }
            }
        }
    }

    public func updateSuggestions(for query: String) {
        debounceTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            suggestions = []
            return
        }
        debounceTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            let words = (try? await API.suggestWords(keyword: trimmed)) ?? []
            if !Task.isCancelled {
                suggestions = words
            }
        }
    }

    public func submitSearch(_ keyword: String, category targetCategory: SearchCategory? = nil, appState: AppState, force: Bool = false) async {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let activeCategory = targetCategory ?? category
        if submittedKeyword != trimmed {
            submittedKeyword = trimmed
            rowsByCategory.removeAll()
            dyhResults.removeAll()
            searchedQueryKeyByCategory.removeAll()
            pageByCategory.removeAll()
            hasMoreByCategory.removeAll()
            appState.settings.addSearchHistory(trimmed)
        }
        suggestions = []

        let queryKey = currentQueryKey(for: trimmed, category: activeCategory)
        if !force && searchedQueryKeyByCategory[activeCategory] == queryKey {
            return
        }

        pageByCategory[activeCategory] = 1
        hasMoreByCategory[activeCategory] = true
        searchingCategories.insert(activeCategory)
        defer {
            searchingCategories.remove(activeCategory)
        }
        let succeeded = await fetch(category: activeCategory, keyword: trimmed, page: 1, append: false, appState: appState)
        if succeeded {
            searchedQueryKeyByCategory[activeCategory] = queryKey
        }
    }

    public func loadMore(category targetCategory: SearchCategory, appState: AppState) async {
        guard !searchingCategories.contains(targetCategory),
              !loadingMoreCategories.contains(targetCategory),
              hasMoreByCategory[targetCategory] != false,
              !submittedKeyword.isEmpty else { return }
        loadingMoreCategories.insert(targetCategory)
        defer { loadingMoreCategories.remove(targetCategory) }
        let nextPage = (pageByCategory[targetCategory] ?? 1) + 1
        _ = await fetch(category: targetCategory, keyword: submittedKeyword, page: nextPage, append: true, appState: appState)
    }

    @discardableResult
    private func fetch(category targetCategory: SearchCategory, keyword: String, page: Int, append: Bool, appState: AppState) async -> Bool {
        do {
            let items = try await API.search(
                keyword: keyword,
                type: targetCategory.rawValue,
                feedType: feedFilter.rawValue,
                sort: sortOrder.apiSortValue,
                page: page,
                isStrict: sortOrder.isStrict
            )
            guard submittedKeyword == keyword else { return false }
            if targetCategory == .dyh {
                let parsed = items.map { DyhItem(json: $0) }
                if append {
                    var seen = Set(dyhResults.map(\.id))
                    let unique = parsed.filter { seen.insert($0.id).inserted }
                    withAnimation(.smooth(duration: 0.24)) {
                        dyhResults.append(contentsOf: unique)
                    }
                    hasMoreByCategory[targetCategory] = !unique.isEmpty
                } else {
                    withAnimation(.smooth(duration: 0.24)) {
                        dyhResults = parsed
                    }
                    hasMoreByCategory[targetCategory] = !parsed.isEmpty
                }
                pageByCategory[targetCategory] = page
            } else {
                let parsed = API.rows(from: items)
                if append {
                    let existing = rowsByCategory[targetCategory] ?? []
                    var seen = Set(existing.map(\.id))
                    let unique = parsed.filter { seen.insert($0.id).inserted }
                    withAnimation(.smooth(duration: 0.24)) {
                        rowsByCategory[targetCategory] = existing + unique
                    }
                    hasMoreByCategory[targetCategory] = !unique.isEmpty
                } else {
                    withAnimation(.smooth(duration: 0.24)) {
                        rowsByCategory[targetCategory] = parsed
                    }
                    hasMoreByCategory[targetCategory] = !parsed.isEmpty
                }
                pageByCategory[targetCategory] = page
            }
            return true
        } catch {
            _ = await appState.handleAPIError(error)
            return false
        }
    }
}

@MainActor
@Observable
public final class ScopedSearchViewModel {
    public let context: ScopedSearchContext
    public var query: String = ""
    public var submittedKeyword: String = ""
    public var feedFilter: SearchFeedFilter = .all
    public var sortOrder: SearchSortOrder = .defaultOrder {
        didSet {
            if oldValue != sortOrder {
                rowsByFilter.removeAll()
                searchedQueryKeyByFilter.removeAll()
                pageByFilter.removeAll()
                hasMoreByFilter.removeAll()
            }
        }
    }
    public var suggestions: [String] = []
    public private(set) var rowsByFilter: [SearchFeedFilter: [HomeFeedRow]] = [:]
    public private(set) var searchingFilters: Set<SearchFeedFilter> = []
    public private(set) var loadingMoreFilters: Set<SearchFeedFilter> = []
    public private(set) var hasMoreByFilter: [SearchFeedFilter: Bool] = [:]
    public private(set) var searchedQueryKeyByFilter: [SearchFeedFilter: String] = [:]

    private var pageByFilter: [SearchFeedFilter: Int] = [:]
    private var usesBoardKeywordFallback = false
    private var debounceTask: Task<Void, Never>?

    public init(context: ScopedSearchContext) {
        self.context = context
    }

    public func currentQueryKey(for keyword: String, filter: SearchFeedFilter) -> String {
        "\(keyword)|\(filter.rawValue)|\(sortOrder.rawValue)"
    }

    public func updateSuggestions(for input: String) {
        debounceTask?.cancel()
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            suggestions = []
            return
        }
        debounceTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            let words = (try? await API.suggestWords(keyword: trimmed)) ?? []
            if !Task.isCancelled {
                suggestions = words
            }
        }
    }

    public func submitSearch(
        _ keyword: String,
        filter targetFilter: SearchFeedFilter? = nil,
        appState: AppState,
        force: Bool = false
    ) async {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let activeFilter = targetFilter ?? feedFilter
        if submittedKeyword != trimmed {
            submittedKeyword = trimmed
            rowsByFilter.removeAll()
            searchedQueryKeyByFilter.removeAll()
            pageByFilter.removeAll()
            hasMoreByFilter.removeAll()
            usesBoardKeywordFallback = false
            appState.settings.addSearchHistory(trimmed)
        }
        suggestions = []

        let key = currentQueryKey(for: trimmed, filter: activeFilter)
        if !force && searchedQueryKeyByFilter[activeFilter] == key {
            return
        }

        pageByFilter[activeFilter] = 1
        hasMoreByFilter[activeFilter] = true
        searchingFilters.insert(activeFilter)
        defer { searchingFilters.remove(activeFilter) }

        if await fetch(filter: activeFilter, keyword: trimmed, page: 1, append: false, appState: appState) {
            searchedQueryKeyByFilter[activeFilter] = key
        }
    }

    public func loadMore(filter targetFilter: SearchFeedFilter, appState: AppState) async {
        guard !searchingFilters.contains(targetFilter),
              !loadingMoreFilters.contains(targetFilter),
              hasMoreByFilter[targetFilter] != false,
              !submittedKeyword.isEmpty else { return }
        loadingMoreFilters.insert(targetFilter)
        defer { loadingMoreFilters.remove(targetFilter) }
        let next = (pageByFilter[targetFilter] ?? 1) + 1
        _ = await fetch(filter: targetFilter, keyword: submittedKeyword, page: next, append: true, appState: appState)
    }

    @discardableResult
    private func fetch(
        filter targetFilter: SearchFeedFilter,
        keyword: String,
        page: Int,
        append: Bool,
        appState: AppState
    ) async -> Bool {
        do {
            var items: [JSON]
            let scopedPageType: String? = context.pageType.isEmpty ? nil : context.pageType
            let scopedPageParam: String? = context.pageParam.isEmpty ? nil : context.pageParam

            if usesBoardKeywordFallback {
                let expandedQuery = context.title.isEmpty ? keyword : "\(context.title) \(keyword)"
                items = try await API.search(
                    keyword: expandedQuery,
                    type: "feed",
                    feedType: targetFilter.rawValue,
                    sort: sortOrder.apiSortValue,
                    page: page,
                    isStrict: sortOrder.isStrict
                )
            } else {
                items = try await API.search(
                    keyword: keyword,
                    type: "feed",
                    feedType: targetFilter.rawValue,
                    sort: sortOrder.apiSortValue,
                    page: page,
                    isStrict: sortOrder.isStrict,
                    pageType: scopedPageType,
                    pageParam: scopedPageParam
                )
                if items.isEmpty && page == 1 && context.kind == .board && !context.title.isEmpty {
                    let expandedQuery = "\(context.title) \(keyword)"
                    let fallback = (try? await API.search(
                        keyword: expandedQuery,
                        type: "feed",
                        feedType: targetFilter.rawValue,
                        sort: sortOrder.apiSortValue,
                        page: 1,
                        isStrict: sortOrder.isStrict
                    )) ?? []
                    if !fallback.isEmpty {
                        usesBoardKeywordFallback = true
                        items = fallback
                    }
                }
            }

            guard submittedKeyword == keyword else { return false }
            let parsed = API.rows(from: items)
            if !parsed.isEmpty {
                ImagePipeline.shared.preheatRows(parsed, from: -1)
            }
            if append {
                let existing = rowsByFilter[targetFilter] ?? []
                var seen = Set(existing.map(\.id))
                let unique = parsed.filter { seen.insert($0.id).inserted }
                withAnimation(.smooth(duration: 0.24)) {
                    rowsByFilter[targetFilter] = existing + unique
                }
                hasMoreByFilter[targetFilter] = !unique.isEmpty
            } else {
                withAnimation(.smooth(duration: 0.24)) {
                    rowsByFilter[targetFilter] = parsed
                }
                hasMoreByFilter[targetFilter] = !parsed.isEmpty
            }
            pageByFilter[targetFilter] = page
            return true
        } catch {
            _ = await appState.handleAPIError(error)
            return false
        }
    }
}
