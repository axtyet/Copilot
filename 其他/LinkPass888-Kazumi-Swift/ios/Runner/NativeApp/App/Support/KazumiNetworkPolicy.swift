import Foundation
import os

enum ImageAcceleration: String, Sendable {
    case direct
    case mirror
}

enum KazumiNetworkPolicy {
    private struct State: Sendable {
        var imageAcceleration: ImageAcceleration = .direct
        var proxyURL: String = ""
        var proxyGeneration: Int = 0
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static var imageAcceleration: ImageAcceleration {
        get { state.withLock { $0.imageAcceleration } }
        set { state.withLock { $0.imageAcceleration = newValue } }
    }

    static var proxyURL: String {
        get { state.withLock { $0.proxyURL } }
        set {
            state.withLock {
                guard $0.proxyURL != newValue else { return }
                $0.proxyURL = newValue
                $0.proxyGeneration += 1
            }
        }
    }

    static var proxyGeneration: Int {
        state.withLock { $0.proxyGeneration }
    }

    static let requestSession = ProxyAwareURLSession {
        let configuration = URLSessionConfiguration.default
        KazumiNetworkPolicy.applyProxy(to: configuration)
        return configuration
    }

    static func applyProxy(to configuration: URLSessionConfiguration) {
        guard !proxyURL.isEmpty, let parsed = ProxyURL.parse(proxyURL) else {
            configuration.connectionProxyDictionary = nil
            return
        }
        configuration.connectionProxyDictionary = proxyDictionary(host: parsed.host, port: parsed.port)
    }

    static func proxyDictionary(host: String, port: Int) -> [AnyHashable: Any] {
        [
            "HTTPEnable": 1,
            "HTTPProxy": host,
            "HTTPPort": port,
            "HTTPSEnable": 1,
            "HTTPSProxy": host,
            "HTTPSPort": port,
        ]
    }
}

final class ProxyAwareURLSession: @unchecked Sendable {
    private struct State: Sendable {
        var generation = -1
        var session: URLSession?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let configuration: @Sendable () -> URLSessionConfiguration

    init(configuration: @escaping @Sendable () -> URLSessionConfiguration) {
        self.configuration = configuration
    }

    deinit {
        lock.withLock { $0.session }?.finishTasksAndInvalidate()
    }

    var session: URLSession {
        let generation = KazumiNetworkPolicy.proxyGeneration
        let (resolved, obsolete) = lock.withLock { state -> (URLSession, URLSession?) in
            if let session = state.session, state.generation == generation {
                return (session, nil)
            }
            let previous = state.session
            let session = URLSession(configuration: configuration())
            state.session = session
            state.generation = generation
            return (session, previous)
        }
        obsolete?.finishTasksAndInvalidate()
        return resolved
    }
}

enum BangumiImageRewriter {
    private static let apiImageKinds: Set<String> = ["subjects", "characters", "persons"]

    static func isBangumiImage(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        if url.host == "lain.bgm.tv" { return true }
        return isAPIImage(url)
    }

    private static func isAPIImage(_ url: URL) -> Bool {
        guard url.host == "api.bgm.tv" else { return false }
        let segments = url.pathComponents.filter { $0 != "/" }
        guard segments.count == 4, segments[0] == "v0", segments[3] == "image" else { return false }
        guard apiImageKinds.contains(segments[1]) else { return false }
        guard let id = Int(segments[2]), id > 0 else { return false }
        return true
    }

    static func rewritten(_ url: URL) -> URL {
        guard KazumiNetworkPolicy.imageAcceleration == .mirror, isBangumiImage(url) else {
            return url
        }
        let source = url.host.map { host in
            host + url.path + (url.query.map { "?\($0)" } ?? "")
        } ?? ""
        var components = URLComponents()
        components.scheme = "https"
        components.host = "wsrv.nl"
        components.path = "/"
        var items = [URLQueryItem(name: "url", value: source)]
        if url.path.lowercased().hasSuffix(".gif") {
            items.append(URLQueryItem(name: "n", value: "-1"))
        }
        components.queryItems = items
        return components.url ?? url
    }
}
