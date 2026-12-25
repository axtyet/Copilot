import CoolapkKit
import Foundation
import SwiftUI

private struct ZoomNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

private struct SuppressMediaTapKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

public typealias MediaOpenAction = @MainActor @Sendable ([FeedMedia], Int, String?) -> Void

private struct MediaOpenActionKey: EnvironmentKey {
    static let defaultValue: MediaOpenAction? = nil
}

private struct OledPureBlackKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

public extension EnvironmentValues {
    var zoomNamespace: Namespace.ID? {
        get { self[ZoomNamespaceKey.self] }
        set { self[ZoomNamespaceKey.self] = newValue }
    }

    var suppressMediaTap: Bool {
        get { self[SuppressMediaTapKey.self] }
        set { self[SuppressMediaTapKey.self] = newValue }
    }

    var mediaOpenAction: MediaOpenAction? {
        get { self[MediaOpenActionKey.self] }
        set { self[MediaOpenActionKey.self] = newValue }
    }

    var oledPureBlack: Bool {
        get { self[OledPureBlackKey.self] }
        set { self[OledPureBlackKey.self] = newValue }
    }
}

public struct C001PageBackgroundModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.oledPureBlack) private var oledPureBlack

    public func body(content: Content) -> some View {
        let bg: Color = (colorScheme == .dark && oledPureBlack)
            ? .black
            : Color(.systemGroupedBackground)
        content.background(bg.ignoresSafeArea())
    }
}

public struct C001CardStyleModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    public func body(content: Content) -> some View {
        content
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.05),
                        lineWidth: 0.6
                    )
            }
    }
}

public struct C001NestedSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    public func body(content: Content) -> some View {
        content
            .background(
                Color(.tertiarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.04),
                        lineWidth: 0.5
                    )
            }
    }
}

public extension View {
    @ViewBuilder
    func applyZoomSource(id: String?, in namespace: Namespace.ID?, cornerRadius: CGFloat? = nil) -> some View {
        if let id, let namespace {
            if let cornerRadius {
                self.matchedTransitionSource(id: id, in: namespace) { configuration in
                    configuration
                        .background(Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                }
            } else {
                self.matchedTransitionSource(id: id, in: namespace)
            }
        } else {
            self
        }
    }

    @ViewBuilder
    func applyZoomCapsuleSource(id: String?, in namespace: Namespace.ID?) -> some View {
        if let id, let namespace {
            self
                .padding(3)
                .matchedTransitionSource(id: id, in: namespace)
                .padding(-3)
        } else {
            self
        }
    }

    @ViewBuilder
    func applyZoomTransition(sourceID: String?, in namespace: Namespace.ID?) -> some View {
        if let sourceID, let namespace {
            self.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
        } else {
            self
        }
    }

    func c001CardStyle(cornerRadius: CGFloat = 16) -> some View {
        modifier(C001CardStyleModifier(cornerRadius: cornerRadius))
    }

    func c001NestedSurface(cornerRadius: CGFloat = 12) -> some View {
        modifier(C001NestedSurfaceModifier(cornerRadius: cornerRadius))
    }

    func c001PageBackground() -> some View {
        modifier(C001PageBackgroundModifier())
    }

    func c001NativeTopBar() -> some View {
        self.scrollEdgeEffectStyle(.soft, for: .top)
    }
}

public enum RootTab: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case home = "home"
    case partition = "partition"
    case follow = "follow"
    case swipe = "swipe"
    case profile = "profile"
    case search = "search"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .home: return "首页"
        case .partition: return "分区"
        case .follow: return "关注"
        case .swipe: return "刷动态"
        case .profile: return "我的"
        case .search: return "搜索"
        }
    }

    public var systemImage: String {
        switch self {
        case .home: return "house"
        case .partition: return "square.grid.2x2"
        case .follow: return "person.2"
        case .swipe: return "rectangle.stack"
        case .profile: return "person.crop.circle"
        case .search: return "magnifyingglass"
        }
    }
}

public struct RootTabConfiguration: Codable, Equatable, Sendable {
    public static let defaultOrder: [RootTab] = [
        .home,
        .partition,
        .swipe,
        .profile,
        .search,
        .follow
    ]
    public static let defaultHidden: Set<RootTab> = [.follow]
    public static let requiredTabs: Set<RootTab> = [.home, .profile, .search]
    public static let maxVisibleCount: Int = 5

    public var order: [RootTab]
    public var hidden: Set<RootTab>

    public init(
        order: [RootTab] = RootTabConfiguration.defaultOrder,
        hidden: Set<RootTab> = RootTabConfiguration.defaultHidden
    ) {
        var resolved: [RootTab] = []
        for tab in order where Self.defaultOrder.contains(tab) && !resolved.contains(tab) {
            resolved.append(tab)
        }
        for tab in Self.defaultOrder where !resolved.contains(tab) {
            resolved.append(tab)
        }
        self.order = resolved

        // Required tabs (.home, .profile, .search) can never be hidden.
        var cleanHidden = hidden.subtracting(Self.requiredTabs)
        // Enforce maximum 5 visible tabs so iOS never collapses the bottom bar into a broken "More" tab.
        var visibleCount = 0
        for tab in resolved {
            if Self.requiredTabs.contains(tab) {
                visibleCount += 1
            }
        }
        for tab in resolved where !Self.requiredTabs.contains(tab) {
            if !cleanHidden.contains(tab) {
                if visibleCount < Self.maxVisibleCount {
                    visibleCount += 1
                } else {
                    cleanHidden.insert(tab)
                }
            }
        }
        self.hidden = cleanHidden
    }

    public var visibleTabs: [RootTab] {
        Array(order.filter { !hidden.contains($0) }.prefix(Self.maxVisibleCount))
    }
}

public struct ScopedSearchContext: Hashable, Codable, Sendable {
    public enum Kind: String, Hashable, Codable, Sendable {
        case topic
        case product
        case app
        case dyh
        case board
        case user

        public var scopeLabel: String {
            switch self {
            case .topic: return "话题"
            case .product: return "数码"
            case .app: return "应用"
            case .dyh: return "看看号"
            case .board: return "板块"
            case .user: return "用户"
            }
        }
    }

    public let kind: Kind
    public let title: String
    public let pageType: String
    public let pageParam: String
    public let boardLink: String

    public init(
        kind: Kind,
        title: String,
        pageType: String,
        pageParam: String,
        boardLink: String = ""
    ) {
        self.kind = kind
        self.title = title
        self.pageType = pageType
        self.pageParam = pageParam
        self.boardLink = boardLink
    }

    public static func board(link: String, title: String) -> ScopedSearchContext {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedLink = link.hasPrefix("#/") ? String(link.dropFirst(1)) : link
        let comp = URLComponents(string: normalizedLink)
            ?? normalizedLink.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap(URLComponents.init(string:))
        let queryItems = comp?.queryItems ?? []

        func queryValue(_ names: [String]) -> String? {
            for name in names {
                if let val = queryItems.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.value?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !val.isEmpty {
                    return val
                }
            }
            return nil
        }

        if let tagParam = queryValue(["tag"]) {
            return ScopedSearchContext(
                kind: .board,
                title: cleanTitle.isEmpty ? TopicItem.cleanTitle(tagParam) : cleanTitle,
                pageType: "tag",
                pageParam: TopicItem.cleanTitle(tagParam),
                boardLink: link
            )
        }
        if normalizedLink.lowercased().contains("/product/"),
           let pid = queryValue(["id", "productId", "product_id"]) {
            return ScopedSearchContext(
                kind: .board,
                title: cleanTitle.isEmpty ? "数码板块" : cleanTitle,
                pageType: "product_phone",
                pageParam: pid,
                boardLink: link
            )
        }
        let fallbackParam = cleanTitle.isEmpty ? (FeedLink.inferredPageTitle(from: link) ?? "") : cleanTitle
        return ScopedSearchContext(
            kind: .board,
            title: cleanTitle.isEmpty ? fallbackParam : cleanTitle,
            pageType: "tag",
            pageParam: fallbackParam,
            boardLink: link
        )
    }
}

public enum AppRoute: Hashable, Sendable {
    case feed(id: String, initial: FeedItem? = nil, transitionID: String? = nil, scrollToComments: Bool = false)
    case user(uid: String, initialUsername: String? = nil, initialAvatar: String? = nil, transitionID: String? = nil, initialTab: String? = nil)
    case topic(tag: String, transitionID: String? = nil)
    case product(id: String, initialTitle: String? = nil, transitionID: String? = nil)
    case app(id: String, initialTitle: String? = nil, transitionID: String? = nil)
    case collection(id: String, initialTitle: String? = nil, transitionID: String? = nil)
    case album(id: String, initialTitle: String? = nil, transitionID: String? = nil)
    case dyh(id: String, initialTitle: String? = nil, transitionID: String? = nil)
    case event(id: String, initial: EventItem? = nil, transitionID: String? = nil)
    case page(link: String, title: String, transitionID: String? = nil)
    case scopedSearch(context: ScopedSearchContext, transitionID: String? = nil)
    case partitionHub(transitionID: String? = nil)
    case followFeed(transitionID: String? = nil)
    case productCategoryBrowser(initialCategory: String? = nil, transitionID: String? = nil)
    case coolpic(tag: String, transitionID: String? = nil)
    case messages
    case chat(ukey: String, uid: String, username: String, avatar: String, transitionID: String? = nil)
    case history(transitionID: String? = nil)
    case favorites(transitionID: String? = nil)
    case localFollowList(transitionID: String? = nil)
    case myRecentVisits(transitionID: String? = nil)
    case myLikes(transitionID: String? = nil)
    case myReplies(transitionID: String? = nil)
    case accounts(transitionID: String? = nil)
    case settings(transitionID: String? = nil)
    case contentFilterSettings(transitionID: String? = nil)
    case blacklist(isTopic: Bool, transitionID: String? = nil)
    case deviceIdentity(transitionID: String? = nil)
    case protocolParams(transitionID: String? = nil)
    case about(transitionID: String? = nil)
    case web(url: URL, transitionID: String? = nil)

    public var transitionID: String? {
        switch self {
        case let .feed(_, _, id, _),
             let .user(_, _, _, id, _),
             let .topic(_, id),
             let .product(_, _, id),
             let .app(_, _, id),
             let .collection(_, _, id),
             let .album(_, _, id),
             let .dyh(_, _, id),
             let .event(_, _, id),
             let .page(_, _, id),
             let .scopedSearch(_, id),
             let .partitionHub(id),
             let .followFeed(id),
             let .productCategoryBrowser(_, id),
             let .coolpic(_, id),
             let .chat(_, _, _, _, id),
             let .history(id),
             let .favorites(id),
             let .localFollowList(id),
             let .myRecentVisits(id),
             let .myLikes(id),
             let .myReplies(id),
             let .accounts(id),
             let .settings(id),
             let .contentFilterSettings(id),
             let .blacklist(_, id),
             let .deviceIdentity(id),
             let .protocolParams(id),
             let .about(id),
             let .web(_, id):
            return id
        case .messages:
            return nil
        }
    }

    public func withTransitionID(_ id: String?) -> AppRoute {
        switch self {
        case let .feed(fid, initial, _, scrollToComments):
            return .feed(id: fid, initial: initial, transitionID: id, scrollToComments: scrollToComments)
        case let .user(uid, name, avatar, _, tab): return .user(uid: uid, initialUsername: name, initialAvatar: avatar, transitionID: id, initialTab: tab)
        case let .topic(tag, _): return .topic(tag: tag, transitionID: id)
        case let .product(pid, title, _): return .product(id: pid, initialTitle: title, transitionID: id)
        case let .app(aid, title, _): return .app(id: aid, initialTitle: title, transitionID: id)
        case let .collection(cid, title, _): return .collection(id: cid, initialTitle: title, transitionID: id)
        case let .album(aid, title, _): return .album(id: aid, initialTitle: title, transitionID: id)
        case let .dyh(did, title, _): return .dyh(id: did, initialTitle: title, transitionID: id)
        case let .event(eid, initial, _): return .event(id: eid, initial: initial, transitionID: id)
        case let .page(link, title, _): return .page(link: link, title: title, transitionID: id)
        case let .scopedSearch(context, _): return .scopedSearch(context: context, transitionID: id)
        case .partitionHub: return .partitionHub(transitionID: id)
        case .followFeed: return .followFeed(transitionID: id)
        case let .productCategoryBrowser(initialCategory, _): return .productCategoryBrowser(initialCategory: initialCategory, transitionID: id)
        case let .coolpic(tag, _): return .coolpic(tag: tag, transitionID: id)
        case .messages: return .messages
        case let .chat(ukey, uid, username, avatar, _): return .chat(ukey: ukey, uid: uid, username: username, avatar: avatar, transitionID: id)
        case .history: return .history(transitionID: id)
        case .favorites: return .favorites(transitionID: id)
        case .localFollowList: return .localFollowList(transitionID: id)
        case .myRecentVisits: return .myRecentVisits(transitionID: id)
        case .myLikes: return .myLikes(transitionID: id)
        case .myReplies: return .myReplies(transitionID: id)
        case .accounts: return .accounts(transitionID: id)
        case .settings: return .settings(transitionID: id)
        case .contentFilterSettings: return .contentFilterSettings(transitionID: id)
        case let .blacklist(isTopic, _): return .blacklist(isTopic: isTopic, transitionID: id)
        case .deviceIdentity: return .deviceIdentity(transitionID: id)
        case .protocolParams: return .protocolParams(transitionID: id)
        case .about: return .about(transitionID: id)
        case let .web(url, _): return .web(url: url, transitionID: id)
        }
    }

    public static func from(feedLink: FeedLink, preferredTitle: String? = nil, transitionID: String? = nil) -> AppRoute {
        let cleanTitle = preferredTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleArg = (cleanTitle?.isEmpty == false) ? cleanTitle : nil
        switch feedLink {
        case let .topic(tag): return .topic(tag: tag, transitionID: transitionID)
        case let .user(uid): return .user(uid: uid, transitionID: transitionID)
        case let .feed(id): return .feed(id: id, transitionID: transitionID)
        case let .product(id): return .product(id: id, initialTitle: titleArg, transitionID: transitionID)
        case let .app(id): return .app(id: id, initialTitle: titleArg, transitionID: transitionID)
        case let .collection(id): return .collection(id: id, initialTitle: titleArg, transitionID: transitionID)
        case let .album(id): return .album(id: id, initialTitle: titleArg, transitionID: transitionID)
        case let .dyh(id): return .dyh(id: id, initialTitle: titleArg, transitionID: transitionID)
        case let .event(id): return .event(id: id, transitionID: transitionID)
        case let .question(id): return .feed(id: id, transitionID: transitionID)
        case let .vote(id): return .feed(id: id, transitionID: transitionID)
        case let .page(link):
            if link.lowercased().contains("/product/categorylist") {
                let queryTitle: String? = {
                    guard let comp = URLComponents(string: link),
                          let items = comp.queryItems else { return nil }
                    for key in ["title", "category", "name", "tab", "id", "categoryId"] {
                        if let val = items.first(where: { $0.name.caseInsensitiveCompare(key) == .orderedSame })?.value?
                            .trimmingCharacters(in: .whitespacesAndNewlines),
                           !val.isEmpty {
                            return val
                        }
                    }
                    return nil
                }()
                let initialCat = titleArg ?? queryTitle
                return .productCategoryBrowser(initialCategory: initialCat, transitionID: transitionID)
            }
            let resolvedTitle = titleArg
                ?? FeedLink.inferredPageTitle(from: link)
                ?? "列表"
            return .page(link: link, title: resolvedTitle, transitionID: transitionID)
        case let .web(url): return .web(url: url, transitionID: transitionID)
        }
    }
}

public struct VideoPlayerPresentation: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let url: URL
    public let title: String
    public let sourceID: String?

    public init(url: URL, title: String = "", sourceID: String? = nil) {
        self.url = url
        self.title = title
        self.sourceID = sourceID
    }
}

public struct ChatMediaContext: Hashable, Sendable {
    public let messageID: String?
    public let rawRequestURL: String
    public let localImageData: Data?

    public init(messageID: String? = nil, rawRequestURL: String, localImageData: Data? = nil) {
        self.messageID = messageID
        self.rawRequestURL = rawRequestURL
        self.localImageData = localImageData
    }
}

public struct MediaViewerPresentation: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let items: [FeedMedia]
    public let initialIndex: Int
    public let sourcePrefix: String?
    public let chatContextsByIndex: [Int: ChatMediaContext]

    public init(
        items: [FeedMedia],
        initialIndex: Int = 0,
        sourcePrefix: String? = nil,
        chatContextsByIndex: [Int: ChatMediaContext] = [:]
    ) {
        self.items = items
        self.initialIndex = max(0, min(initialIndex, max(0, items.count - 1)))
        self.sourcePrefix = sourcePrefix
        self.chatContextsByIndex = chatContextsByIndex
    }

    public func sourceID(at index: Int) -> String? {
        sourcePrefix.map { "\($0)-\(index)" }
    }
}

public enum ComposeTargetKind: String, Hashable, Sendable {
    case tag
    case product = "product_phone"
    case apk
    case question
    case dyh
}

public struct ComposeTargetContext: Hashable, Sendable {
    public var kind: ComposeTargetKind?
    public var id: String
    public var title: String
    public var logo: String
    public var subTabs: [ProductSubTabMetadata]
    public var defaultSubTabID: String
    public var defaultSubTabTitle: String
    public var allowRating: Bool
    public var preferredPublishKind: FeedPublishKind
    public var defaultTags: [String]
    public var defaultDyhID: String
    public var defaultDyhTitle: String
    public var ershouTypeID: String
    public var ershouProductID: String
    public var questionID: String
    public var questionTitle: String

    public init(
        kind: ComposeTargetKind? = nil,
        id: String = "",
        title: String = "",
        logo: String = "",
        subTabs: [ProductSubTabMetadata] = [],
        defaultSubTabID: String = "",
        defaultSubTabTitle: String = "",
        allowRating: Bool = false,
        preferredPublishKind: FeedPublishKind = .feed,
        defaultTags: [String] = [],
        defaultDyhID: String = "",
        defaultDyhTitle: String = "",
        ershouTypeID: String = "",
        ershouProductID: String = "",
        questionID: String = "",
        questionTitle: String = ""
    ) {
        self.kind = kind
        self.id = id
        self.title = title
        self.logo = logo
        self.subTabs = subTabs
        self.defaultSubTabID = defaultSubTabID
        self.defaultSubTabTitle = defaultSubTabTitle
        self.allowRating = allowRating
        self.preferredPublishKind = preferredPublishKind
        self.defaultTags = defaultTags
        self.defaultDyhID = defaultDyhID
        self.defaultDyhTitle = defaultDyhTitle
        self.ershouTypeID = ershouTypeID
        self.ershouProductID = ershouProductID
        self.questionID = questionID
        self.questionTitle = questionTitle
    }
}

public enum ComposeContextResolver: Sendable {
    public static func forTopic(
        tag: String,
        topic: TopicItem?,
        activeTab: HomeSection?,
        allTabs: [HomeSection]
    ) -> ComposeTargetContext {
        let baseTag = TopicItem.cleanTitle((topic?.title.isEmpty == false ? topic!.title : tag))
        var resolvedTag = baseTag
        var extraTags: [String] = []
        var preferredKind: FeedPublishKind = .feed

        if let tab = activeTab {
            let params = queryParams(from: tab.url)
            if let fabNode = params["fabTargetNode"],
               let subTopic = parseTopicNodeName(from: fabNode),
               subTopic != baseTag {
                resolvedTag = subTopic
            } else if let explicitTag = params["tag"].map(TopicItem.cleanTitle),
                      !explicitTag.isEmpty,
                      explicitTag != baseTag,
                      isSubTopicURL(tab.url) {
                resolvedTag = explicitTag
            } else if let filterTag = params["filterTag"].map(TopicItem.cleanTitle),
                      !filterTag.isEmpty,
                      filterTag != baseTag {
                extraTags.append(filterTag)
            }

            if isRatingTab(title: tab.title, url: tab.url) {
                preferredKind = .rating
            } else if isArticleTab(title: tab.title, url: tab.url) {
                preferredKind = .article
            } else if isErshouTab(title: tab.title, url: tab.url) {
                preferredKind = .ershou
            }
        }

        let canRate = (topic?.allowRate == true)
            || (topic?.openRate == true)
            || allTabs.contains(where: { isRatingTab(title: $0.title, url: $0.url) })
            || preferredKind == .rating

        let resolvedTopicID: String = {
            if resolvedTag == baseTag,
               let tid = topic?.id.trimmingCharacters(in: .whitespacesAndNewlines),
               !tid.isEmpty,
               !tid.hasPrefix("topic-"),
               tid.allSatisfy(\.isNumber) {
                return tid
            }
            return resolvedTag
        }()

        return ComposeTargetContext(
            kind: resolvedTag.isEmpty ? nil : .tag,
            id: resolvedTopicID,
            title: resolvedTag,
            logo: topic?.logo ?? "",
            allowRating: canRate,
            preferredPublishKind: preferredKind,
            defaultTags: extraTags,
            ershouProductID: topic?.bindProductID ?? ""
        )
    }

    public static func forProduct(
        productID: String,
        initialTitle: String?,
        product: ProductItem?,
        selectedChipTitle: String,
        selectedChipID: String
    ) -> ComposeTargetContext {
        let resolvedID = (product?.id.isEmpty == false && product?.id != "0") ? product!.id : productID
        let resolvedTitle = (product?.title.isEmpty == false ? product!.title : (initialTitle ?? ""))
        let params = queryParams(from: selectedChipID)

        if let fabNode = params["fabTargetNode"],
           let subTopic = parseTopicNodeName(from: fabNode) {
            return ComposeTargetContext(
                kind: .tag,
                id: subTopic,
                title: subTopic,
                logo: product?.logo ?? "",
                allowRating: product?.allowRate ?? false,
                preferredPublishKind: .feed,
                ershouProductID: resolvedID
            )
        }

        if let explicitTag = params["tag"].map(TopicItem.cleanTitle),
           !explicitTag.isEmpty,
           isSubTopicURL(selectedChipID),
           !selectedChipID.lowercased().contains("product/feedlist"),
           !selectedChipID.lowercased().contains("productfeedlist") {
            return ComposeTargetContext(
                kind: .tag,
                id: explicitTag,
                title: explicitTag,
                logo: product?.logo ?? "",
                allowRating: product?.allowRate ?? false,
                preferredPublishKind: .feed,
                ershouProductID: resolvedID
            )
        }

        var matchedSubTabID = ""
        var matchedSubTabTitle = ""
        let subTabs = product?.subTabs ?? []
        let urlSubID = params["sub_id"] ?? params["tsubid"] ?? ""
        if ["1", "2", "3", "4", "5", "6"].contains(urlSubID) {
            matchedSubTabID = urlSubID
            matchedSubTabTitle = subTabs.first(where: { $0.pageName == urlSubID })?.title ?? selectedChipTitle
        } else if let byTitle = subTabs.first(where: { $0.title == selectedChipTitle && ["1", "2", "3", "4", "5", "6"].contains($0.pageName) }) {
            matchedSubTabID = byTitle.pageName
            matchedSubTabTitle = byTitle.title
        }

        var preferredKind: FeedPublishKind = .feed
        if isRatingTab(title: selectedChipTitle, url: selectedChipID) {
            preferredKind = .rating
        } else if isArticleTab(title: selectedChipTitle, url: selectedChipID) {
            preferredKind = .article
        } else if isErshouTab(title: selectedChipTitle, url: selectedChipID) {
            preferredKind = .ershou
        }

        return ComposeTargetContext(
            kind: resolvedID.isEmpty ? nil : .product,
            id: resolvedID,
            title: resolvedTitle,
            logo: product?.logo ?? "",
            subTabs: subTabs,
            defaultSubTabID: matchedSubTabID,
            defaultSubTabTitle: matchedSubTabTitle,
            allowRating: product?.allowRate ?? true,
            preferredPublishKind: preferredKind,
            ershouProductID: resolvedID
        )
    }

    public static func forApp(appID: String, initialTitle: String?, app: AppItem?) -> ComposeTargetContext {
        let resolvedID = (app?.id.isEmpty == false && app?.id != "0") ? app!.id : appID
        let resolvedTitle = (app?.title.isEmpty == false ? app!.title : (initialTitle ?? "应用"))
        return ComposeTargetContext(
            kind: resolvedID.isEmpty ? nil : .apk,
            id: resolvedID,
            title: resolvedTitle,
            logo: app?.logo ?? "",
            allowRating: app?.allowRating ?? false,
            preferredPublishKind: .comment
        )
    }

    public static func forDyh(dyhID: String, initialTitle: String?, dyh: DyhItem?) -> ComposeTargetContext {
        let resolvedID = (dyh?.id.isEmpty == false && dyh?.id != "0") ? dyh!.id : dyhID
        let resolvedTitle = (dyh?.title.isEmpty == false ? dyh!.title : (initialTitle ?? ""))
        return ComposeTargetContext(
            preferredPublishKind: .feed,
            defaultDyhID: resolvedID,
            defaultDyhTitle: resolvedTitle
        )
    }

    public static func forCoolPic(tag: String) -> ComposeTargetContext {
        let clean = TopicItem.cleanTitle(tag)
        let targetTag = (clean.isEmpty || clean == "全部") ? "酷图" : clean
        return ComposeTargetContext(
            kind: .tag,
            id: targetTag,
            title: targetTag,
            preferredPublishKind: .feed
        )
    }

    public static func forQuestion(id: String, title: String) -> ComposeTargetContext {
        ComposeTargetContext(
            preferredPublishKind: .answer,
            questionID: id,
            questionTitle: title
        )
    }

    public static func forHomeTab(tab: HomeTabType, selectedSubCategory: HomeSection?) -> ComposeTargetContext? {
        if let selectedSubCategory,
           let pageCtx = forPage(
               link: selectedSubCategory.url,
               pageTitle: selectedSubCategory.title,
               activeTab: selectedSubCategory,
               metadata: nil
           ) {
            return pageCtx
        }
        switch tab {
        case .coolpic:
            return forCoolPic(tag: selectedSubCategory?.title ?? "酷图")
        case .secondHand:
            return ComposeTargetContext(preferredPublishKind: .ershou)
        default:
            return nil
        }
    }

    public static func forPage(
        link: String,
        pageTitle: String,
        activeTab: HomeSection?,
        metadata: PagePublishMetadata?
    ) -> ComposeTargetContext? {
        let activeURL = (activeTab?.url.isEmpty == false ? activeTab!.url : link)
        let params = queryParams(from: activeURL)
        let preferredErshou = (metadata?.isErshouPage == true)
            || isErshouTab(title: activeTab?.title ?? pageTitle, url: activeURL)
        let dyhID = [metadata?.dyhID ?? "", params["dyhId"] ?? ""].first { !$0.isEmpty } ?? ""

        let nodeCandidates = [metadata?.fabTargetNode ?? "", params["fabTargetNode"] ?? ""].filter { !$0.isEmpty }
        for node in nodeCandidates {
            if let topicName = parseTopicNodeName(from: node) {
                return ComposeTargetContext(
                    kind: .tag,
                    id: topicName,
                    title: topicName,
                    preferredPublishKind: preferredErshou ? .ershou : .feed,
                    defaultDyhID: dyhID
                )
            }
            if let productID = parsePrefixedID(from: node, prefixes: ["product_phone-", "product-"]) {
                return ComposeTargetContext(
                    kind: .product,
                    id: productID,
                    title: pageTitle.isEmpty ? "数码产品" : pageTitle,
                    allowRating: true,
                    preferredPublishKind: preferredErshou ? .ershou : .feed,
                    defaultDyhID: dyhID,
                    ershouProductID: productID
                )
            }
            if let apkID = parsePrefixedID(from: node, prefixes: ["apk-"]) {
                return ComposeTargetContext(
                    kind: .apk,
                    id: apkID,
                    title: pageTitle.isEmpty ? "应用" : pageTitle,
                    preferredPublishKind: .comment,
                    defaultDyhID: dyhID
                )
            }
        }

        if let fabURL = metadata?.fabURL, !fabURL.isEmpty,
           let linkTarget = FeedLink.resolve(fabURL) {
            if case let .topic(tag) = linkTarget {
                let clean = TopicItem.cleanTitle(tag)
                if !clean.isEmpty {
                    return ComposeTargetContext(kind: .tag, id: clean, title: clean, preferredPublishKind: preferredErshou ? .ershou : .feed, defaultDyhID: dyhID)
                }
            } else if case let .product(pid) = linkTarget {
                return ComposeTargetContext(kind: .product, id: pid, title: pageTitle, allowRating: true, preferredPublishKind: preferredErshou ? .ershou : .feed, defaultDyhID: dyhID, ershouProductID: pid)
            }
        }

        let resolvedTarget = FeedLink.resolve(activeURL)
        switch resolvedTarget {
        case let .topic(tag):
            let clean = TopicItem.cleanTitle(tag)
            if !clean.isEmpty {
                return ComposeTargetContext(kind: .tag, id: clean, title: clean, preferredPublishKind: preferredErshou ? .ershou : .feed, defaultDyhID: dyhID)
            }
        case let .product(pid):
            return ComposeTargetContext(kind: .product, id: pid, title: pageTitle, allowRating: true, preferredPublishKind: preferredErshou ? .ershou : .feed, defaultDyhID: dyhID, ershouProductID: pid)
        case let .app(aid):
            return ComposeTargetContext(kind: .apk, id: aid, title: pageTitle, preferredPublishKind: .comment, defaultDyhID: dyhID)
        case let .dyh(did):
            return ComposeTargetContext(preferredPublishKind: .feed, defaultDyhID: did, defaultDyhTitle: pageTitle)
        default:
            break
        }

        let tagCandidate = [
            params["filterTag"],
            params["tag"],
            metadata?.filterTag,
            extractBoardTag(from: activeURL)
        ].compactMap { $0 }.map(TopicItem.cleanTitle).first { !$0.isEmpty && $0 != "全部" }

        if let tagCandidate {
            return ComposeTargetContext(
                kind: .tag,
                id: tagCandidate,
                title: tagCandidate,
                preferredPublishKind: preferredErshou ? .ershou : .feed,
                defaultDyhID: dyhID
            )
        }

        if let orKeywords = ([params["orTagKeywords"], metadata?.orTagKeywords].compactMap { $0 }.first { !$0.isEmpty }) {
            let firstTag = orKeywords
                .split(whereSeparator: { $0 == "," || $0 == "|" || $0 == " " })
                .map { TopicItem.cleanTitle(String($0)) }
                .first { !$0.isEmpty }
            if let firstTag {
                return ComposeTargetContext(
                    kind: .tag,
                    id: firstTag,
                    title: firstTag,
                    preferredPublishKind: preferredErshou ? .ershou : .feed,
                    defaultDyhID: dyhID
                )
            }
        }

        if preferredErshou || !dyhID.isEmpty {
            return ComposeTargetContext(
                preferredPublishKind: preferredErshou ? .ershou : .feed,
                defaultDyhID: dyhID
            )
        }

        return nil
    }

    private static func parseTopicNodeName(from rawNode: String) -> String? {
        let trimmed = rawNode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("topic-") else { return nil }
        let suffix = TopicItem.cleanTitle(String(trimmed.dropFirst("topic-".count)))
        return suffix.isEmpty ? nil : suffix
    }

    private static func parsePrefixedID(from raw: String, prefixes: [String]) -> String? {
        let lower = raw.lowercased()
        for prefix in prefixes where lower.hasPrefix(prefix) {
            let rest = String(raw.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty { return rest }
        }
        return nil
    }

    private static func extractBoardTag(from link: String) -> String? {
        guard let range = link.range(of: "/board/") else { return nil }
        let tail = String(link[range.upperBound...])
            .split(whereSeparator: { $0 == "?" || $0 == "&" || $0 == "/" })
            .first
            .map(String.init) ?? ""
        let decoded = (tail.removingPercentEncoding ?? tail).trimmingCharacters(in: .whitespacesAndNewlines)
        return decoded.isEmpty ? nil : decoded
    }

    private static func queryParams(from rawURL: String) -> [String: String] {
        var result: [String: String] = [:]
        var stack: [String] = [rawURL]
        var visited = Set<String>()
        while let current = stack.popLast(), visited.insert(current).inserted {
            let normalized = current.hasPrefix("#") ? String(current.dropFirst()) : current
            let prefixed = (normalized.contains("?") && !normalized.hasPrefix("/") && !normalized.hasPrefix("http"))
                ? "/" + normalized
                : normalized
            let comps = URLComponents(string: prefixed)
                ?? prefixed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap(URLComponents.init(string:))
            var pairs: [(String, String)] = []
            if let items = comps?.queryItems {
                pairs = items.map { ($0.name, $0.value ?? "") }
            } else if let qIndex = normalized.firstIndex(of: "?") {
                let queryPart = String(normalized[normalized.index(after: qIndex)...])
                pairs = queryPart.split(separator: "&").compactMap { entry in
                    let parts = entry.split(separator: "=", maxSplits: 1).map(String.init)
                    guard parts.count == 2 else { return nil }
                    return (parts[0].removingPercentEncoding ?? parts[0], parts[1])
                }
            }
            for (key, rawVal) in pairs {
                let val = rawVal.removingPercentEncoding ?? rawVal
                if !val.isEmpty, result[key] == nil {
                    result[key] = val
                }
                if key == "url", !val.isEmpty {
                    stack.append(val)
                }
                if key == "extraData",
                   let data = val.data(using: .utf8),
                   let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    for (k, v) in dict {
                        if let str = v as? String, !str.isEmpty, result[k] == nil {
                            result[k] = str
                        }
                    }
                }
            }
        }
        return result
    }

    private static func isSubTopicURL(_ url: String) -> Bool {
        let lower = url.lowercased()
        return lower.contains("multitagfeedlist")
            || lower.contains("tagfeedlist")
            || lower.contains("devicefeedlist")
            || lower.contains("fabtargetnode")
    }

    private static func isRatingTab(title: String, url: String) -> Bool {
        let lower = url.lowercased()
        return title.contains("评分")
            || title.contains("点评")
            || lower.contains("noderatinglist")
            || lower.contains("type=rating")
    }

    private static func isArticleTab(title: String, url: String) -> Bool {
        let lower = url.lowercased()
        return title.contains("图文") || lower.contains("feedarticle")
    }

    private static func isErshouTab(title: String, url: String) -> Bool {
        let lower = url.lowercased()
        return title.contains("二手") || title.contains("闲置") || lower.contains("ershou")
    }
}

public enum ComposeMode: Identifiable, Sendable {
    case newFeed
    case contextualFeed(ComposeTargetContext)
    case forward(FeedItem)
    case replyToFeed(feedID: String, authorName: String)
    case replyToComment(targetID: String, replyToName: String)

    public var targetContext: ComposeTargetContext? {
        if case let .contextualFeed(context) = self {
            return context
        }
        return nil
    }

    public var isNewFeed: Bool {
        switch self {
        case .newFeed, .contextualFeed: return true
        default: return false
        }
    }

    public var id: String {
        switch self {
        case .newFeed: return "newFeed"
        case let .contextualFeed(ctx):
            return "newFeed-\(ctx.kind?.rawValue ?? "none")-\(ctx.id)-\(ctx.defaultSubTabID)-\(ctx.preferredPublishKind.rawValue)-\(ctx.defaultTags.joined(separator: ","))"
        case let .forward(feed): return "forward-\(feed.id)"
        case let .replyToFeed(id, _): return "replyFeed-\(id)"
        case let .replyToComment(id, _): return "replyComment-\(id)"
        }
    }
}
