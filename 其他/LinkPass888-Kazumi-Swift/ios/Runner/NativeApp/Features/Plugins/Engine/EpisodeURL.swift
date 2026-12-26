import Foundation

enum EpisodeURL {
    struct Base: Sendable {
        fileprivate let resolved: ResolvedURL?
        fileprivate let foundationURL: URL?
        fileprivate let isValid: Bool
        fileprivate let isHttp: Bool

        fileprivate init(baseUrl: String) {
            let trimmed = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            if let parsed = EpisodeURL.parse(trimmed), !parsed.scheme.isEmpty, !parsed.host.isEmpty {
                self.resolved = parsed
                self.foundationURL = URL(string: parsed.absoluteString)
                self.isValid = true
                self.isHttp = EpisodeURL.isHttpScheme(parsed.scheme)
            } else {
                self.resolved = nil
                self.foundationURL = nil
                self.isValid = false
                self.isHttp = false
            }
        }
    }

    static func prepareBase(_ baseUrl: String) -> Base {
        Base(baseUrl: baseUrl)
    }

    static func normalize(baseUrl: String, raw: String) -> String {
        normalize(base: prepareBase(baseUrl), raw: raw)
    }

    static func normalize(base: Base, raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var resolved: ResolvedURL?
        if let absolute = parse(trimmed), !absolute.scheme.isEmpty, !absolute.host.isEmpty {
            resolved = absolute
        } else if base.isValid, let parsedBase = base.resolved {
            resolved = resolve(trimmed, against: parsedBase, baseFoundationURL: base.foundationURL)
        }

        guard var output = resolved, !output.host.isEmpty else { return trimmed }

        if let parsedBase = base.resolved, base.isValid, base.isHttp, isHttpScheme(output.scheme),
           output.scheme != parsedBase.scheme, output.host == parsedBase.host,
           output.hasPort == parsedBase.hasPort,
           (!output.hasPort || output.port == parsedBase.port) {
            output.scheme = parsedBase.scheme
        }

        while output.path.count > 1 && output.path.hasSuffix("/") {
            output.path.removeLast()
        }
        if output.query.isEmpty { output.query = "" }
        if output.fragment.isEmpty { output.fragment = "" }

        return output.absoluteString
    }

    private static func isHttpScheme(_ scheme: String) -> Bool {
        scheme == "http" || scheme == "https"
    }

    fileprivate struct ResolvedURL: Sendable {
        var scheme: String
        var host: String
        var port: Int?
        var user: String?
        var password: String?
        var path: String
        var query: String
        var fragment: String

        var hasPort: Bool { port != nil }

        var absoluteString: String {
            var components = URLComponents()
            components.scheme = scheme
            components.host = host
            if let port { components.port = port }
            components.user = user
            components.password = password
            components.percentEncodedPath = path
            if !query.isEmpty { components.percentEncodedQuery = query }
            if !fragment.isEmpty { components.percentEncodedFragment = fragment }
            return components.string ?? ""
        }
    }

    private static func parse(_ string: String) -> ResolvedURL? {
        guard let components = URLComponents(string: string) else { return nil }
        let host = components.host ?? ""
        return ResolvedURL(
            scheme: components.scheme ?? "",
            host: host,
            port: components.port,
            user: components.user,
            password: components.password,
            path: components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath,
            query: components.percentEncodedQuery ?? "",
            fragment: components.percentEncodedFragment ?? ""
        )
    }

    private static func resolve(_ reference: String, against base: ResolvedURL, baseFoundationURL: URL?) -> ResolvedURL? {
        guard let rawReference = URL(string: reference) else { return nil }
        guard let resolved = URL(string: rawReference.relativeString, relativeTo: baseFoundationURL)?.absoluteURL,
              let components = URLComponents(url: resolved, resolvingAgainstBaseURL: true) else {
            return nil
        }
        let host = components.host ?? ""
        guard !host.isEmpty else { return nil }
        return ResolvedURL(
            scheme: components.scheme ?? base.scheme,
            host: host,
            port: components.port,
            user: components.user,
            password: components.password,
            path: components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath,
            query: components.percentEncodedQuery ?? "",
            fragment: components.percentEncodedFragment ?? ""
        )
    }
}
