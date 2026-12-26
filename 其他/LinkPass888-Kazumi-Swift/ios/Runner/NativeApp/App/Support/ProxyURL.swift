import Foundation

enum ProxyURL {
    static func parse(_ text: String) -> (host: String, port: Int)? {
        var hostPort = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hostPort.isEmpty else { return nil }

        for prefix in ["http://", "https://"] where hostPort.lowercased().hasPrefix(prefix) {
            hostPort.removeFirst(prefix.count)
        }

        let parts = hostPort.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, let port = Int(parts[1]) else { return nil }
        return (String(parts[0]), port)
    }

    static func formatted(_ text: String) -> String? {
        guard let parsed = parse(text) else { return nil }
        return "http://\(parsed.host):\(parsed.port)"
    }

    static func hostPort(_ text: String) -> String? {
        guard let parsed = parse(text) else { return nil }
        return "\(parsed.host):\(parsed.port)"
    }

    static func test(proxy: String, target: String, timeout: TimeInterval = 10) async -> Bool {
        guard let parsed = parse(proxy), let url = URL(string: target) else { return false }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.connectionProxyDictionary = KazumiNetworkPolicy.proxyDictionary(
            host: parsed.host,
            port: parsed.port
        )
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        do {
            let (_, response) = try await session.data(from: url)
            if let http = response as? HTTPURLResponse, http.statusCode == 407 { return false }
            return response is HTTPURLResponse
        } catch {
            return false
        }
    }
}
