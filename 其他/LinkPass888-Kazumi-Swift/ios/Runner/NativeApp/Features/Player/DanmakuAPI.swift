//
//  DanmakuAPI.swift
//  Kazumi
//
//  DanDanPlay 弹幕接口的原生实现，对应
//  lib/request/apis/danmaku_api.dart + lib/request/clients/danmaku_client.dart：
//
//   1. `GET /api/v2/bangumi/bgmtv/{bgmId}` 把 Bangumi 的 subject id 换成
//      DanDanPlay 的 animeId（对应 getDanDanBangumiIDByBgmBangumiID）；
//   2. `GET /api/v2/comment/{animeId}{第几集补足四位}?withRelated=true&chConvert=1`
//      取这一集的弹幕（对应 getDanDanmaku）。
//
//  内置接口需要 AppId / 签名：签名算法为
//  base64(sha256(appId + timestamp + path + secret))，与原版
//  lib/utils/crypto.dart 的 generateDandanSignature 完全一致。
//  内置凭据取 Info.plist 的 DanDanAppId / DanDanAppSecret（构建时可通过
//  DANDAN_APP_ID / DANDAN_APP_SECRET 注入）。自定义接口可额外提供请求头，
//  同名请求头会覆盖内置请求头。
//

import CryptoKit
import Foundation
import os

/// 一条弹幕。字段对应 DanDanPlay 的 `p`：`time,mode,color,uid`。
///
/// * mode 1：滚动（从右往左）
/// * mode 4：底部固定
/// * mode 5：顶部固定
struct DanmakuComment: Identifiable, Hashable, Sendable, Codable {
    let id: Int
    let time: Double
    let mode: Int
    let colorValue: Int
    let text: String
    /// 这条弹幕的来路，取 DanDanPlay `p` 的第 4 段（BiliBili／Gamer／DanDanPlay）。
    /// 弹幕设置里三颗来源开关就是按它过滤的（main: _isDanmakuSourceEnabled）。
    let source: String
}

/// 一次取弹幕的结果，UI 据此决定提示文案。
enum DanmakuFetchResult: Sendable {
    case success([DanmakuComment])
    /// 这一集本来就没有弹幕。
    case empty
    /// 没有可用数据（未配置凭据 / DanDanPlay 没有这部番的记录）。
    case unavailable(String)
    /// 网络或接口失败。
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

/// DanDanPlay 的配置：自定义 API 地址和请求头优先，其余回退到安装包内置值。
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
        // 没有注入时 Xcode 可能把 `$(...)` 原样留下，这种情况按空处理。
        guard !bundleValue.hasPrefix("$("), !bundleValue.hasPrefix("${") else { return "" }
        return bundleValue
    }
}

/// 与原版 generateDandanSignature 一致。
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

    /// 代理变了就重建，见 `ProxyAwareURLSession`。
    private static var session: URLSession { sessionProvider.session }

    // MARK: - 对外

    /// 取某一集的弹幕。任何失败都折叠成 `.failed` / `.unavailable`，不抛错。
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
            return .failed(error.localizedDescription)
        }
    }

    // MARK: - 接口

    private static let animeIDCache = OSAllocatedUnfairLock<[Int: Int]>(initialState: [:])

    /// 对应 getDanDanBangumiIDByBgmBangumiID。返回 0 表示没有映射。
    static func danDanBangumiID(bgmID: Int) async throws -> Int {
        if let cached = animeIDCache.withLock({ $0[bgmID] }) {
            return cached
        }
        let path = "/api/v2/bangumi/bgmtv/\(bgmID)"
        let data = try await get(path: path)
        let decoded = try JSONDecoder().decode(BangumiResponse.self, from: data)
        let id = decoded.bangumi.animeId
        animeIDCache.withLock { $0[bgmID] = id }
        return id
    }

    /// 对应 getDanDanmaku：episodeId = animeId + 集数补足四位。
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
        // 本函数是非隔离 async，在通用执行器上跑：6000 条 JSON 解码 + 循环 +
        // 排序（主线程要 20~60ms）直接同步做，不占主线程。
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
            // maxSplits: 3 —— 前三段切开，剩下的整段就是来源（含可能出现的逗号）。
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
