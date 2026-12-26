import CryptoKit
import Foundation
import os

struct DanmakuComment: Identifiable, Hashable, Sendable, Codable {
    let id: Int
    let time: Double
    let mode: Int
    let colorValue: Int
    let text: String
    let source: String
}

enum DanmakuFetchResult: Sendable {
    case success([DanmakuComment])
    case empty
    case unavailable(String)
    case failed(String)
}

struct DanmakuSearchAnime: Identifiable, Hashable, Sendable {
    let animeID: Int
    let animeTitle: String
    let typeDescription: String

    var id: Int { animeID }
}

struct DanmakuEpisode: Identifiable, Hashable, Sendable {
    let episodeID: Int
    let episodeTitle: String

    var id: Int { episodeID }
}

struct DanDanCustomConfiguration: Sendable {
    var baseURL = ""
    var requestHeaders: [String: String] = [:]
}

struct DanDanResolvedCredentials: Sendable {
    let baseURL: String
    let appID: String
    let secret: String
    let requestHeaders: [String: String]
}

enum DanDanRuntimeConfiguration {
    private static let state = OSAllocatedUnfairLock(
        initialState: DanDanCustomConfiguration()
    )

    static var current: DanDanCustomConfiguration {
        state.withLock { $0 }
    }

    static func apply(baseURL: String, requestHeaders: [String: String]) {
        state.withLock {
            $0 = DanDanCustomConfiguration(
                baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
                requestHeaders: requestHeaders
            )
        }
    }
}

enum DanDanRequestHeaders {
    static func parse(_ source: String) throws -> [String: String] {
        var headers: [String: String] = [:]
        let lines = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)

        for rawLine in lines {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            guard let separator = line.firstIndex(of: ":") else {
                throw DanmakuError.invalidRequestHeaders
            }

            let name = String(line[..<separator])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(line[line.index(after: separator)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !value.isEmpty else {
                throw DanmakuError.invalidRequestHeaders
            }
            guard name.unicodeScalars.allSatisfy({ scalar in
                scalar.isASCII && (
                    scalar.properties.isAlphabetic
                        || scalar.properties.numericType != nil
                        || "!#$%&'*+-.^_`|~".unicodeScalars.contains(scalar)
                )
            }) else {
                throw DanmakuError.invalidRequestHeaders
            }

            headers[name.lowercased()] = value
        }
        return headers
    }
}

enum DanDanCredentials {
    static let defaultBaseURL = "https://api.dandanplay.net"

    static var packagedBaseURL: String {
        let value = value(forInfoKey: "DanDanApiUrl")
        return value.isEmpty ? defaultBaseURL : value
    }

    static var packagedAppID: String { value(forInfoKey: "DanDanAppId") }
    static var packagedSecret: String { value(forInfoKey: "DanDanAppSecret") }

    static var resolved: DanDanResolvedCredentials {
        let custom = DanDanRuntimeConfiguration.current
        return DanDanResolvedCredentials(
            baseURL: normalizedBaseURL(custom.baseURL.isEmpty ? packagedBaseURL : custom.baseURL),
            appID: packagedAppID,
            secret: packagedSecret,
            requestHeaders: custom.requestHeaders
        )
    }

    static var isConfigured: Bool {
        let credentials = resolved
        return (!credentials.appID.isEmpty && !credentials.secret.isEmpty)
            || !credentials.requestHeaders.isEmpty
    }

    static func normalizedBaseURL(_ value: String) -> String {
        var result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasSuffix("/"), !result.hasSuffix("://") {
            result.removeLast()
        }
        return result
    }

    private static func value(forInfoKey infoKey: String) -> String {
        let bundleValue = (Bundle.main.object(forInfoDictionaryKey: infoKey) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !bundleValue.hasPrefix("$("), !bundleValue.hasPrefix("${") else { return "" }
        return bundleValue
    }
}

enum DanDanSignature {
    static func make(appID: String, secret: String, path: String, timestamp: Int) -> String {
        let raw = appID + String(timestamp) + path + secret
        let digest = SHA256.hash(data: Data(raw.utf8))
        return Data(digest).base64EncodedString()
    }
}

enum DanmakuError: LocalizedError {
    case badURL
    case badResponse
    case invalidRequestHeaders
    case unauthorized
    case status(Int)

    var errorDescription: String? {
        switch self {
        case .badURL: String(localized: "弹幕地址无效")
        case .badResponse: String(localized: "弹幕接口返回了无效响应")
        case .invalidRequestHeaders: String(localized: "请求头格式错误，每行需填写 Header: Value")
        case .unauthorized: String(localized: "弹幕接口需要有效的 DanDanPlay 凭据")
        case .status(429): String(localized: "今日弹幕请求次数已达上限")
        case .status(let code): String(localized: "弹幕接口返回 HTTP \(String(describing: code))")
        }
    }
}

enum DanmakuAPI {
    private static let sessionProvider = ProxyAwareURLSession {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        KazumiNetworkPolicy.applyProxy(to: configuration)
        return configuration
    }

    private static var session: URLSession { sessionProvider.session }

    // MARK: - 对外

    static func fetch(bangumiID: Int, episode: Int) async -> DanmakuFetchResult {
        guard DanDanCredentials.isConfigured else {
            return .unavailable(String(localized: "未配置 DanDanPlay 凭据，无法加载弹幕"))
        }
        do {
            let danDanID = try await danDanBangumiID(bgmID: bangumiID)
            guard danDanID > 0 else {
                return .unavailable(String(localized: "DanDanPlay 没有这部番的记录"))
            }
            let comments = try await comments(danDanBangumiID: danDanID, episode: episode)
            guard !comments.isEmpty else {
                return .empty
            }
            return .success(comments)
        } catch {
            KazumiLog.danmaku.error(
                "弹幕加载失败 \(error.localizedDescription, privacy: .public)"
            )
            KazumiLogBuffer.player("弹幕加载失败：\(error.localizedDescription)")
            return .failed(error.localizedDescription)
        }
    }

    // MARK: - 接口

    private static let animeIDCache = OSAllocatedUnfairLock<[Int: Int]>(initialState: [:])
    private static let episodesCache = OSAllocatedUnfairLock<[Int: [DanmakuEpisode]]>(initialState: [:])

    static func cachedEpisodes(bangumiID: Int) -> [DanmakuEpisode]? {
        episodesCache.withLock { $0[bangumiID] }
    }

    static func danDanBangumiID(bgmID: Int) async throws -> Int {
        if let cached = animeIDCache.withLock({ $0[bgmID] }) {
            return cached
        }
        let path = "/api/v2/bangumi/bgmtv/\(bgmID)"
        let data = try await get(path: path)
        let decoded = try JSONDecoder().decode(BangumiResponse.self, from: data)
        let id = decoded.bangumi.animeId
        animeIDCache.withLock { $0[bgmID] = id }
        if let rawEpisodes = decoded.bangumi.episodes, !rawEpisodes.isEmpty {
            let mapped = rawEpisodes.map { DanmakuEpisode(episodeID: $0.episodeId, episodeTitle: $0.episodeTitle) }
            episodesCache.withLock { $0[bgmID] = mapped }
        }
        return id
    }

    static func comments(danDanBangumiID: Int, episode: Int) async throws -> [DanmakuComment] {
        let episodeID = "\(danDanBangumiID)\(String(format: "%04d", max(0, episode)))"
        return try await comments(episodeID: episodeID)
    }

    static func comments(episodeID: String) async throws -> [DanmakuComment] {
        let path = "/api/v2/comment/\(episodeID)"
        let data = try await get(
            path: path,
            query: [
                URLQueryItem(name: "withRelated", value: "true"),
                URLQueryItem(name: "chConvert", value: "1"),
            ]
        )
        return try parseComments(data)
    }

    static func searchAnimes(_ keyword: String) async throws -> [DanmakuSearchAnime] {
        let data = try await get(
            path: "/api/v2/search/episodes",
            query: [
                URLQueryItem(name: "anime", value: keyword),
                URLQueryItem(name: "v2", value: "true"),
            ]
        )
        return try JSONDecoder().decode(SearchResponse.self, from: data).animes.map {
            DanmakuSearchAnime(
                animeID: $0.animeId,
                animeTitle: $0.animeTitle,
                typeDescription: $0.typeDescription ?? ""
            )
        }
    }

    static func episodes(animeID: Int) async throws -> [DanmakuEpisode] {
        let data = try await get(path: "/api/v2/bangumi/\(animeID)")
        return try JSONDecoder().decode(EpisodesResponse.self, from: data).bangumi.episodes.map {
            DanmakuEpisode(episodeID: $0.episodeId, episodeTitle: $0.episodeTitle)
        }
    }

    static func testConnection(baseURL: String, requestHeaders: String) async throws {
        let headers = try DanDanRequestHeaders.parse(requestHeaders)
        let credentials = DanDanResolvedCredentials(
            baseURL: DanDanCredentials.normalizedBaseURL(
                baseURL.isEmpty ? DanDanCredentials.packagedBaseURL : baseURL
            ),
            appID: DanDanCredentials.packagedAppID,
            secret: DanDanCredentials.packagedSecret,
            requestHeaders: headers
        )
        let data = try await get(
            path: "/api/v2/search/episodes",
            query: [
                URLQueryItem(name: "anime", value: "kazumi"),
                URLQueryItem(name: "v2", value: "true"),
            ],
            credentials: credentials
        )
        guard (try? JSONSerialization.jsonObject(with: data)) != nil else {
            throw DanmakuError.badResponse
        }
    }

    // MARK: - 请求

    private static func get(
        path: String,
        query: [URLQueryItem] = [],
        credentials: DanDanResolvedCredentials = DanDanCredentials.resolved
    ) async throws -> Data {
        guard var components = URLComponents(string: credentials.baseURL + path) else {
            throw DanmakuError.badURL
        }
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw DanmakuError.badURL }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(HTTPHeaders.randomUserAgent(), forHTTPHeaderField: "User-Agent")
        request.setValue("1", forHTTPHeaderField: "X-Auth")

        let appID = credentials.appID
        let secret = credentials.secret
        if !appID.isEmpty, !secret.isEmpty {
            let timestamp = Int(Date().timeIntervalSince1970)
            request.setValue(appID, forHTTPHeaderField: "X-AppId")
            request.setValue("\(timestamp)", forHTTPHeaderField: "X-Timestamp")
            request.setValue(
                DanDanSignature.make(
                    appID: appID,
                    secret: secret,
                    path: path,
                    timestamp: timestamp
                ),
                forHTTPHeaderField: "X-Signature"
            )
        }
        for (name, value) in credentials.requestHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw DanmakuError.badResponse
        }
        switch http.statusCode {
        case 200...299:
            return data
        case 401, 403:
            throw DanmakuError.unauthorized
        default:
            throw DanmakuError.status(http.statusCode)
        }
    }

    // MARK: - 解析

    private struct BangumiResponse: Decodable {
        struct Item: Decodable {
            let animeId: Int
            let episodes: [EpisodesResponse.Bangumi.Episode]?
        }

        let bangumi: Item
    }

    private struct CommentsResponse: Decodable {
        struct Item: Decodable {
            let p: String
            let m: String
        }

        let comments: [Item]
    }

    private struct SearchResponse: Decodable {
        struct Item: Decodable {
            let animeId: Int
            let animeTitle: String
            let typeDescription: String?
        }

        let animes: [Item]
    }

    private struct EpisodesResponse: Decodable {
        struct Bangumi: Decodable {
            struct Episode: Decodable {
                let episodeId: Int
                let episodeTitle: String
            }

            let episodes: [Episode]
        }

        let bangumi: Bangumi
    }

    private static func parseComments(_ data: Data) throws -> [DanmakuComment] {
        let decoded = try JSONDecoder().decode(CommentsResponse.self, from: data)
        var result: [DanmakuComment] = []
        result.reserveCapacity(min(decoded.comments.count, 6000))

        for (index, item) in decoded.comments.prefix(6000).enumerated() {
            let text = item.m.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let parts = item.p.split(
                separator: ",",
                maxSplits: 3,
                omittingEmptySubsequences: false
            )
            guard parts.count >= 3, let time = Double(parts[0]), time >= 0 else { continue }
            let mode = Int(parts[1]) ?? 1
            let colorValue = Int(parts[2]) ?? 0xFFFFFF
            let source = parts.count > 3 ? String(parts[3]).trimmingCharacters(in: .whitespaces) : ""
            result.append(
                DanmakuComment(
                    id: index,
                    time: time,
                    mode: mode,
                    colorValue: colorValue,
                    text: text,
                    source: source
                )
            )
        }
        return result.sorted { $0.time < $1.time }
    }
}
