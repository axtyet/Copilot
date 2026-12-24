import Foundation

/// Restricts credential-bearing operations initiated by a book source to the
/// source's exact origin (scheme, host, and effective port).
struct SourceOriginPolicy {
    static func allowsCredentialAccess(to resourceURL: URL, sourceKey: String) -> Bool {
        guard let resourceScheme = resourceURL.scheme?.lowercased(),
              resourceScheme == "https" || resourceScheme == "http",
              let resourceHost = canonicalHost(resourceURL.host),
              let sourceURL = sourceURL(from: sourceKey),
              let sourceScheme = sourceURL.scheme?.lowercased(),
              let sourceHost = canonicalHost(sourceURL.host) else {
            return false
        }

        return resourceScheme == sourceScheme
            && resourceHost == sourceHost
            && effectivePort(resourceURL) == effectivePort(sourceURL)
    }

    static func allowsCredentialAccess(to resourceURLString: String, sourceKey: String) -> Bool {
        guard let resourceURL = URL(string: resourceURLString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return false
        }
        return allowsCredentialAccess(to: resourceURL, sourceKey: sourceKey)
    }

    private static func sourceURL(from sourceKey: String) -> URL? {
        let trimmed = sourceKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed)
    }

    private static func canonicalHost(_ host: String?) -> String? {
        guard let host else { return nil }
        let value = host.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        return value.isEmpty ? nil : value
    }

    private static func effectivePort(_ url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }
}

/// Cookie authority follows the source's persisted write ledger. It is
/// evaluated for every destination, including each redirect hop.
enum SourceCookiePolicy {
    static func allowsAccess(
        to url: URL,
        sourceKey: String?,
        allowsInsecureHTTP: Bool,
        cookieManager: CookieManager
    ) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "https" || (scheme == "http" && allowsInsecureHTTP),
              let host = url.host, !host.isEmpty else { return false }
        guard let sourceKey, !sourceKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return true
        }
        return SourceOriginPolicy.allowsCredentialAccess(to: url, sourceKey: sourceKey)
            || ShushanLoginProfile.allowsCredentialAccess(to: url, sourceKey: sourceKey)
            || cookieManager.sourceHasWrittenCookies(to: host, sourceKey: sourceKey)
    }
}

/// This aggregate source has a logical identity, not a website origin. Its
/// 5.61 and v6 scripts declare these account/API servers. Authorize exact
/// origins only; redirects to other hosts still pass the normal per-hop gate.
enum ShushanLoginProfile {
    static let accountHeaderNames: Set<String> = ["x-api-key", "x-novel-token", "x-novel-public", "x-novel-deviceid"]

    static func matches(sourceKey: String) -> Bool {
        ["书山聚合", "🪩书山聚合"].contains(sourceKey.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The November 20 v6 source uses the same source key as 5.61.
    static func isV6(_ source: LegadoBookSource) -> Bool {
        switch source.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "🪩书山聚合": return true
        case "书山聚合":
            return source.loginUrl?.contains("/api/login") == true && source.searchUrl?.contains("/api/search") == true
        default: return false
        }
    }

    static func allowsCredentialAccess(to url: URL, sourceKey: String) -> Bool {
        guard matches(sourceKey: sourceKey), url.user == nil, url.password == nil,
              let host = url.host?.lowercased() else { return false }
        switch url.scheme?.lowercased() {
        case "https":
            return (url.port == nil || url.port == 443)
                && ["v1.vossc.com", "v2.vossc.com", "v3.vossc.com", "v4.vossc.com", "v5.vossc.com"].contains(host)
        case "http":
            // The enclosing policy permits insecure credentials only in the
            // capability build. Keep the source's two fallback ports exact.
            return url.port == 7001 && ["1.94.248.5", "113.44.163.166"].contains(host)
        default:
            return false
        }
    }
}

/// 含遇见：所有账号 / 内容接口都在源自己声明的 API 服务器上（明文 HTTP 的 IP）。
/// 这里只用来识别该源以便做登录校验，不放宽任何凭据 / Cookie 策略。
enum YujianLoginProfile {
    static func matches(sourceKey: String) -> Bool {
        sourceKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "https://api.whjcgn.online"
    }
}

/// 晴天系聚合源（光遇聚合等）：登录后把 `qttoken` Cookie 写到源声明的各条线路上，
/// 账号接口是 `/user_api`。按脚本结构识别，不放宽任何凭据 / Cookie 策略。
enum QingtianLoginProfile {
    static func matches(source: LegadoBookSource) -> Bool {
        let login = source.loginUrl ?? ""
        let lib = source.jsLib ?? ""
        return login.contains("qttoken") && login.contains("/user_api")
            && lib.contains("function request(") && lib.contains("function getToken(")
    }

    /// Presentation-only key recognition for Qingtian-family comment sheets
    /// (e.g. 光遇聚合 / 晴天聚合 / qingtian618.com). Never grants credential or cookie scope.
    static func matchesCommentSourceKey(_ sourceKey: String) -> Bool {
        let trimmed = sourceKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if DahuilangLoginProfile.matches(sourceKey: trimmed) { return true }
        if trimmed.contains("晴天") || trimmed.contains("光遇") { return true }
        let lowercased = trimmed.lowercased()
        if lowercased == "qingtian618.com" || lowercased.hasSuffix(".qingtian618.com") { return true }
        if let host = URL(string: trimmed)?.host?.lowercased(),
           host == "qingtian618.com" || host.hasSuffix(".qingtian618.com") {
            return true
        }
        return false
    }
}

/// Identifies aggregate sources whose Apple/iOS branch emits native `<comment>` tags
/// that must be converted before `LegadoHtmlFormatter.formatKeepImg` strips non-img tags.
enum NativeCommentSourceProfile {
    static func preservesNativeComments(for source: LegadoBookSource) -> Bool {
        DahuilangLoginProfile.matches(sourceKey: source.bookSourceUrl)
            || ShushanLoginProfile.matches(sourceKey: source.bookSourceUrl)
            || QingtianLoginProfile.matches(source: source)
            || QingtianLoginProfile.matchesCommentSourceKey(source.bookSourceUrl)
    }
}

/// The supplied 大灰狼 VIP source uses an opaque source identity and writes
/// qttoken/deviceId cookies through the source cookie bridge. Its declared
/// servers and explicitly selected custom server retain the normal write
/// ledger policy; matching this profile does not grant additional hosts.
enum DahuilangLoginProfile {
    static func matches(sourceKey: String) -> Bool {
        sourceKey.trimmingCharacters(in: .whitespacesAndNewlines) == "大灰狼融合VIP5.0"
    }

    static func allowsCookie(_ value: String, to url: URL, sourceKey: String, cookieManager: CookieManager) -> Bool {
        guard let token = accountToken(in: value) else { return true }
        // A Fanqie/Cloudflare Cookie write must not authorize forwarding the
        // aggregate account token there, including after a redirect. Servers
        // receive qttoken only after it was explicitly stored on that host.
        return token == accountToken(in: cookieManager.jar(forSourceKey: sourceKey).getCookie(for: url.absoluteString))
    }

    private static func accountToken(in value: String) -> String? {
        for part in value.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces).lowercased() == "qttoken" {
                return pair[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }
}

enum SourceCredentialPolicy {
    static func allowsCredentialAccess(
        to url: URL,
        request: RequestDescriptor,
        environment: AppEnvironment,
        cookieManager: CookieManager
    ) -> Bool {
        !request.forbidCookie && SourceCookiePolicy.allowsAccess(
            to: url,
            sourceKey: request.sourceConcurrencyKey,
            allowsInsecureHTTP: environment.buildFlavor == .capability,
            cookieManager: cookieManager
        )
    }

    static func sanitizedHeaders(
        _ headers: [String: String],
        for request: RequestDescriptor,
        targetURL: URL,
        environment: AppEnvironment,
        cookieManager: CookieManager
    ) -> [String: String] {
        sanitizedHeaders(
            headers, sourceKey: request.sourceConcurrencyKey, targetURL: targetURL,
            forbidCookie: request.forbidCookie,
            allowsInsecureHTTP: environment.buildFlavor == .capability,
            cookieManager: cookieManager
        )
    }

    static func sensitiveHeaderNames(sourceKey: String?, cookieManager: CookieManager) -> Set<String> {
        var names = Set([
            "authorization",
            "proxy-authorization",
            "cookie",
            "x-api-key",
            "x-novel-token"
        ])
        if let sourceKey {
            if ShushanLoginProfile.matches(sourceKey: sourceKey) { names.formUnion(ShushanLoginProfile.accountHeaderNames) }
            names.formUnion(
                cookieManager.getLoginHeaderMap(for: sourceKey).keys.map { $0.lowercased() }
            )
        }
        return names
    }

    static func sanitizedHeaders(
        _ headers: [String: String], sourceKey: String?, targetURL: URL,
        forbidCookie: Bool, allowsInsecureHTTP: Bool, cookieManager: CookieManager
    ) -> [String: String] {
        let allowed = !forbidCookie && SourceCookiePolicy.allowsAccess(
            to: targetURL, sourceKey: sourceKey,
            allowsInsecureHTTP: allowsInsecureHTTP, cookieManager: cookieManager
        )
        let sensitiveNames = sensitiveHeaderNames(sourceKey: sourceKey, cookieManager: cookieManager)
        let loginHeaders = sourceKey.map { cookieManager.getLoginHeaderMap(for: $0) } ?? [:]
        return headers.filter { name, value in
            if let sourceKey, DahuilangLoginProfile.matches(sourceKey: sourceKey),
               name.lowercased() == "cookie",
               !DahuilangLoginProfile.allowsCookie(value, to: targetURL, sourceKey: sourceKey, cookieManager: cookieManager) {
                return false
            }
            // The shared library derives these headers from a raw account key.
            // A separately authorized Fanqie/JJWXC Cookie must not widen that
            // key's scope when their requests inherit source.header.
            if let sourceKey, ShushanLoginProfile.matches(sourceKey: sourceKey),
               ShushanLoginProfile.accountHeaderNames.contains(name.lowercased()),
               !ShushanLoginProfile.allowsCredentialAccess(to: targetURL, sourceKey: sourceKey) {
                return false
            }
            guard sensitiveNames.contains(name.lowercased()) else { return true }
            // An empty value carries no credential. Some APIs (七猫) fold a blank
            // `AUTHORIZATION` into the request signature, so dropping it breaks
            // signature checks on hosts that cookie policy does not cover.
            if value.trimmingCharacters(in: .whitespaces).isEmpty { return true }
            guard allowed else { return false }
            // A token recovered from an account cookie stays on that cookie's
            // domain. Writing a CSRF cookie on a catalog host does not grant
            // that host the account's globally merged login headers.
            if let sourceKey,
               loginHeaders.contains(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame && $0.value == value }),
               let hosts = cookieManager.loginHeaderCookieHosts(for: sourceKey, headerName: name, value: value) {
                return hosts.contains(targetURL.host?.lowercased() ?? "")
            }
            return true
        }
    }
}
