import Foundation

final class PluginCookieStore: @unchecked Sendable {
    static let shared = PluginCookieStore()

    struct Cookie: Sendable, Equatable, Codable {
        var name: String
        var value: String
        var domain: String
        var path: String
        var isSecure: Bool? = nil
        var expires: Date? = nil
    }

    private struct Snapshot: Codable, Sendable {
        var jars: [String: [Cookie]]
        var userAgents: [String: String]
    }

    private static let storageKey = "kazumi.rule.cookies.v1"

    private let lock = NSLock()
    private let persistQueue = DispatchQueue(label: "com.kazumi.pluginCookieStore.persist", qos: .utility)
    private var jars: [String: [Cookie]] = [:]
    private var userAgents: [String: String] = [:]

    private init() {
        restore()
    }

    func saveFromWebView(pluginName: String, pageUrl: String, cookieString: String, userAgent: String?) {
        let trimmedUA = userAgent?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validUA = (trimmedUA?.isEmpty == false) ? trimmedUA : nil

        let trimmedCookies = cookieString.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed: [Cookie]
        if !trimmedCookies.isEmpty,
           let host = URLComponents(string: pageUrl)?.host, !host.isEmpty {
            parsed = parse(trimmedCookies, host: host)
        } else {
            parsed = []
        }

        guard validUA != nil || !parsed.isEmpty else { return }

        lock.lock()
        if let validUA {
            userAgents[pluginName] = validUA
        }
        if !parsed.isEmpty {
            var jar = jars[pluginName] ?? []
            for cookie in parsed {
                if let index = jar.firstIndex(where: { $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path }) {
                    jar[index] = cookie
                } else {
                    jar.append(cookie)
                }
            }
            jars[pluginName] = jar
        }
        let snapshot = Snapshot(jars: jars, userAgents: userAgents)
        lock.unlock()
        persist(snapshot)

        if !parsed.isEmpty {
            KazumiLog.plugin.info(
                "[PluginCookieStore] Saved \(parsed.count) cookies for \(pluginName, privacy: .public)"
            )
        }
    }

    func saveFromLoginWebView(
        pluginName: String,
        cookies: [Cookie],
        userAgent: String?
    ) {
        guard !cookies.isEmpty || userAgent != nil else { return }
        lock.lock()
        if let userAgent {
            let trimmed = userAgent.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { userAgents[pluginName] = trimmed }
        }
        var jar = jars[pluginName] ?? []
        for raw in cookies {
            var cookie = raw
            cookie.domain = Self.normalizedDomain(cookie.domain)
            if let index = jar.firstIndex(where: {
                $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path
            }) {
                jar[index] = cookie
            } else {
                jar.append(cookie)
            }
        }
        jars[pluginName] = jar
        let snapshot = Snapshot(jars: jars, userAgents: userAgents)
        lock.unlock()
        persist(snapshot)
        KazumiLog.plugin.info(
            "[PluginCookieStore] Login saved \(cookies.count) cookies for \(pluginName, privacy: .public)"
        )
    }

    func saveFromResponse(pluginName: String, cookies: [Cookie]) {
        guard !cookies.isEmpty else { return }
        lock.lock()
        var jar = jars[pluginName] ?? []
        let now = Date()
        for raw in cookies {
            var cookie = raw
            cookie.domain = Self.normalizedDomain(cookie.domain)
            let index = jar.firstIndex(where: {
                $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path
            })
            if let expires = cookie.expires, expires <= now {
                if let index { jar.remove(at: index) }
            } else if let index {
                jar[index] = cookie
            } else {
                jar.append(cookie)
            }
        }
        jars[pluginName] = jar.isEmpty ? nil : jar
        let snapshot = Snapshot(jars: jars, userAgents: userAgents)
        lock.unlock()
        persist(snapshot)
    }

    // MARK: - 落盘

    private func persist() {
        lock.lock()
        let snapshot = Snapshot(jars: jars, userAgents: userAgents)
        lock.unlock()
        persist(snapshot)
    }

    private func persist(_ snapshot: Snapshot) {
        persistQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    private func restore() {
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        var normalizedJars: [String: [Cookie]] = [:]
        normalizedJars.reserveCapacity(snapshot.jars.count)
        for (pluginName, jar) in snapshot.jars {
            normalizedJars[pluginName] = jar.map { cookie in
                var normalized = cookie
                normalized.domain = Self.normalizedDomain(cookie.domain)
                return normalized
            }
        }
        jars = normalizedJars
        userAgents = snapshot.userAgents
    }

    private func parse(_ raw: String, host: String) -> [Cookie] {
        let normalizedHost = Self.normalizedDomain(host)
        var cookies: [Cookie] = []
        for part in raw.split(separator: ";", omittingEmptySubsequences: false) {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let separator = trimmed.firstIndex(of: "=") else { continue }
            let name = String(trimmed[trimmed.startIndex..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { continue }
            let value = String(trimmed[trimmed.index(after: separator)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            cookies.append(Cookie(name: name, value: value, domain: normalizedHost, path: "/"))
        }
        return cookies
    }

    func hasCookies(pluginName: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        return jars[pluginName]?.contains { cookie in
            cookie.expires.map { $0 > now } ?? true
        } ?? false
    }

    func cookies(pluginName: String, url: String) -> [Cookie] {
        guard let components = URLComponents(string: url) else { return [] }
        let host = (components.host ?? "").lowercased()
        let isHTTPS = components.scheme?.lowercased() == "https"
        let requestPath = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        lock.lock()
        let jar = jars[pluginName]
        lock.unlock()
        guard let jar else { return [] }
        let now = Date()
        return jar.filter { cookie in
            if let expires = cookie.expires, expires <= now { return false }
            if cookie.isSecure == true, !isHTTPS { return false }
            let domain = cookie.domain
            let domainMatches = !host.isEmpty && (host == domain || host.hasSuffix(".\(domain)"))
            return domainMatches && pathMatches(requestPath: requestPath, cookiePath: cookie.path)
        }
    }

    static func normalizedDomain(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasPrefix(".") { value.removeFirst() }
        return value
    }

    private func pathMatches(requestPath: String, cookiePath: String) -> Bool {
        if requestPath == cookiePath { return true }
        if !requestPath.hasPrefix(cookiePath) { return false }
        return cookiePath.hasSuffix("/") || requestPath.dropFirst(cookiePath.count).hasPrefix("/")
    }

    func cookieHeader(pluginName: String, url: String) -> String {
        cookies(pluginName: pluginName, url: url)
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
    }

    func userAgent(for pluginName: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return userAgents[pluginName]
    }

    func clear(pluginName: String) {
        lock.lock()
        jars[pluginName] = nil
        userAgents[pluginName] = nil
        let snapshot = Snapshot(jars: jars, userAgents: userAgents)
        lock.unlock()
        persist(snapshot)
    }

    func clearAll() {
        lock.lock()
        jars.removeAll()
        userAgents.removeAll()
        let snapshot = Snapshot(jars: jars, userAgents: userAgents)
        lock.unlock()
        persist(snapshot)
    }
}
