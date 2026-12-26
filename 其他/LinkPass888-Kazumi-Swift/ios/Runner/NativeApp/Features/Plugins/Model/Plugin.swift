import Foundation

func pluginNameKey(_ name: String) -> String {
    name.lowercased()
}

struct Plugin: Hashable, Sendable, Identifiable {
    var api: String
    var type: String
    var name: String
    var version: String
    var muliSources: Bool

    var useWebview: Bool

    var useNativePlayer: Bool

    var usePost: Bool
    var useLegacyParser: Bool
    var adBlocker: Bool
    var userAgent: String
    var baseUrl: String
    var searchURL: String
    var searchList: String
    var searchName: String
    var searchResult: String
    var chapterRoads: String
    var chapterResult: String
    var referer: String
    var searchMode: RuleMode
    var chapterMode: RuleMode
    var searchApiConfig: ApiSearchConfig
    var chapterApiConfig: ApiChapterConfig
    var antiCrawlerConfig: AntiCrawlerConfig

    var id: String { pluginNameKey(name) }

    init(
        api: String,
        type: String = "anime",
        name: String,
        version: String,
        muliSources: Bool = true,
        useWebview: Bool = true,
        useNativePlayer: Bool = true,
        usePost: Bool = false,
        useLegacyParser: Bool = false,
        adBlocker: Bool = false,
        userAgent: String = "",
        baseUrl: String = "",
        searchURL: String = "",
        searchList: String = "",
        searchName: String = "",
        searchResult: String = "",
        chapterRoads: String = "",
        chapterResult: String = "",
        referer: String = "",
        searchMode: RuleMode = .xpath,
        chapterMode: RuleMode = .xpath,
        searchApiConfig: ApiSearchConfig = ApiSearchConfig(),
        chapterApiConfig: ApiChapterConfig = ApiChapterConfig(),
        antiCrawlerConfig: AntiCrawlerConfig = .empty
    ) {
        self.api = api
        self.type = type
        self.name = name
        self.version = version
        self.muliSources = muliSources
        self.useWebview = useWebview
        self.useNativePlayer = useNativePlayer
        self.usePost = usePost
        self.useLegacyParser = useLegacyParser
        self.adBlocker = adBlocker
        self.userAgent = userAgent
        self.baseUrl = baseUrl
        self.searchURL = searchURL
        self.searchList = searchList
        self.searchName = searchName
        self.searchResult = searchResult
        self.chapterRoads = chapterRoads
        self.chapterResult = chapterResult
        self.referer = referer
        self.searchMode = searchMode
        self.chapterMode = chapterMode
        self.searchApiConfig = searchApiConfig
        self.chapterApiConfig = chapterApiConfig
        self.antiCrawlerConfig = antiCrawlerConfig
    }

    init(json: JSONValue) {
        let object = json.objectValue ?? [:]
        self.init(
            api: object["api"]?.stringValue ?? "1",
            type: object["type"]?.stringValue ?? "anime",
            name: object["name"]?.stringValue ?? "",
            version: object["version"]?.stringValue ?? "",
            muliSources: object["muliSources"]?.boolValue ?? true,
            useWebview: object["useWebview"]?.boolValue ?? true,
            useNativePlayer: object["useNativePlayer"]?.boolValue ?? true,
            usePost: object["usePost"]?.boolValue ?? false,
            useLegacyParser: object["useLegacyParser"]?.boolValue ?? false,
            adBlocker: object["adBlocker"]?.boolValue ?? false,
            userAgent: object["userAgent"]?.stringValue ?? "",
            baseUrl: object["baseURL"]?.stringValue ?? "",
            searchURL: object["searchURL"]?.stringValue ?? "",
            searchList: object["searchList"]?.stringValue ?? "",
            searchName: object["searchName"]?.stringValue ?? "",
            searchResult: object["searchResult"]?.stringValue ?? "",
            chapterRoads: object["chapterRoads"]?.stringValue ?? "",
            chapterResult: object["chapterResult"]?.stringValue ?? "",
            referer: object["referer"]?.stringValue ?? "",
            searchMode: RuleMode.normalize(object["searchMode"]),
            chapterMode: RuleMode.normalize(object["chapterMode"]),
            searchApiConfig: ApiSearchConfig(json: object["searchApiConfig"]),
            chapterApiConfig: ApiChapterConfig(json: object["chapterApiConfig"]),
            antiCrawlerConfig: object["antiCrawlerConfig"] == nil
                ? .empty
                : AntiCrawlerConfig(json: object["antiCrawlerConfig"])
        )
    }

    static func template(apiLevel: Int) -> Plugin {
        Plugin(api: String(apiLevel), name: "", version: "")
    }

    func toJSON() -> JSONValue {
        var object: [String: JSONValue] = [
            "api": .string(api),
            "type": .string(type),
            "name": .string(name),
            "version": .string(version),
            "muliSources": .bool(muliSources),
            "useWebview": .bool(useWebview),
            "useNativePlayer": .bool(useNativePlayer),
            "usePost": .bool(usePost),
            "useLegacyParser": .bool(useLegacyParser),
            "adBlocker": .bool(adBlocker),
            "userAgent": .string(userAgent),
            "baseURL": .string(baseUrl),
            "searchURL": .string(searchURL),
            "searchList": .string(searchList),
            "searchName": .string(searchName),
            "searchResult": .string(searchResult),
            "chapterRoads": .string(chapterRoads),
            "chapterResult": .string(chapterResult),
            "referer": .string(referer),
            "searchMode": .string(searchMode.rawValue),
            "chapterMode": .string(chapterMode.rawValue)
        ]
        if searchMode == .api || !searchApiConfig.request.url.isEmpty {
            object["searchApiConfig"] = searchApiConfig.toJSON()
        }
        if chapterMode == .api || !chapterApiConfig.request.url.isEmpty {
            object["chapterApiConfig"] = chapterApiConfig.toJSON()
        }
        object["antiCrawlerConfig"] = antiCrawlerConfig.toJSON()
        return .object(object)
    }

    var usesApiSearch: Bool { searchMode == .api }

    @discardableResult
    mutating func repairMangledQueryNumbers() -> Bool {
        var changed = false
        changed = Self.repairQuery(&searchApiConfig.request.query) || changed
        changed = Self.repairQuery(&chapterApiConfig.request.query) || changed
        return changed
    }

    private static let numericQueryKeys: Set<String> = [
        "page", "pageindex", "pagenum", "pagenumber", "pagesize", "page_size",
        "p", "offset", "limit", "size", "count", "index", "id", "num",
        "number", "start", "skip", "rows", "take", "perpage", "per_page"
    ]

    private static func repairQuery(_ query: inout [String: JSONValue]) -> Bool {
        var changed = false
        for (key, value) in query {
            guard numericQueryKeys.contains(key.lowercased()) else { continue }
            guard case .bool(let flag) = value else { continue }
            query[key] = .int(flag ? 1 : 0)
            changed = true
        }
        return changed
    }


    var requiresNewerClient: Bool {
        guard let level = Int(api.trimmingCharacters(in: .whitespaces)) else { return false }
        return level > KazumiAppInfo.ruleAPILevel
    }

    func buildHttpHeaders() -> [String: String] {
        var headers = ["user-agent": userAgent.isEmpty ? HTTPHeaders.randomUserAgent() : userAgent]
        if !referer.isEmpty { headers["referer"] = referer }
        return headers
    }
}
