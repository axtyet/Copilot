import Foundation

/// A separate jar for newly received site appearance and language preferences.
/// Each participating version of each source has its own local grant.
struct XBSSitePreferenceAccess: @unchecked Sendable {
    let site: String
    let group: String
    let alias: String
    let signature: String?
    let defaults: UserDefaults
    let store: XBSSitePreferenceStore
    var anonymousCopy: XBSAnonymousRuleCopy?

    private var enabled: Bool {
        if let anonymousCopy { return anonymousCopy.participates(alias) }
        guard let signature else { return false }
        return defaults.string(forKey: "xbs.scriptSharing." + alias) == signature
            && defaults.string(forKey: "xbs.readingPreferences." + alias) == signature
    }

    func cookies(for url: URL?) -> [HTTPCookie] {
        guard enabled, url.map({ SourceOriginPolicy.allowsCredentialAccess(to: $0, sourceKey: site) }) ?? true else { return [] }
        return store.cookies(in: group, defaults: defaults, for: url)
    }

    func receive(_ headers: [String: String], for requestURL: String, finalURL: String) {
        guard enabled, SourceOriginPolicy.allowsCredentialAccess(to: requestURL, sourceKey: site),
              let url = URL(string: finalURL), SourceOriginPolicy.allowsCredentialAccess(to: url, sourceKey: site),
              let field = headers.first(where: { $0.key.caseInsensitiveCompare("Set-Cookie") == .orderedSame })?.value else { return }
        store.receive(field, from: url, in: group, defaults: defaults)
    }
}

final class XBSSitePreferenceStore: @unchecked Sendable {
    static let shared = XBSSitePreferenceStore()
    private let lock = NSLock()
    private var jars: [String: HTTPCookieStorage] = [:]

    func cookies(in group: String, defaults: UserDefaults, for url: URL?) -> [HTTPCookie] {
        lock.lock(); defer { lock.unlock() }
        guard let jar = jar(for: group, defaults: defaults) else { return [] }
        if let url { return jar.cookies(for: url) ?? [] }
        return jar.cookies ?? []
    }

    func receive(_ field: String, from url: URL, in group: String, defaults: UserDefaults) {
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": field], for: url)
        guard !cookies.isEmpty, let host = url.host?.lowercased() else { return }
        lock.lock(); defer { lock.unlock() }
        guard let jar = jar(for: group, defaults: defaults) else { return }
        var changed = false
        for cookie in cookies where cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() == host {
            if Self.isDisplayPreference(cookie), !cookie.isSecure || url.scheme?.lowercased() == "https" {
                jar.setCookie(cookie)
                changed = true
            } else if let old = jar.cookies?.first(where: { $0.name == cookie.name && $0.path == cookie.path && $0.domain == cookie.domain }) {
                jar.deleteCookie(old)
                changed = true
            }
        }
        guard changed else { return }
        let persistent = (jar.cookies ?? []).compactMap { cookie -> [String: Any]? in
            guard let expiry = cookie.expiresDate, expiry > Date(), !cookie.isSessionOnly else { return nil }
            var saved: [String: Any] = ["Name": cookie.name, "Value": cookie.value, "Domain": cookie.domain,
                                        "Path": cookie.path, "Expires": expiry]
            if cookie.isSecure { saved["Secure"] = "TRUE" }
            return saved
        }
        defaults.set(persistent, forKey: "xbs.sitePreferences." + group)
    }

    private func jar(for group: String, defaults: UserDefaults) -> HTTPCookieStorage? {
        if let jar = jars[group] { return jar }
        guard let jar = URLSessionConfiguration.ephemeral.httpCookieStorage else { return nil }
        for saved in defaults.array(forKey: "xbs.sitePreferences." + group) as? [[String: Any]] ?? [] {
            let props = Dictionary(uniqueKeysWithValues: saved.map { (HTTPCookiePropertyKey($0.key), $0.value) })
            if let cookie = HTTPCookie(properties: props), Self.isDisplayPreference(cookie), let expiry = cookie.expiresDate, expiry > Date() {
                jar.setCookie(cookie)
            }
        }
        jars[group] = jar
        return jar
    }

    /// Scheme/host and path are checked separately. Login cookies never enter this store.
    static func isDisplayPreference(_ cookie: HTTPCookie) -> Bool {
        guard !cookie.isHTTPOnly else { return false }
        switch cookie.name.lowercased() {
        case "theme", "reader_theme", "reading_theme", "color_scheme", "color-scheme", "appearance":
            return ["light", "dark", "system", "auto", "sepia"].contains(cookie.value.lowercased())
        case "lang", "language", "locale", "reader_lang", "reader_language":
            return validLocales.contains(cookie.value.replacingOccurrences(of: "-", with: "_").lowercased())
        default:
            return false
        }
    }

    private static let validLocales: Set<String> = {
        var values = Set<String>()
        for identifier in Locale.availableIdentifiers {
            values.insert(identifier.replacingOccurrences(of: "-", with: "_").lowercased())
            let locale = Locale(identifier: identifier)
            guard let language = locale.languageCode?.lowercased() else { continue }
            values.insert(language)
            if let region = locale.regionCode?.lowercased() {
                values.insert(language + "_" + region)
            }
        }
        return values
    }()
}
