import CryptoKit
import Foundation

struct XBSAnonymousCacheGrant: @unchecked Sendable {
    struct Writer: Codable, Equatable {
        let alias: String
        let signature: String
        let grantID: String

        func isEnabled(in defaults: UserDefaults) -> Bool {
            defaults.string(forKey: "xbs.scriptSharing." + alias) == signature
                && defaults.string(forKey: "xbs.copyCache." + alias) == grantID
        }
    }

    let partition: String
    let site: String
    let writer: Writer
    let defaults: UserDefaults

    var enabled: Bool { writer.isEnabled(in: defaults) }
}

/// A local grant joins this exact version of a source to a fresh, same-origin script cache and file directory.
/// Imported rules cannot grant access or select an existing source's private directory.
struct XBSScriptSharing: @unchecked Sendable {
    let defaults: UserDefaults
    let preferenceStore: XBSSitePreferenceStore
    let anonymousScriptValues = XBSAnonymousScriptValues()

    init(defaults: UserDefaults = .standard, preferenceStore: XBSSitePreferenceStore? = nil) {
        self.defaults = defaults
        self.preferenceStore = preferenceStore ?? (defaults === UserDefaults.standard ? .shared : XBSSitePreferenceStore())
    }

    func origin(of source: XBSSource) -> String? {
        guard let url = URLComponents(string: source.sourceUrl),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        var site = URLComponents()
        site.scheme = scheme
        site.host = host
        if let port = url.port, port != (scheme == "https" ? 443 : 80) { site.port = port }
        return site.string
    }

    func group(for source: XBSSource, alias: String) -> String? {
        guard let grant = defaults.string(forKey: "xbs.scriptSharing." + alias),
              let site = origin(of: source), grant == signature(of: source.raw) else { return nil }
        return Self.hash(Data(site.utf8))
    }

    func setEnabled(_ enabled: Bool, source: XBSSource, alias: String) {
        let key = "xbs.scriptSharing." + alias
        guard enabled, origin(of: source) != nil, let signature = signature(of: source.raw) else {
            defaults.set(true, forKey: "xbs.scriptSharingDisabled." + alias)
            defaults.removeObject(forKey: key)
            defaults.removeObject(forKey: "xbs.readingPreferences." + alias)
            defaults.removeObject(forKey: "xbs.copyCache." + alias)
            return
        }
        defaults.set(signature, forKey: key)
    }

    func setSharesReadingPreferences(_ enabled: Bool, source: XBSSource, alias: String) {
        let key = "xbs.readingPreferences." + alias
        guard enabled, group(for: source, alias: alias) != nil, let signature = signature(of: source.raw) else {
            defaults.removeObject(forKey: key)
            return
        }
        defaults.set(signature, forKey: key)
    }

    func readingPreferences(for source: XBSSource, alias: String) -> XBSSitePreferenceAccess? {
        guard let group = group(for: source, alias: alias), let origin = origin(of: source),
              let signature = defaults.string(forKey: "xbs.scriptSharing." + alias),
              defaults.string(forKey: "xbs.readingPreferences." + alias) == signature else { return nil }
        return XBSSitePreferenceAccess(site: origin, group: group, alias: alias, signature: signature,
                                       defaults: defaults, store: preferenceStore)
    }

    func setSharesCopyCache(_ enabled: Bool, source: XBSSource, alias: String) {
        let key = "xbs.copyCache." + alias
        guard enabled, source.loginUrl == nil, group(for: source, alias: alias) != nil,
              let signature = signature(of: source.raw) else {
            defaults.removeObject(forKey: key)
            return
        }
        if defaults.string(forKey: key)?.hasPrefix(signature + ".") != true {
            defaults.set(signature + "." + UUID().uuidString, forKey: key)
        }
    }

    /// Only the display name may differ. An edited script, site URL, header or action has a different cache.
    func copyCache(for source: XBSSource, alias: String) -> XBSAnonymousCacheGrant? {
        guard let grantID = defaults.string(forKey: "xbs.copyCache." + alias), let site = origin(of: source),
              source.loginUrl == nil, let version = signature(of: source.raw),
              defaults.string(forKey: "xbs.scriptSharing." + alias) == version,
              grantID.hasPrefix(version + ".") else { return nil }
        guard let ruleID = copySignature(of: source) else { return nil }
        return XBSAnonymousCacheGrant(partition: "xbs.local-copy." + ruleID, site: site,
                                      writer: .init(alias: alias, signature: version, grantID: grantID), defaults: defaults)
    }

    /// The anonymous runtime has its own storage. It never mounts either copy's existing script store.
    func anonymousCopy(for source: XBSSource, alias: String) -> XBSAnonymousRuleCopy? {
        guard source.loginUrl == nil, source.httpHeaders.isEmpty,
              let site = origin(of: source), let ruleID = copySignature(of: source) else { return nil }
        let copy = XBSAnonymousRuleCopy(site: site, partition: "xbs.anonymous-rule." + ruleID,
                                        alias: alias, owner: XBSSourcePartition.cookieKey(sourceUrl: source.sourceUrl, alias: alias),
                                        defaults: defaults)
        return copy.participates(alias) ? copy : nil
    }

    private func copySignature(of source: XBSSource) -> String? {
        var rules = source.raw
        rules.removeValue(forKey: "sourceName")
        return signature(of: rules)
    }

    private func signature(of raw: [String: SourceScalar]) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(raw)).map(Self.hash)
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
