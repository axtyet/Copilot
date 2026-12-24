import Foundation

/// A single user's anonymous copies of one installed rule. Display name is the only ignored field.
struct XBSAnonymousRuleCopy: @unchecked Sendable {
    let site: String
    let partition: String
    let alias: String
    let owner: String
    let defaults: UserDefaults

    func participates(_ alias: String) -> Bool {
        !defaults.bool(forKey: "xbs.scriptSharingDisabled." + alias)
            && defaults.object(forKey: "xbs.scriptSharing." + alias) == nil
    }

    func readingPreferences(in store: XBSSitePreferenceStore) -> XBSSitePreferenceAccess {
        XBSSitePreferenceAccess(site: site, group: partition, alias: alias, signature: nil,
                                defaults: defaults, store: store, anonymousCopy: self)
    }

    func guestURL(for request: XBSRequest, owner: String?, manager: CookieManager) -> URL? {
        guard owner == self.owner, !request.isPOST, request.httpParams == nil, request.webView == nil,
              request.headers.isEmpty, let url = URL(string: request.url), url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, isGuest(at: url, manager: manager) else { return nil }
        return url
    }

    func isGuest(at url: URL, manager: CookieManager) -> Bool {
        participates(alias) && manager.isolatesByOwner && SourceOriginPolicy.allowsCredentialAccess(to: url, sourceKey: site)
            && manager.getLoginHeaderMap(for: owner).isEmpty && manager.getLoginInfoMap(for: owner).isEmpty
            && manager.httpCookies(for: url, owner: CookieOwner(sourceKey: owner)).allSatisfy(XBSSitePreferenceStore.isDisplayPreference)
    }
}

/// Short-lived, explicitly saved script values. No source directory or arbitrary script value enters this store.
final class XBSAnonymousScriptValues: @unchecked Sendable {
    enum Value {
        case setting(String)
        case document(UUID, Data)
    }

    final class Entry {
        let writer: String
        let value: Value
        init(writer: String, value: Value) {
            self.writer = writer
            self.value = value
        }
    }

    private let entries = NSCache<NSString, Entry>()

    init() {
        entries.countLimit = 256
        entries.totalCostLimit = 16 * 1024 * 1024
    }

    func entry(_ key: String) -> Entry? { entries.object(forKey: key as NSString) }

    func store(_ value: Value?, for key: String, writer: String) {
        guard let value else {
            entries.removeObject(forKey: key as NSString)
            return
        }
        let cost: Int
        switch value {
        case .setting(let text): cost = text.utf8.count
        case .document(_, let data): cost = data.count
        }
        entries.setObject(Entry(writer: writer, value: value), forKey: key as NSString, cost: cost)
    }
}

/// One parser session. A recipient must itself reach the same directory without account credentials.
final class XBSAnonymousScriptSession {
    private let copy: XBSAnonymousRuleCopy
    private let preferences: XBSSitePreferenceAccess
    private let values: XBSAnonymousScriptValues
    private let fileRoot: URL
    private let requestRule: String
    private var currentURL: URL?
    private var download: (path: String, data: Data)?

    init(copy: XBSAnonymousRuleCopy, preferences: XBSSitePreferenceAccess, values: XBSAnonymousScriptValues,
         fileRoot: URL, config: XBSActionConfig) {
        self.copy = copy
        self.preferences = preferences
        self.values = values
        self.fileRoot = fileRoot
        self.requestRule = config.raw["requestJavascript"]?.stringValue ?? config.raw["requestInfo"]?.stringValue ?? ""
    }

    func reset() {
        currentURL = nil
        download = nil
    }

    func received(_ fetched: XBSFetchedResponse, request: XBSRequest, output: Any) {
        reset()
        guard fetched.allowsAnonymousScriptValues, fetched.statusCode == 200,
              fetched.finalURL == request.url, let url = URL(string: request.url) else { return }
        currentURL = url
        guard request.responseFormatType == "filePath", request.responseDecryptType == nil,
              fetched.data.count <= 2 * 1024 * 1024, let path = output as? String, ruleNamesDocument(at: url) else { return }
        // This file was requested by name in both installed rules. Keep the explicitly saved document
        // separate from HTTP cache entries, and never import an arbitrary path supplied by script.
        download = (path, fetched.data)
    }

    private func ruleNamesDocument(at url: URL) -> Bool {
        let address = url.absoluteString
        func names(_ value: String) -> Bool {
            requestRule == value || requestRule.contains("'" + value + "'") || requestRule.contains("\"" + value + "\"")
        }
        guard let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              !path.hasSuffix("/"), let leaf = path.split(separator: "/").last,
              leaf.range(of: #"^[A-Za-z0-9_-][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil else { return false }
        return names(address) || names(String(leaf))
    }

    private func scopedKey(_ key: String, at url: URL) -> String {
        copy.partition + "|" + url.deletingLastPathComponent().absoluteString + "|" + key
    }

    func save(_ value: Any, for key: String) {
        guard copy.participates(copy.alias), let url = currentURL else { return }
        var approved: XBSAnonymousScriptValues.Value?
        if let text = value as? String {
            if let download, text == download.path {
                approved = .document(UUID(), download.data)
            } else if preferences.cookies(for: url).contains(where: { $0.value == text }) {
                approved = .setting(text)
            }
        }
        values.store(approved, for: scopedKey(key, at: url), writer: copy.alias)
    }

    func value(for key: String) -> Any? {
        guard copy.participates(copy.alias), let url = currentURL,
              let entry = values.entry(scopedKey(key, at: url)), copy.participates(entry.writer) else { return nil }
        switch entry.value {
        case .setting(let value):
            return preferences.cookies(for: url).contains(where: { $0.value == value }) ? value : nil
        case .document(let id, let data):
            let destination = fileRoot.appendingPathComponent(id.uuidString)
            guard (try? FileManager.default.createDirectory(at: fileRoot, withIntermediateDirectories: true)) != nil else { return nil }
            if !FileManager.default.fileExists(atPath: destination.path) {
                guard (try? data.write(to: destination, options: .atomic)) != nil else { return nil }
            }
            return destination.path
        }
    }
}
