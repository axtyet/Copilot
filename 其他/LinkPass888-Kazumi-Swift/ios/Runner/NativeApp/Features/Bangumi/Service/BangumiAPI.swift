import Foundation
import os

enum BangumiEndpoints {
    static let apiDomain = "https://api.bgm.tv"
    static let apiNextDomain = "https://next.bgm.tv"
    static let mirrorDomain = "https://api.kazumi.fyi"
    static let agmDomain = "https://api.agm.lat"
    static let chiiDomain = "https://api.chii.sarl"

    static let publicHosts: Set<String> = ["api.bgm.tv", "next.bgm.tv"]

    static let infoByIDNext = "/p1/subjects/{0}"
    static let infoByIDV0 = "/v0/subjects/{0}"
    static let rankSearch = "/v0/search/subjects?limit={0}&offset={1}"
    static let calendar = "/p1/calendar"
    static let trendsNext = "/p1/trending/subjects"
    static let mirrorPopularSubjects = "/kazumi/v1/popular/subjects"
    static let mirrorSeasonCalendar = "/kazumi/v1/calendar/season"
    static let episodes = "/v0/episodes"
    static let setEpisode = "/v0/users/-/collections/-/episodes/{0}"
    static let relations = "/v0/subjects/{0}/subjects"
    static let characters = "/v0/subjects/{0}/characters"
    static let staff = "/v0/subjects/{0}/persons"
    static let commentsNext = "/p1/subjects/{0}/comments?limit={1}&offset={2}"

    @available(*, deprecated, message: "Use apiDomain instead")
    static let authMirrorDomain = "https://api.bgm.tv"
    static let setCollection = "/v0/users/-/collections/{0}"

    static func format(_ template: String, _ params: [CustomStringConvertible]) -> String {
        var url = template
        for (index, value) in params.enumerated() {
            url = url.replacingOccurrences(of: "{\(index)}", with: value.description)
        }
        return url
    }
}

enum BangumiRoute: String, Sendable, CaseIterable, Hashable {
    case direct
    case kazumi
    case agm
    case chii

    var mirrorHost: String? {
        switch self {
        case .direct: nil
        case .kazumi: "api.kazumi.fyi"
        case .agm: "api.agm.lat"
        case .chii: "api.chii.sarl"
        }
    }

    var shortTitle: String {
        switch self {
        case .direct: String(localized: "直连")
        case .kazumi: "api.kazumi.fyi"
        case .agm: "api.agm.lat"
        case .chii: "api.chii.sarl"
        }
    }
}

enum BangumiServiceClass: Sendable, CaseIterable {
    case subject
    case timeline
    case search

    var routes: [BangumiRoute] {
        switch self {
        case .subject: [.direct, .kazumi, .agm, .chii]
        case .timeline: [.direct, .kazumi]
        case .search: [.direct, .agm, .chii]
        }
    }
}

struct BangumiAccelerationRoutes: Sendable, Equatable {
    var subject: BangumiRoute
    var timeline: BangumiRoute
    var search: BangumiRoute

    static func migrated(legacyMirrorEnabled: Bool) -> BangumiAccelerationRoutes {
        legacyMirrorEnabled
            ? BangumiAccelerationRoutes(subject: .kazumi, timeline: .kazumi, search: .agm)
            : BangumiAccelerationRoutes(subject: .direct, timeline: .direct, search: .direct)
    }

    func route(for service: BangumiServiceClass) -> BangumiRoute {
        switch service {
        case .subject: subject
        case .timeline: timeline
        case .search: search
        }
    }

    var usesKazumiCache: Bool { timeline == .kazumi }
}

enum BangumiAcceleration {
    private static let current = OSAllocatedUnfairLock(
        initialState: BangumiAccelerationRoutes.migrated(legacyMirrorEnabled: true)
    )

    static var routes: BangumiAccelerationRoutes {
        get { current.withLock { $0 } }
        set { current.withLock { $0 = newValue } }
    }

    static var usesKazumiCache: Bool {
        current.withLock { $0.usesKazumiCache }
    }
}

struct BangumiSearchPage: Sendable {
    var items: [BangumiItem]
    var rawCount: Int
}

enum BangumiAPI {
    private static let connectTimeout: TimeInterval = 12
    private static let receiveTimeout: TimeInterval = 12
    private static let writeTimeout: TimeInterval = 30

    private static let sessionProvider = ProxyAwareURLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = receiveTimeout
        config.timeoutIntervalForResource = connectTimeout + receiveTimeout
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        KazumiNetworkPolicy.applyProxy(to: config)
        return config
    }

    private static let writeSessionProvider = ProxyAwareURLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = writeTimeout
        config.timeoutIntervalForResource = writeTimeout + connectTimeout
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        KazumiNetworkPolicy.applyProxy(to: config)
        return config
    }

    private static var session: URLSession { sessionProvider.session }
    private static var writeSession: URLSession { writeSessionProvider.session }

    private static let nsfwSubjectIDs = OSAllocatedUnfairLock(initialState: Set<Int>())
    private static let searchIncludesNSFWBox = OSAllocatedUnfairLock(initialState: false)
    private static let inFlightInfo = OSAllocatedUnfairLock(
        initialState: [Int: Task<BangumiItem?, Never>]()
    )

    static var searchIncludesNSFW: Bool {
        get { searchIncludesNSFWBox.withLock { $0 } }
        set { searchIncludesNSFWBox.withLock { $0 = newValue } }
    }

    private static var hasAccessToken: Bool { accessToken != nil }

    private static func markNSFW(_ id: Int) {
        guard id > 0 else { return }
        _ = nsfwSubjectIDs.withLock { $0.insert(id) }
    }

    private static func isNSFW(_ id: Int) -> Bool {
        nsfwSubjectIDs.withLock { $0.contains(id) }
    }

    private static func getForSubject(
        _ url: String,
        subjectID: Int,
        query: [URLQueryItem] = []
    ) async throws -> JSONValue {
        if isNSFW(subjectID), hasAccessToken {
            do {
                return try await get(url, query: query, requiresAuth: true)
            } catch let error as NetworkError {
                guard case let .badResponse(status, _, _) = error,
                      status == 401 || status == 403 else { throw error }
                return try await get(url, query: query)
            }
        }
        do {
            return try await get(url, query: query)
        } catch let error as NetworkError {
            guard case let .badResponse(status, _, _) = error,
                  status == 404,
                  hasAccessToken else { throw error }
            return try await get(url, query: query, requiresAuth: true)
        }
    }

    static func hasChineseName(_ json: JSONValue) -> Bool {
        let snake = json["name_cn"].stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let camel = json["nameCN"].stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !snake.isEmpty || !camel.isEmpty { return true }
        let original = json["name"].stringValue ?? ""
        let scalars = original.unicodeScalars
        let hasJapaneseKana = scalars.contains { scalar in
            switch scalar.value {
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D:
                return true
            default:
                return false
            }
        }
        guard !hasJapaneseKana else { return false }
        return scalars.contains { scalar in
            switch scalar.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
                 0x20000...0x2FA1F:
                return true
            default:
                return false
            }
        }
    }

    // MARK: - 每日放送

    static func calendar() async -> [[BangumiItem]] {
        var result: [[BangumiItem]] = []
        do {
            let json = try await get(BangumiEndpoints.apiNextDomain + BangumiEndpoints.calendar)
            var rawDays: [JSONValue] = []
            for day in 1...7 {
                let list = json["\(day)"].arrayValue ?? []
                rawDays.append(.array(list))
                result.append(list.compactMap { entry in
                    let subject = entry["subject"]
                    guard !subject.isNull, hasChineseName(subject) else { return nil }
                    return BangumiItem.fromJSON(subject)
                })
            }
            let flat = result.flatMap { $0 }
            await BangumiSubjectCache.shared.remember(flat)
            await TimelineCache.shared.storeCurrent(
                rawDays: rawDays,
                seasonStart: AnimeSeason.seasonRange(for: Date()).start
            )
        } catch {
            KazumiLog.network.error("Resolve calendar failed: \(error.localizedDescription, privacy: .public)")
            if result.isEmpty {
                result = (0..<7).map { _ in [] }
            }
        }
        return result
    }

    static func cachedCalendar() async -> [[BangumiItem]]? {
        let seasonStart = AnimeSeason.seasonRange(for: Date()).start
        guard let rawDays = await TimelineCache.shared.currentRawDays(seasonStart: seasonStart) else { return nil }
        return rawDays.map { day in
            guard case let .array(list) = day else { return [] }
            return list.compactMap { entry in
                let subject = entry["subject"]
                guard !subject.isNull, hasChineseName(subject) else { return nil }
                return BangumiItem.fromJSON(subject)
            }
        }
    }

    // MARK: - 推荐列表

    static func trends(limit: Int = 24, offset: Int = 0, type: Int = 2) async -> [BangumiItem]? {
        do {
            let url = BangumiEndpoints.apiNextDomain + BangumiEndpoints.trendsNext
            let json = try await get(
                url,
                query: [
                    URLQueryItem(name: "type", value: "\(type)"),
                    URLQueryItem(name: "limit", value: "\(limit)"),
                    URLQueryItem(name: "offset", value: "\(offset)"),
                ]
            )
            let items: [BangumiItem] = (json["data"].arrayValue ?? []).compactMap { entry -> BangumiItem? in
                guard !entry["subject"].isNull else { return nil }
                return BangumiItem.fromJSON(entry["subject"])
            }
            await BangumiSubjectCache.shared.remember(items)
            return items
        } catch {
            KazumiLog.network.error("Resolve bangumi trends failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func mirrorPopular(tag: String = "", limit: Int = 24, offset: Int = 0) async -> [BangumiItem]? {
        do {
            var components = URLComponents()
            components.path = BangumiEndpoints.mirrorPopularSubjects
            var queryItems: [URLQueryItem] = []
            if !tag.isEmpty { queryItems.append(URLQueryItem(name: "tag", value: tag)) }
            queryItems.append(URLQueryItem(name: "limit", value: "\(limit)"))
            queryItems.append(URLQueryItem(name: "offset", value: "\(offset)"))
            components.queryItems = queryItems
            let path = components.string ?? BangumiEndpoints.mirrorPopularSubjects
            let json = try await get(BangumiEndpoints.mirrorDomain + path)
            let list = json.arrayValue ?? json["data"].arrayValue ?? []
            let items = list.compactMap { BangumiItem.fromJSON($0) }
            await BangumiSubjectCache.shared.remember(items)
            return items
        } catch {
            KazumiLog.network.error("Resolve bangumi mirror popular failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func ranked(limit: Int = 10, offset: Int = 0) async -> [BangumiItem]? {
        let params = searchParams(
            keyword: "",
            tags: [String(localized: "日本")],
            sort: "rank",
            rankFilter: [">0", "<=99999"]
        )
        do {
            let url = BangumiEndpoints.format(
                BangumiEndpoints.apiDomain + BangumiEndpoints.rankSearch,
                [limit, offset]
            )
            let json = try await post(url, body: params)
            let items: [BangumiItem] = (json["data"].arrayValue ?? []).compactMap { entry -> BangumiItem? in
                BangumiItem.fromJSON(entry)
            }
            await BangumiSubjectCache.shared.remember(items)
            return items
        } catch {
            KazumiLog.network.error("Resolve bangumi ranked failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func collected(limit: Int = 10, offset: Int = 0) async -> [BangumiItem]? {
        let params = searchParams(keyword: "", sort: "heat")
        do {
            let url = BangumiEndpoints.format(
                BangumiEndpoints.apiDomain + BangumiEndpoints.rankSearch,
                [limit, offset]
            )
            let json = try await post(url, body: params)
            let items: [BangumiItem] = (json["data"].arrayValue ?? []).compactMap { entry -> BangumiItem? in
                BangumiItem.fromJSON(entry)
            }
            await BangumiSubjectCache.shared.remember(items)
            return items
        } catch {
            KazumiLog.network.error("Resolve bangumi collected failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func listByTag(rank: Int = 2, tag: String = "") async -> [BangumiItem]? {
        let params = searchParams(
            keyword: "",
            tags: tag.isEmpty ? ["日本"] : [tag],
            sort: "rank",
            rankFilter: tag.isEmpty ? [">\(rank)", "<=1050"] : [">\(rank)", "<=99999"]
        )
        do {
            let url = BangumiEndpoints.format(
                BangumiEndpoints.apiDomain + BangumiEndpoints.rankSearch,
                [100, 0]
            )
            let json = try await post(url, body: params)
            let items = (json["data"].arrayValue ?? []).compactMap { BangumiItem.fromJSON($0) }
            await BangumiSubjectCache.shared.remember(items)
            return items
        } catch {
            KazumiLog.network.error("Resolve bangumi list failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: - 搜索

    static func searchParams(
        keyword: String,
        tags: [String] = [],
        sort: String = "heat",
        rankFilter: [String]? = nil,
        airDateRange: [String]? = nil,
        scoreFilter: [String]? = nil,
        weekdays: [Int] = [],
        includeNSFW: Bool = false
    ) -> JSONValue {
        let rank = rankFilter ?? (sort == "rank" ? [">0", "<=99999"] : [">=0", "<=99999"])
        var filter: [String: JSONValue] = [
            "type": .array([JSONValue.int(2)]),
            "tag": .array(tags.map { JSONValue.string($0) }),
            "rank": .array(rank.map { JSONValue.string($0) }),
        ]
        if !includeNSFW {
            filter["nsfw"] = .bool(false)
        }
        if let airDateRange, airDateRange.count == 2 {
            filter["air_date"] = .array([
                JSONValue.string(">=\(airDateRange[0])"),
                JSONValue.string("<\(airDateRange[1])"),
            ])
        }
        if let scoreFilter, !scoreFilter.isEmpty {
            filter["rating"] = .array(scoreFilter.map { JSONValue.string($0) })
        }
        if !weekdays.isEmpty {
            let unique = Array(Set(weekdays)).sorted()
            filter["air_weekday"] = .array(unique.map { JSONValue.int($0) })
        }
        return .object([
            "keyword": .string(keyword),
            "sort": .string(sort),
            "filter": .object(filter),
        ])
    }

    static func search(
        keyword: String,
        tags: [String] = [],
        limit: Int = 20,
        offset: Int = 0,
        sort: String = "heat",
        airDateRange: [String]? = nil,
        rankFilter: [String]? = nil,
        scoreFilter: [String]? = nil,
        weekdays: [Int] = []
    ) async -> BangumiSearchPage? {
        let useAuth = searchIncludesNSFW && hasAccessToken
        let params = searchParams(
            keyword: keyword,
            tags: tags,
            sort: sort,
            rankFilter: rankFilter,
            airDateRange: airDateRange,
            scoreFilter: scoreFilter,
            weekdays: weekdays,
            includeNSFW: useAuth
        )
        do {
            let url = BangumiEndpoints.format(
                BangumiEndpoints.apiDomain + BangumiEndpoints.rankSearch,
                [limit, offset]
            )
            let json: JSONValue
            do {
                json = try await post(url, body: params, requiresAuth: useAuth)
            } catch let error as NetworkError {
                guard useAuth,
                      case let .badResponse(status, _, _) = error,
                      status == 401 || status == 403 else { throw error }
                let anonymousParams = searchParams(
                    keyword: keyword,
                    tags: tags,
                    sort: sort,
                    rankFilter: rankFilter,
                    airDateRange: airDateRange,
                    scoreFilter: scoreFilter,
                    weekdays: weekdays
                )
                json = try await post(url, body: anonymousParams)
            }
            let raw = json["data"].arrayValue ?? []
            var items: [BangumiItem] = []
            for entry in raw {
                guard hasChineseName(entry) else { continue }
                let item = BangumiItem.fromJSON(entry)
                if entry["nsfw"].boolValue == true {
                    markNSFW(item.id)
                }
                items.append(item)
            }
            await BangumiSubjectCache.shared.remember(items)
            return BangumiSearchPage(items: items, rawCount: raw.count)
        } catch {
            KazumiLog.network.error("Unknown search problem: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func info(id: Int) async -> BangumiItem? {
        let task: Task<BangumiItem?, Never> = inFlightInfo.withLock { map in
            if let existing = map[id] {
                return existing
            }
            let created = Task<BangumiItem?, Never> {
                await fetchInfo(id: id)
            }
            map[id] = created
            return created
        }
        let result = await task.value
        inFlightInfo.withLock { map in
            if map[id] == task {
                map.removeValue(forKey: id)
            }
        }
        return result
    }

    private static func fetchInfo(id: Int) async -> BangumiItem? {
        let nextURL = BangumiEndpoints.format(
            BangumiEndpoints.apiNextDomain + BangumiEndpoints.infoByIDNext,
            [id]
        )
        let v0URL = BangumiEndpoints.format(
            BangumiEndpoints.apiDomain + BangumiEndpoints.infoByIDV0,
            [id]
        )
        do {
            let json: JSONValue
            var usedV0 = false
            if isNSFW(id), hasAccessToken {
                do {
                    json = try await get(v0URL, requiresAuth: true)
                    usedV0 = true
                } catch let error as NetworkError {
                    guard case let .badResponse(status, _, _) = error,
                          status == 401 || status == 403 else { throw error }
                    json = try await get(nextURL)
                }
            } else {
                do {
                    json = try await get(nextURL)
                } catch let error as NetworkError {
                    guard case let .badResponse(status, _, _) = error,
                          status == 404,
                          hasAccessToken else { throw error }
                    json = try await get(v0URL, requiresAuth: true)
                    usedV0 = true
                }
            }
            if json["nsfw"].boolValue == true { markNSFW(id) }
            let item = BangumiItem.fromJSON(json)
            guard !item.displayName.isEmpty else {
                KazumiLog.network.error("Resolve bangumi item returned no title for id \(id, privacy: .public)")
                return nil
            }
            if !usedV0 {
                await BangumiSubjectCache.shared.store(info: json, for: id)
            }
            return item
        } catch {
            KazumiLog.network.error("Resolve bangumi item failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: - 详情页分标签

    static func relations(subjectID: Int) async -> [BangumiRelationItem] {
        do {
            let url = BangumiEndpoints.format(
                BangumiEndpoints.apiDomain + BangumiEndpoints.relations,
                [subjectID]
            )
            let json = try await getForSubject(url, subjectID: subjectID)
            return (json.arrayValue ?? []).compactMap(BangumiRelationItem.fromJSON)
        } catch {
            KazumiLog.network.error("Resolve bangumi relations failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    static func characters(subjectID: Int) async -> [BangumiCharacterItem] {
        do {
            let url = BangumiEndpoints.format(
                BangumiEndpoints.apiDomain + BangumiEndpoints.characters,
                [subjectID]
            )
            let json = try await getForSubject(url, subjectID: subjectID)
            return (json.arrayValue ?? []).map(BangumiCharacterItem.fromJSON)
        } catch {
            KazumiLog.network.error("Resolve bangumi characters failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    static func staff(subjectID: Int) async -> [BangumiStaffItem] {
        do {
            let url = BangumiEndpoints.format(
                BangumiEndpoints.apiDomain + BangumiEndpoints.staff,
                [subjectID]
            )
            let json = try await getForSubject(url, subjectID: subjectID)
            return BangumiStaffItem.merge(json.arrayValue ?? [])
        } catch {
            KazumiLog.network.error("Resolve bangumi staff failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    static func comments(subjectID: Int, limit: Int = 20, offset: Int = 0) async -> BangumiCommentPage {
        do {
            let url = BangumiEndpoints.format(
                BangumiEndpoints.apiNextDomain + BangumiEndpoints.commentsNext,
                [subjectID, limit, offset]
            )
            let json = try await get(url)
            let list = json["list"].arrayValue ?? json["data"].arrayValue ?? []
            return BangumiCommentPage(
                items: list.map(BangumiCommentItem.fromJSON),
                total: json["total"].intValue ?? list.count
            )
        } catch {
            KazumiLog.network.error("Resolve bangumi comments failed: \(error.localizedDescription, privacy: .public)")
            return BangumiCommentPage(items: [], total: 0)
        }
    }

    static func episodeID(subjectID: Int, episode: Int) async -> Int? {
        let url = BangumiEndpoints.apiDomain + BangumiEndpoints.episodes
        let query = [
            URLQueryItem(name: "subject_id", value: "\(subjectID)"),
            URLQueryItem(name: "offset", value: "\(max(0, episode - 1))"),
            URLQueryItem(name: "limit", value: "1"),
        ]
        do {
            let json = try await getForSubject(url, subjectID: subjectID, query: query)
            if let list = json["data"].arrayValue, let first = list.first {
                return first["id"].intValue
            }
            return nil
        } catch {
            KazumiLog.network.error(
                "Resolve bangumi episode id failed: \(error.localizedDescription, privacy: .public)"
            )
            return nil
        }
    }

    static func episodeComments(episodeID: Int) async -> BangumiCommentPage {
        let url = BangumiEndpoints.apiNextDomain + "/p1/episodes/\(episodeID)/comments"
        do {
            let json = try await get(url)
            let list = json.arrayValue ?? json["data"].arrayValue ?? []
            return BangumiCommentPage(
                items: list.map(BangumiCommentItem.fromJSON),
                total: json["total"].intValue ?? list.count
            )
        } catch {
            KazumiLog.network.error(
                "Resolve episode comments failed: \(error.localizedDescription, privacy: .public)"
            )
            return BangumiCommentPage(items: [], total: 0)
        }
    }

    // MARK: - 写收藏 / 吐槽

    static func updateCollectionThrows(
        subjectID: Int,
        type: CollectType,
        comment: String? = nil,
        rate: Int? = nil
    ) async throws {
        guard let bangumiType = type.bangumiCollectionType else {
            throw BangumiWriteError.unsupportedCollectType
        }
        guard accessToken != nil else {
            throw BangumiWriteError.missingToken
        }
        var body: [String: JSONValue] = ["type": .int(bangumiType)]
        if let comment { body["comment"] = .string(comment) }
        if let rate { body["rate"] = .int(rate) }
        let url = BangumiEndpoints.format(
            BangumiEndpoints.apiDomain + BangumiEndpoints.setCollection,
            [subjectID]
        )
        _ = try await post(url, body: .object(body), requiresAuth: true, isWrite: true)
        KazumiLog.network.debug("Update bangumi collection: \(subjectID, privacy: .public)")
    }

    static func updateCollection(
        subjectID: Int,
        type: CollectType,
        comment: String? = nil,
        rate: Int? = nil
    ) async -> Bool {
        do {
            try await updateCollectionThrows(
                subjectID: subjectID,
                type: type,
                comment: comment,
                rate: rate
            )
            return true
        } catch {
            KazumiLog.network.error(
                "Update bangumi collection failed: \(error.localizedDescription, privacy: .public)"
            )
            return false
        }
    }

    // MARK: - 剧集

    static func episodes(subjectID: Int) async -> [BangumiEpisode] {
        var episodes: [BangumiEpisode] = []
        var raw: [JSONValue] = []
        var offset = 0
        let limit = 100
        var total: Int?
        repeat {
            do {
                let json = try await getForSubject(
                    BangumiEndpoints.apiDomain + BangumiEndpoints.episodes,
                    subjectID: subjectID,
                    query: [
                        URLQueryItem(name: "subject_id", value: "\(subjectID)"),
                        URLQueryItem(name: "offset", value: "\(offset)"),
                        URLQueryItem(name: "limit", value: "\(limit)"),
                    ]
                )
                if total == nil { total = json["total"].intValue }
                let data = json["data"].arrayValue ?? []
                if data.isEmpty { break }
                raw.append(contentsOf: data)
                episodes.append(contentsOf: data.map(BangumiEpisode.fromJSON))
                offset += data.count
            } catch {
                KazumiLog.network.error(
                    "Resolve bangumi episode list failed: \(error.localizedDescription, privacy: .public)"
                )
                break
            }
        } while (total ?? Int.max) > offset
        if let total, offset < total { return [] }
        if !raw.isEmpty {
            await BangumiSubjectCache.shared.store(episodes: raw, for: subjectID)
        }
        return episodes
    }

    // MARK: - 季度时间表

    static func calendarBySearch(dateRange: [String], limit: Int, offset: Int) async -> [[BangumiItem]] {
        var items: [BangumiItem] = []
        var filter: [String: JSONValue] = [
            "type": .array([JSONValue.int(2)]),
            "tag": .array([JSONValue.string("日本")]),
            "rank": .array([JSONValue.string(">0"), JSONValue.string("<=99999")]),
            "nsfw": .bool(false),
        ]
        if dateRange.count == 2 {
            filter["air_date"] = .array([
                JSONValue.string(">=\(dateRange[0])"),
                JSONValue.string("<\(dateRange[1])"),
            ])
        }
        let body: JSONValue = .object([
            "keyword": .string(""),
            "sort": .string("rank"),
            "filter": .object(filter),
        ])
        do {
            let url = BangumiEndpoints.format(
                BangumiEndpoints.apiDomain + BangumiEndpoints.rankSearch,
                [limit, offset]
            )
            let json = try await post(url, body: body)
            items = (json["data"].arrayValue ?? []).compactMap { entry in
                guard hasChineseName(entry) else { return nil }
                return BangumiItem.fromJSON(entry)
            }
        } catch {
            KazumiLog.network.error("Resolve season calendar failed: \(error.localizedDescription, privacy: .public)")
        }
        return (1...7).map { weekday in
            items.filter { $0.airWeekday == weekday }
        }
    }

    static func seasonCalendarBySearch(start: String, end: String) async -> [[BangumiItem]] {
        let pageCount = 4
        let limit = 20
        let pages = await withTaskGroup(
            of: (page: Int, entries: [JSONValue]).self,
            returning: [[JSONValue]].self
        ) { group in
            for page in 0..<pageCount {
                group.addTask {
                    let entries = await calendarSearchRawPage(
                        dateRange: [start, end],
                        limit: limit,
                        offset: page * limit
                    )
                    return (page, entries)
                }
            }
            var ordered = Array(repeating: [JSONValue](), count: pageCount)
            for await (page, entries) in group where ordered.indices.contains(page) {
                ordered[page] = entries
            }
            return ordered
        }

        var result: [[BangumiItem]] = Array(repeating: [], count: 7)
        var rawBuckets: [[JSONValue]] = Array(repeating: [], count: 7)
        for pageEntries in pages {
            if pageEntries.isEmpty { break }
            for entry in pageEntries where hasChineseName(entry) {
                let item = BangumiItem.fromJSON(entry)
                guard item.id > 0 else { continue }
                let dayIndex = max(1, min(7, item.airWeekday)) - 1
                result[dayIndex].append(item)
                rawBuckets[dayIndex].append(.object(["subject": entry]))
            }
        }
        if !result.allSatisfy(\.isEmpty) {
            await BangumiSubjectCache.shared.remember(result.flatMap { $0 })
            await TimelineCache.shared.storeSeason(
                rawDays: rawBuckets.map { .array($0) },
                start: start
            )
        }
        return result
    }

    private static func calendarSearchRawPage(
        dateRange: [String],
        limit: Int,
        offset: Int
    ) async -> [JSONValue] {
        var filter: [String: JSONValue] = [
            "type": .array([JSONValue.int(2)]),
            "tag": .array([JSONValue.string("日本")]),
            "rank": .array([JSONValue.string(">0"), JSONValue.string("<=99999")]),
            "nsfw": .bool(false),
        ]
        if dateRange.count == 2 {
            filter["air_date"] = .array([
                JSONValue.string(">=\(dateRange[0])"),
                JSONValue.string("<\(dateRange[1])"),
            ])
        }
        let body: JSONValue = .object([
            "keyword": .string(""),
            "sort": .string("rank"),
            "filter": .object(filter),
        ])
        do {
            let url = BangumiEndpoints.format(
                BangumiEndpoints.apiDomain + BangumiEndpoints.rankSearch,
                [limit, offset]
            )
            let json = try await post(url, body: body)
            return json["data"].arrayValue ?? []
        } catch {
            KazumiLog.network.error("Resolve season calendar failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    static func mirrorSeasonCalendar(start: String, end: String) async -> [[BangumiItem]] {
        do {
            var components = URLComponents()
            components.path = BangumiEndpoints.mirrorSeasonCalendar
            components.queryItems = [
                URLQueryItem(name: "start", value: start),
                URLQueryItem(name: "end", value: end),
            ]
            let path = components.string ?? BangumiEndpoints.mirrorSeasonCalendar
            let json = try await get(BangumiEndpoints.mirrorDomain + path)
            var rawDays: [JSONValue] = []
            var result: [[BangumiItem]] = []
            for day in 1...7 {
                let list = json["\(day)"].arrayValue ?? []
                rawDays.append(.array(list))
                result.append(list.compactMap { entry in
                    let subject = entry["subject"]
                    guard !subject.isNull, hasChineseName(subject) else { return nil }
                    return BangumiItem.fromJSON(subject)
                })
            }
            if !result.allSatisfy(\.isEmpty) {
                await BangumiSubjectCache.shared.remember(result.flatMap { $0 })
                await TimelineCache.shared.storeSeason(rawDays: rawDays, start: start)
            }
            return result
        } catch {
            KazumiLog.network.error("Resolve mirror season calendar failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    // MARK: - 加速路由

    static func routedURL(
        _ url: URL,
        method: String,
        requiresAuth: Bool,
        routes: BangumiAccelerationRoutes = BangumiAcceleration.routes
    ) -> URL {
        guard !requiresAuth,
              let host = url.host,
              BangumiEndpoints.publicHosts.contains(host),
              !isCommentPath(url.path),
              let service = serviceClass(method: method, path: url.path)
        else { return url }
        let route = routes.route(for: service)
        guard service.routes.contains(route),
              let mirrorHost = route.mirrorHost,
              let source = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return url }
        var target = URLComponents()
        target.scheme = "https"
        target.host = mirrorHost
        target.percentEncodedPath = source.percentEncodedPath
        target.percentEncodedQuery = source.percentEncodedQuery
        return target.url ?? url
    }

    static func serviceClass(method: String, path: String) -> BangumiServiceClass? {
        if method == "POST", path == "/v0/search/subjects" { return .search }
        if path.hasPrefix("/p1/") { return .timeline }
        if path.hasPrefix("/v0/") { return .subject }
        return nil
    }

    static func isCommentPath(_ path: String) -> Bool {
        (path.hasPrefix("/p1/subjects/") && path.hasSuffix("/comments"))
            || (path.hasPrefix("/p1/episodes/") && path.hasSuffix("/comments"))
            || (path.hasPrefix("/p1/characters/") && path.hasSuffix("/comments"))
    }

    // MARK: - 延迟探针

    static func measureLatency(
        service: BangumiServiceClass,
        route: BangumiRoute
    ) async -> Int? {
        guard service.routes.contains(route),
              let request = probeRequest(service: service, route: route)
        else { return nil }
        let start = Date()
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let json = try? JSONValue.decode(data),
                  json["data"].arrayValue != nil
            else { return nil }
            return Int(Date().timeIntervalSince(start) * 1000)
        } catch {
            return nil
        }
    }

    private static func probeRequest(
        service: BangumiServiceClass,
        route: BangumiRoute
    ) -> URLRequest? {
        let host: String
        let path: String
        var body: JSONValue?
        switch service {
        case .subject:
            host = route.mirrorHost ?? "api.bgm.tv"
            path = "/v0/episodes?subject_id=554779&offset=0&limit=1"
        case .timeline:
            host = route.mirrorHost ?? "next.bgm.tv"
            path = "/p1/trending/subjects?type=2&limit=1&offset=0"
        case .search:
            host = route.mirrorHost ?? "api.bgm.tv"
            path = "/v0/search/subjects?limit=1&offset=0"
            body = searchParams(keyword: "", sort: "heat")
        }
        guard let url = URL(string: "https://\(host)\(path)") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.timeoutInterval = 3
        request.setValue(
            "Predidit/Kazumi/\(KazumiAppInfo.version) (Android) (https://github.com/Predidit/Kazumi)",
            forHTTPHeaderField: "user-agent"
        )
        request.setValue("", forHTTPHeaderField: "referer")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if let body {
            request.httpBody = Data(body.serialized(pretty: false).utf8)
        }
        return request
    }

    // MARK: - HTTP

    private static func get(
        _ url: String,
        query: [URLQueryItem] = [],
        requiresAuth: Bool = false
    ) async throws -> JSONValue {
        try await send(url, method: "GET", query: query, body: nil, requiresAuth: requiresAuth)
    }

    private static func post(
        _ url: String,
        body: JSONValue,
        requiresAuth: Bool = false,
        isWrite: Bool = false
    ) async throws -> JSONValue {
        try await send(url, method: "POST", query: [], body: body, requiresAuth: requiresAuth, isWrite: isWrite)
    }

    private static func put(
        _ url: String,
        body: JSONValue,
        requiresAuth: Bool = false,
        isWrite: Bool = false
    ) async throws -> JSONValue {
        try await send(url, method: "PUT", query: [], body: body, requiresAuth: requiresAuth, isWrite: isWrite)
    }

    private static func send(
        _ url: String,
        method: String,
        query: [URLQueryItem],
        body: JSONValue?,
        requiresAuth: Bool = false,
        isWrite: Bool = false
    ) async throws -> JSONValue {
        guard var components = URLComponents(string: url) else {
            throw NetworkError.transport(String(localized: "Bangumi 接口地址无效: \(String(describing: url))"))
        }
        if !query.isEmpty {
            components.queryItems = (components.queryItems ?? []) + query
        }
        guard let finalURL = components.url else {
            throw NetworkError.transport(String(localized: "Bangumi 接口地址无效: \(String(describing: url))"))
        }
        let routedURL = routedURL(finalURL, method: method, requiresAuth: requiresAuth)

        var request = URLRequest(url: routedURL)
        request.httpMethod = method
        request.timeoutInterval = isWrite ? writeTimeout : receiveTimeout
        request.setValue(
            "Predidit/Kazumi/\(KazumiAppInfo.version) (Android) (https://github.com/Predidit/Kazumi)",
            forHTTPHeaderField: "user-agent"
        )
        request.setValue("", forHTTPHeaderField: "referer")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if requiresAuth, let token = accessToken, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        }
        if let body {
            request.httpBody = Data(body.serialized(pretty: false).utf8)
        }

        KazumiLog.network.notice("\(method, privacy: .public) \(routedURL.absoluteString, privacy: .public) auth=\(Self.authState, privacy: .public)")

        let data: Data
        let response: URLResponse
        do {
            let activeSession = isWrite ? writeSession : session
            (data, response) = try await activeSession.data(for: request)
        } catch let error as URLError {
            if error.code == .cancelled { throw NetworkError.cancelled }
            if error.code == .timedOut { throw NetworkError.timeout(error.localizedDescription) }
            throw NetworkError.transport(error.localizedDescription)
        } catch {
            throw NetworkError.transport(error.localizedDescription)
        }

        let text = String(data: data, encoding: .utf8) ?? ""
        guard let http = response as? HTTPURLResponse else {
            throw NetworkError.transport(String(localized: "Bangumi 返回了非 HTTP 响应"))
        }
        guard (200..<300).contains(http.statusCode) else {
            throw NetworkError.badResponse(status: http.statusCode, body: text, headers: [:])
        }
        if data.isEmpty || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .null
        }
        do {
            return try JSONValue.decode(data)
        } catch {
            throw NetworkError.decoding(String(localized: "Bangumi 响应解析失败: \(String(describing: error.localizedDescription))"))
        }
    }

    private static let accessTokenBox = OSAllocatedUnfairLock<String>(initialState: "")

    static var accessToken: String? {
        get {
            let token = accessTokenBox.withLock { $0 }
            return token.isEmpty ? nil : token
        }
        set { accessTokenBox.withLock { $0 = newValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" } }
    }

    static func serverDescription(from body: String) -> String? {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        for key in ["description", "title"] {
            if let text = json[key] as? String, !text.isEmpty { return text }
        }
        return nil
    }

    enum TokenCheckResult: Sendable {
        case ok(name: String, id: String, username: String)
        case missing
        case rejected(String?)
        case unreachable(String)
    }

    static func checkToken() async -> TokenCheckResult {
        guard accessToken != nil else { return .missing }
        do {
            let json = try await send(
                "https://api.bgm.tv/v0/me",
                method: "GET",
                query: [],
                body: nil,
                requiresAuth: true
            )
            let nickname = json["nickname"].stringValue
            let username = json["username"].stringValue
            let name = (nickname?.isEmpty == false ? nickname : username) ?? ""
            let id = json["id"].intValue.map(String.init) ?? ""
            return .ok(
                name: name.isEmpty ? String(localized: "（未返回用户名）") : name,
                id: id,
                username: username ?? ""
            )
        } catch let error as NetworkError {
            if case let .badResponse(status, body, _) = error, status == 401 || status == 403 {
                return .rejected(status == 403 ? serverDescription(from: body) : nil)
            }
            return .unreachable(error.localizedDescription)
        } catch {
            return .unreachable(error.localizedDescription)
        }
    }

    // MARK: - 追番同步（收藏列表 / 单集标记）

    struct RemoteCollection: Sendable {
        var subjectID: Int
        var type: Int
        var updatedAt: Date
        var name: String
        var nameCn: String
        var summary: String
        var airDate: String
        var rating: Double
        var rank: Int
        var totalEpisodes: Int
        var imageURL: String
        var tags: [String]

        init?(_ json: JSONValue) {
            let subject = json["subject"]
            let id = subject["id"].intValue ?? json["subject_id"].intValue ?? 0
            guard id > 0 else { return nil }
            guard let raw = json["updated_at"].stringValue,
                  let updatedAt = DateTimeHelper.parseISO(raw) else { return nil }
            self.subjectID = id
            self.type = json["type"].intValue ?? 0
            self.updatedAt = updatedAt
            self.name = subject["name"].stringValue ?? ""
            self.nameCn = subject["name_cn"].stringValue ?? ""
            self.summary = subject["short_summary"].stringValue ?? ""
            self.airDate = subject["date"].stringValue ?? ""
            self.rating = subject["score"].doubleValue ?? 0
            self.rank = subject["rank"].intValue ?? 0
            self.totalEpisodes = subject["eps"].intValue ?? 0
            self.imageURL = subject["images"]["large"].stringValue ?? ""
            self.tags = (subject["tags"].arrayValue ?? []).compactMap { $0["name"].stringValue }
        }
    }

    static func remoteCollections(
        username: String,
        limit: Int = 50,
        onProgress: (@Sendable (String, Int, Int) -> Void)? = nil
    ) async throws -> [RemoteCollection] {
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw NetworkError.transport(String(localized: "还没确认 Bangumi 用户名，无法拉取收藏"))
        }
        let endpoint = BangumiEndpoints.apiDomain + "/v0/users/\(name)/collections"
        var collected: [RemoteCollection] = []
        var seen = Set<Int>()
        var offset = 0
        while true {
            let json = try await send(
                endpoint,
                method: "GET",
                query: [
                    URLQueryItem(name: "subject_type", value: "2"),
                    URLQueryItem(name: "limit", value: "\(limit)"),
                    URLQueryItem(name: "offset", value: "\(offset)"),
                ],
                body: nil,
                requiresAuth: true
            )
            guard let page = json["data"].arrayValue else {
                throw NetworkError.decoding(String(localized: "Bangumi 收藏列表里没有 data 字段"))
            }
            let total = json["total"].intValue ?? 0
            if total > 0, page.isEmpty, offset == 0 {
                throw NetworkError.decoding(String(localized: "Bangumi 说有 \(String(describing: total)) 条收藏，但第一页是空的"))
            }
            for element in page {
                guard let item = RemoteCollection(element), item.type != 0 else { continue }
                if seen.insert(item.subjectID).inserted { collected.append(item) }
            }
            onProgress?(String(localized: "正在拉取 Bangumi 收藏"), min(collected.count, total), total)
            offset += page.count
            if page.isEmpty || offset >= total { break }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        KazumiLog.network.notice("Bangumi: 拉取收藏 \(collected.count, privacy: .public) 条")
        return collected
    }

    enum MarkOutcome: Sendable {
        case ok
        case notCollected
        case unauthorized(String?)
        case rejected
        case rejectedRequest(String)
        case failed(String)
    }

    static func markEpisodeWatched(episodeID: Int) async -> MarkOutcome {
        guard accessToken != nil else { return .unauthorized(nil) }
        let url = BangumiEndpoints.format(
            BangumiEndpoints.apiDomain + BangumiEndpoints.setEpisode,
            [episodeID]
        )
        do {
            _ = try await put(url, body: .object(["type": .int(2)]), requiresAuth: true, isWrite: true)
            return .ok
        } catch let error as NetworkError {
            if case let .badResponse(status, body, _) = error {
                switch status {
                case 200, 204: return .ok
                case 400: return .notCollected
                case 401: return .unauthorized(nil)
                case 403: return .unauthorized(serverDescription(from: body))
                case 404: return .rejected
                default:
                    if (400..<500).contains(status), status != 408, status != 429 {
                        return .rejectedRequest("HTTP \(status)")
                    }
                    return .failed("HTTP \(status)")
                }
            }
            KazumiLog.network.error(
                "Mark bangumi episode watched failed: \(error.localizedDescription, privacy: .public)"
            )
            return .failed(error.localizedDescription)
        } catch {
            KazumiLog.network.error(
                "Mark bangumi episode watched failed: \(error.localizedDescription, privacy: .public)"
            )
            return .failed(error.localizedDescription)
        }
    }

    private static var authState: String {
        guard let token = accessToken, !token.isEmpty else { return "none" }
        return "bearer(\(token.count))"
    }
}

enum BangumiWriteError: Error, LocalizedError, Sendable {
    case unsupportedCollectType
    case missingToken

    var errorDescription: String? {
        switch self {
        case .unsupportedCollectType:
            return String(localized: "Bangumi 不支持在 App 内取消追番，请到网站删除")
        case .missingToken:
            return String(localized: "未配置 Bangumi 访问令牌")
        }
    }
}
