import Foundation
import Observation

enum KazumiLink: Equatable, Sendable {
    case bangumi(Int)
    case search(String)
    case library
    case history
    case downloads
    case watch(Int)
    case importRule(String)

    static func parse(_ url: URL) -> KazumiLink? {
        guard url.scheme?.lowercased() == "kazumi" else { return nil }
        if let decoded = try? KazumiRuleLink.decode(url.absoluteString), !decoded.isEmpty {
            return .importRule(decoded)
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil, components.port == nil,
              let host = components.host else { return nil }
        guard components.percentEncodedPath.removingPercentEncoding != nil,
              components.percentEncodedQuery?.removingPercentEncoding != nil
                || components.percentEncodedQuery == nil else { return nil }
        switch host.lowercased() {
        case "bangumi", "watch":
            let segments = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
            guard segments.count == 2, segments[0].isEmpty,
                  let raw = String(segments[1]).removingPercentEncoding,
                  !raw.isEmpty, raw.utf8.allSatisfy({ (48...57).contains($0) }),
                  let id = Int(raw), id > 0, String(id) == raw else { return nil }
            return host.lowercased() == "watch" ? .watch(id) : .bangumi(id)
        case "search":
            let pairs = (components.percentEncodedQuery ?? "").split(separator: "&")
            for pair in pairs {
                let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let name = String(parts[0]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding
                guard name == "query" else { continue }
                let value = parts.count == 2 ? String(parts[1]) : ""
                guard let decoded = value.replacingOccurrences(of: "+", with: " ").removingPercentEncoding else { return nil }
                let query = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
                return query.isEmpty ? nil : .search(query)
            }
            return nil
        case "library", "history", "downloads":
            guard components.path.isEmpty || components.path == "/",
                  components.query == nil, components.fragment == nil else { return nil }
            switch host.lowercased() {
            case "library": return .library
            case "history": return .history
            default: return .downloads
            }
        default:
            return nil
        }
    }
}

enum AppDestination: String, CaseIterable, Identifiable, Hashable, Sendable {
    case popular
    case timeline
    case collect
    case my

    var id: String { rawValue }

    var title: String {
        switch self {
        case .popular: String(localized: "推荐")
        case .timeline: String(localized: "时间表")
        case .collect: String(localized: "追番")
        case .my: String(localized: "我的")
        }
    }

    var symbolName: String {
        switch self {
        case .popular: "house"
        case .timeline: "calendar"
        case .collect: "heart"
        case .my: "person.crop.circle"
        }
    }

    static func from(startupPage: String) -> AppDestination {
        let trimmed = startupPage.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let component = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        switch component.lowercased() {
        case "timeline": return .timeline
        case "collect": return .collect
        case "my": return .my
        default: return .popular
        }
    }
}

enum AppRoute: Hashable, Sendable {
    case bangumiInfo(bangumiID: Int, zoom: Bool = true)
    case search(keyword: String)
    case popularList(PopularListSource)
    case webSearchHistory
    case imageSearch(onPick: @MainActor @Sendable (String) -> Void)
    case player(
        bangumiID: Int,
        episode: Int,
        source: PlaybackSource?,
        resumeRoad: Int?,
        resumeFromHistory: Bool,
        resumeRule: String?
    )

    static func player(bangumiID: Int, episode: Int) -> AppRoute {
        .player(
            bangumiID: bangumiID,
            episode: episode,
            source: nil,
            resumeRoad: nil,
            resumeFromHistory: false,
            resumeRule: nil
        )
    }

    case pluginEditor(ruleID: String?)
    case pluginTest(ruleID: String)
    case pluginList
    case pluginShop
    case history
    case download
    case settings
    case about
    case logs
    case danmakuShield
    case syncBackup
    case storage
    case notificationSettings
    case playerSettings
    case danmakuSettings
    case themeSettings
    case networkSettings
    case updateSettings
    case downloadSettings
    case changelog
    case bangumiSources(bangumiID: Int)
}

extension AppRoute {
    static func == (lhs: AppRoute, rhs: AppRoute) -> Bool {
        lhs.kind == rhs.kind && lhs.associatedValuesEqual(rhs)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        hashAssociatedValues(into: &hasher)
    }

    var kind: Int {
        switch self {
        case .bangumiInfo: 0
        case .search: 1
        case .webSearchHistory: 2
        case .imageSearch: 3
        case .player: 4
        case .pluginEditor: 5
        case .pluginList: 15
        case .pluginShop: 6
        case .pluginTest: 20
        case .history: 7
        case .download: 8
        case .settings: 9
        case .about: 10
        case .logs: 11
        case .danmakuShield: 12
        case .syncBackup: 21
        case .storage: 16
        case .notificationSettings: 17
        case .playerSettings: 18
        case .danmakuSettings: 19
        case .themeSettings: 22
        case .networkSettings: 24
        case .updateSettings: 25
        case .downloadSettings: 26
        case .changelog: 27
        case .popularList: 28
        case .bangumiSources: 29
        }
    }

    private func associatedValuesEqual(_ other: AppRoute) -> Bool {
        switch (self, other) {
        case let (.bangumiInfo(lhsID, lhsZoom), .bangumiInfo(rhsID, rhsZoom)):
            lhsID == rhsID && lhsZoom == rhsZoom
        case let (.bangumiSources(lhsID), .bangumiSources(rhsID)):
            lhsID == rhsID
        case let (.search(lhs), .search(rhs)):
            lhs == rhs
        case (.webSearchHistory, .webSearchHistory):
            true
        case (.imageSearch, .imageSearch):
            true
        case let (.player(lhsID, lhsEpisode, lhsSource, lhsRoad, lhsResume, lhsRule),
                  .player(rhsID, rhsEpisode, rhsSource, rhsRoad, rhsResume, rhsRule)):
            lhsID == rhsID && lhsEpisode == rhsEpisode && lhsSource == rhsSource
                && lhsRoad == rhsRoad && lhsResume == rhsResume && lhsRule == rhsRule
        case let (.pluginEditor(lhs), .pluginEditor(rhs)):
            lhs == rhs
        case let (.pluginTest(lhs), .pluginTest(rhs)):
            lhs == rhs
        case let (.popularList(lhs), .popularList(rhs)):
            lhs == rhs
        case (.pluginShop, .pluginShop),
             (.pluginList, .pluginList),
             (.history, .history),
             (.download, .download),
             (.settings, .settings),
             (.about, .about),
             (.logs, .logs),
             (.danmakuShield, .danmakuShield),
             (.syncBackup, .syncBackup),
             (.storage, .storage),
             (.notificationSettings, .notificationSettings),
             (.playerSettings, .playerSettings),
             (.danmakuSettings, .danmakuSettings),
             (.themeSettings, .themeSettings),
             (.networkSettings, .networkSettings),
             (.updateSettings, .updateSettings),
             (.downloadSettings, .downloadSettings),
             (.changelog, .changelog):
            true
        default:
            false
        }
    }

    private func hashAssociatedValues(into hasher: inout Hasher) {
        switch self {
        case .bangumiInfo(let bangumiID, let zoom):
            hasher.combine(bangumiID)
            hasher.combine(zoom)
        case .bangumiSources(let bangumiID):
            hasher.combine(bangumiID)
        case .search(let keyword):
            hasher.combine(keyword)
        case .player(
            let bangumiID,
            let episode,
            let source,
            let resumeRoad,
            let resumeFromHistory,
            let resumeRule
        ):
            hasher.combine(bangumiID)
            hasher.combine(episode)
            hasher.combine(source)
            hasher.combine(resumeRoad)
            hasher.combine(resumeFromHistory)
            hasher.combine(resumeRule)
        case .pluginEditor(let ruleID):
            hasher.combine(ruleID)
        case .pluginTest(let ruleID):
            hasher.combine(ruleID)
        case .popularList(let source):
            hasher.combine(source)
        case .webSearchHistory,
             .imageSearch,
             .pluginShop,
             .pluginList,
             .history,
             .download,
             .settings,
             .about,
             .logs,
             .danmakuShield,
             .syncBackup,
             .storage,
             .notificationSettings,
             .playerSettings,
             .danmakuSettings,
             .themeSettings,
             .networkSettings,
             .updateSettings,
             .downloadSettings,
             .changelog:
            break
        }
    }
}

struct PlaybackSource: Hashable, Sendable {
    var pluginName: String
    var itemName: String
    var detailURL: String
    var directMediaURL: String?
}


@MainActor
@Observable
final class AppRouter {
    var selectedDestination: AppDestination = .popular

    var isShowingThemeColorSheet = false

    var popularPath: [AppRoute] = []
    var timelinePath: [AppRoute] = []
    var collectPath: [AppRoute] = []
    var myPath: [AppRoute] = []

    private(set) var externalNavigationRevision: UInt = 0
    private(set) var externalModalDismissalRevision: UInt = 0
    private(set) var pendingExternalLink: KazumiLink?
    var pendingSearchKeyword: String?
    private(set) var externalRequestRevision: UInt = 0
    var isRootMounted = false
    var externalNavigationDeferralCount = 0
    @ObservationIgnored var onExternalNavigationRequested: (() -> Void)?

    static weak var activeInstance: AppRouter?
    static var pendingFromIntent: KazumiLink?

    static func openFromIntent(_ link: KazumiLink) {
        if let active = activeInstance {
            active.open(link)
        } else {
            pendingFromIntent = link
        }
    }

    @discardableResult
    func openURL(_ url: URL) -> Bool {
        guard let link = KazumiLink.parse(url) else { return false }
        open(link)
        return true
    }

    func open(_ link: KazumiLink) {
        externalRequestRevision &+= 1
        pendingExternalLink = link
        onExternalNavigationRequested?()
    }

    func beginExternalNavigation() {
        externalNavigationRevision &+= 1
    }

    func externalModalsDidDismiss() {
        externalModalDismissalRevision &+= 1
    }

    var pendingImportRule: String?

    func prepareExternalNavigation() -> AppDestination? {
        guard let link = pendingExternalLink else { return nil }
        let target: AppDestination
        switch link {
        case .library: target = .collect
        case .history, .downloads: target = .my
        case .bangumi, .search, .watch, .importRule: target = selectedDestination
        }
        for destination in AppDestination.allCases {
            let routes = path(for: destination)
            if destination == target {
                setPath([], for: destination)
            } else if let index = routes.firstIndex(where: {
                if case .player = $0 { return true }
                return false
            }) {
                setPath(Array(routes.prefix(index)), for: destination)
            }
        }
        selectedDestination = target
        return target
    }

    func finishExternalNavigation() {
        guard let link = pendingExternalLink else { return }
        pendingExternalLink = nil
        switch link {
        case .bangumi(let id), .watch(let id): push(.bangumiInfo(bangumiID: id, zoom: false))
        case .search(let query): push(.search(keyword: query))
        case .library: break
        case .history: push(.history)
        case .downloads: push(.download)
        case .importRule(let rule): pendingImportRule = rule
        }
    }

    init(defaultStartupPage: String = "/tab/popular/") {
        selectedDestination = AppDestination.from(startupPage: defaultStartupPage)
        AppRouter.activeInstance = self
    }

    func path(for destination: AppDestination) -> [AppRoute] {
        switch destination {
        case .popular: popularPath
        case .timeline: timelinePath
        case .collect: collectPath
        case .my: myPath
        }
    }

    func setPath(_ path: [AppRoute], for destination: AppDestination) {
        switch destination {
        case .popular: popularPath = path
        case .timeline: timelinePath = path
        case .collect: collectPath = path
        case .my: myPath = path
        }
    }

    func push(_ route: AppRoute) {
        _ = SourceSheetCoordinator.shared.consumeShouldReopenSourcesOnReturn()
        var currentPath = path(for: selectedDestination)
        if case .player = route, let last = currentPath.last, case .player = last {
            currentPath[currentPath.count - 1] = route
            setPath(currentPath, for: selectedDestination)
            return
        }
        setPath(currentPath + [route], for: selectedDestination)
    }

    func pushImageSearch(onPick: @escaping @MainActor @Sendable (String) -> Void) {
        push(.imageSearch(onPick: onPick))
    }

    func popToRoot() {
        setPath([], for: selectedDestination)
    }
}
