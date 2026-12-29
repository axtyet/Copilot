import Foundation
import os

struct PluginCatalogSource: Codable, Hashable, Sendable {
    let url: String
    let name: String
    let isBuiltIn: Bool

    init(url: String, name: String, isBuiltIn: Bool = false) {
        self.url = url
        self.name = name
        self.isBuiltIn = isBuiltIn
    }

    var indexURL: String {
        KazumiEndpoints.indexURL(for: url)
    }

    var shopBaseURL: String {
        KazumiEndpoints.shopBaseURL(for: url)
    }
}

enum KazumiEndpoints {
    static let officialPluginShop = "https://raw.githubusercontent.com/Predidit/KazumiRules/main/"
    static let officialPluginShopIndex = officialPluginShop + "index.json"
    private static let customPluginShopKey = "customRulesRepositoryURL"
    private static let sourcesKey = "pluginCatalogSources"

    static var customPluginShop: String? {
        let value = UserDefaults.standard.string(forKey: customPluginShopKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }

    static func indexURL(for repositoryURL: String) -> String {
        let trimmed = repositoryURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { return trimmed }
        if url.pathExtension.lowercased() == "json" {
            return trimmed
        }
        return shopBaseURL(for: trimmed) + "index.json"
    }

    static func shopBaseURL(for repositoryURL: String) -> String {
        let trimmed = repositoryURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { return trimmed }
        if url.pathExtension.lowercased() == "json" {
            let root = url.deletingLastPathComponent().absoluteString
            return root.hasSuffix("/") ? root : root + "/"
        }
        return trimmed.hasSuffix("/") ? trimmed : trimmed + "/"
    }

    static var pluginShopSources: [PluginCatalogSource] {
        if let data = UserDefaults.standard.data(forKey: sourcesKey),
           let sources = try? JSONDecoder().decode([PluginCatalogSource].self, from: data) {
            return sources
        }
        if let customPluginShop, !customPluginShop.isEmpty {
            let name = RulesRepositoryNaming.defaultName(
                for: customPluginShop,
                existingNames: [RulesRepositoryNaming.builtInName]
            )
            return [PluginCatalogSource(url: customPluginShop, name: name, isBuiltIn: false)]
        }
        return [PluginCatalogSource(url: officialPluginShopIndex, name: RulesRepositoryNaming.builtInName, isBuiltIn: true)]
    }

    static func setPluginShopSources(_ sources: [PluginCatalogSource]) {
        guard let data = try? JSONEncoder().encode(sources) else { return }
        UserDefaults.standard.set(data, forKey: sourcesKey)
    }

    static func setCustomPluginShop(_ value: String?) {
        if let value, !value.isEmpty {
            UserDefaults.standard.set(value, forKey: customPluginShopKey)
        } else {
            UserDefaults.standard.removeObject(forKey: customPluginShopKey)
        }
    }

    static let ghProxyMirror = "https://gh-proxy.org/"
    static let ghfastMirror = "https://ghfast.top/"
    static let gitcodeMirror = "https://raw.gitcode.com/gh_mirrors/ka/KazumiRules/raw/main/"
}

enum RulesMirror: String, Sendable, CaseIterable {
    case direct
    case ghProxy
    case ghfast
    case gitcode

    var shortTitle: String {
        switch self {
        case .ghProxy: "gh-proxy"
        case .ghfast: "ghfast"
        case .gitcode: "GitCode"
        case .direct: String(localized: "直连")
        }
    }

    var note: String {
        switch self {
        case .ghProxy: String(localized: "默认镜像")
        case .ghfast: String(localized: "备用镜像")
        case .gitcode: String(localized: "国内镜像")
        case .direct: String(localized: "不走镜像")
        }
    }
}

final class RulesRepoClient: Sendable {
    static let shared = RulesRepoClient()

    static let mirror = OSAllocatedUnfairLock(initialState: RulesMirror.ghProxy)

    static var currentMirror: RulesMirror {
        mirror.withLock { $0 }
    }

    private static let bangumiMalPagesBase = "https://linkpass888.github.io/bangumi-mal/"
    private static let bangumiMalRawBases = [
        "https://raw.githubusercontent.com/LinkPass888/bangumi-mal/main/",
        "https://raw.githubusercontent.com/LinkPass888/bangumi-mal/gh-pages/",
    ]

    private let sessionProvider: ProxyAwareURLSession

    private var session: URLSession { sessionProvider.session }

    init() {
        sessionProvider = ProxyAwareURLSession {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 24
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            KazumiNetworkPolicy.applyProxy(to: config)
            return config
        }
    }

    func getText(_ url: String) async throws -> String {
        let finalURL = Self.mirrored(url)
        var request = URLRequest(url: URL(string: finalURL) ?? URL(string: url) ?? KazumiAppInfo.projectURL)
        request.httpMethod = "GET"
        request.setValue(HTTPHeaders.randomUserAgent(), forHTTPHeaderField: "user-agent")
        KazumiLog.network.debug("Rules repo GET \(finalURL, privacy: .public)")
        do {
            let (data, response) = try await session.data(for: request)
            let body = String(data: data, encoding: .utf8) ?? ""
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw NetworkError.badResponse(status: http.statusCode, body: body, headers: [:]) 
            }
            return body
        } catch let error as URLError {
            if error.code == .cancelled { throw NetworkError.cancelled }
            throw NetworkError.transport(error.localizedDescription)
        }
    }

    static func mirrored(_ url: String) -> String {
        mirrored(url, mirror: currentMirror)
    }

    static func mirrored(_ url: String, mirror: RulesMirror) -> String {
        guard mirror != .direct else { return url }
        if url.hasPrefix(KazumiEndpoints.officialPluginShop) {
            let path = url.dropFirst(KazumiEndpoints.officialPluginShop.count)
            switch mirror {
            case .ghProxy: return KazumiEndpoints.ghProxyMirror + url
            case .ghfast: return KazumiEndpoints.ghfastMirror + url
            case .gitcode: return KazumiEndpoints.gitcodeMirror + path
            case .direct: return url
            }
        }
        if url.hasPrefix("https://raw.githubusercontent.com/") || url.hasPrefix("https://github.com/") {
            switch mirror {
            case .ghfast: return KazumiEndpoints.ghfastMirror + url
            case .ghProxy, .gitcode: return KazumiEndpoints.ghProxyMirror + url
            case .direct: return url
            }
        }
        return url
    }

    static func bangumiMalURLs(relativePath: String, mirror: RulesMirror = currentMirror) -> [URL] {
        let trimmed = relativePath.hasPrefix("/") ? String(relativePath.dropFirst()) : relativePath
        if mirror == .direct {
            return [URL(string: bangumiMalPagesBase + trimmed)].compactMap { $0 }
        }
        return bangumiMalRawBases.compactMap { base in
            URL(string: mirrored(base + trimmed, mirror: mirror))
        }
    }

    func measureLatency(for mirror: RulesMirror) async -> Int? {
        let urlString = Self.mirrored(KazumiEndpoints.officialPluginShop + "index.json", mirror: mirror)
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("bytes=0-0", forHTTPHeaderField: "range")
        request.setValue(HTTPHeaders.randomUserAgent(), forHTTPHeaderField: "user-agent")
        request.timeoutInterval = 3
        let start = Date()
        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<400).contains(http.statusCode) else { return nil }
            return Int(Date().timeIntervalSince(start) * 1000)
        } catch {
            return nil
        }
    }
}
