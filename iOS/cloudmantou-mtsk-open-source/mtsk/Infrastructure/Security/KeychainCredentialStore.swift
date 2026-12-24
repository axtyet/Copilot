import Foundation
import Security

enum SecureCredentialAccessibility: Sendable {
    case whenUnlockedThisDeviceOnly
    case afterFirstUnlockThisDeviceOnly

    fileprivate var keychainValue: CFString {
        switch self {
        case .whenUnlockedThisDeviceOnly:
            return kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        case .afterFirstUnlockThisDeviceOnly:
            return kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
    }
}

enum SensitiveCredentialAccount: String, Sendable {
    case cookies = "book-source.cookies.v1"
    /// Per-owner cookie partitions (CookieManager PR1). Authoritative once
    /// present; `cookies` keeps the merged jar as a rollback backup.
    case cookiesV2 = "book-source.cookies.v2"
    case opaqueCookies = "book-source.opaque-cookies.v1"
    case loginHeaders = "book-source.login-headers.v1"
    case loginInfo = "book-source.login-info.v1"
    case sourceCookieHosts = "book-source.cookie-hosts.v1"
    case sourceVariables = "book-source.variables.v1"
    case loginHeaderCookieScopes = "book-source.login-header-cookie-scopes.v1"
    case shushanDeviceIdentifier = "book-source.shushan.device-identifier.v1"
    case speechHTTPAuthToken = "reader-speech.http-auth-token.v1"
    case officialSpeechWebsiteAccess = "reader-speech.official-access.website.v1"
    case officialListeningQuota = "reader-speech.official-listening-quota.v1"
}

protocol SecureCredentialStoring: AnyObject, Sendable {
    func data(for account: String) -> Data?

    @discardableResult
    func save(
        _ data: Data,
        for account: String,
        accessibility: SecureCredentialAccessibility
    ) -> Bool

    @discardableResult
    func remove(account: String) -> Bool
}

extension SecureCredentialStoring {
    func string(for account: String) -> String? {
        guard let data = data(for: account) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func save(
        _ value: String,
        for account: String,
        accessibility: SecureCredentialAccessibility
    ) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        return save(data, for: account, accessibility: accessibility)
    }
}

final class KeychainCredentialStore: SecureCredentialStoring, @unchecked Sendable {
    static let shared = KeychainCredentialStore()

    private let service: String
    private let deviceIdentifierLock = NSLock()
    private var cachedShushanDeviceIdentifier: String?

    init(service: String = "com.mtsk.credentials.v1") {
        self.service = service
    }

    func data(for account: String) -> Data? {
        try? readData(for: account)
    }

    /// Unlike credential lookups, entitlement resolution must distinguish an
    /// absent item from temporarily unavailable Keychain data.
    func readData(for account: String) throws -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw ReadError(status: status) }
        return result as? Data
    }

    private struct ReadError: Error { let status: OSStatus }

    /// The provider binds its account to this local installation. Concurrent first
    /// readers must adopt the same item even when using different store instances.
    func shushanDeviceIdentifier() throws -> String {
        try deviceIdentifierLock.withLock {
            if let cachedShushanDeviceIdentifier { return cachedShushanDeviceIdentifier }
            let account = SensitiveCredentialAccount.shushanDeviceIdentifier.rawValue
            var stored = try readData(for: account)
            if stored == nil {
                let candidate = Data(UUID().uuidString.utf8)
                var query = baseQuery(account: account)
                query[kSecValueData as String] = candidate
                query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                let status = SecItemAdd(query as CFDictionary, nil)
                switch status {
                case errSecSuccess: stored = candidate
                case errSecDuplicateItem: stored = try readData(for: account)
                default: throw ReadError(status: status)
                }
            }
            guard let stored, let value = String(data: stored, encoding: .utf8),
                  UUID(uuidString: value) != nil else { throw ReadError(status: errSecDecode) }
            cachedShushanDeviceIdentifier = value
            return value
        }
    }

    @discardableResult
    func save(
        _ data: Data,
        for account: String,
        accessibility: SecureCredentialAccessibility
    ) -> Bool {
        let query = baseQuery(account: account)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessibility.keychainValue
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        guard updateStatus == errSecItemNotFound else {
            return false
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = accessibility.keychainValue
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    func remove(account: String) -> Bool {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// 全量重置删除该服务下的用户凭据；购买权益使用独立服务，试听额度可单独保留。
    @discardableResult
    func removeAll(except preservedAccounts: Set<String> = []) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return true }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { return false }
        var succeeded = true
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String,
                  !preservedAccounts.contains(account) else { continue }
            succeeded = remove(account: account) && succeeded
        }
        return succeeded
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }
}

enum SensitiveCredentialMigration {
    static let legacySpeechHTTPAuthTokenKey = "tr_speechHTTPAuthToken"

    static func loadSpeechHTTPAuthToken(
        defaults: UserDefaults = .standard,
        secureStore: any SecureCredentialStoring = KeychainCredentialStore.shared
    ) -> String {
        let account = SensitiveCredentialAccount.speechHTTPAuthToken.rawValue
        if let stored = secureStore.string(for: account) {
            defaults.removeObject(forKey: legacySpeechHTTPAuthTokenKey)
            return stored
        }

        guard let legacy = defaults.string(forKey: legacySpeechHTTPAuthTokenKey) else {
            return ""
        }
        if secureStore.save(
            legacy,
            for: account,
            accessibility: .whenUnlockedThisDeviceOnly
        ) {
            defaults.removeObject(forKey: legacySpeechHTTPAuthTokenKey)
        }
        return legacy
    }

    @discardableResult
    static func saveSpeechHTTPAuthToken(
        _ token: String,
        defaults: UserDefaults = .standard,
        secureStore: any SecureCredentialStoring = KeychainCredentialStore.shared
    ) -> Bool {
        let account = SensitiveCredentialAccount.speechHTTPAuthToken.rawValue
        let didPersist: Bool
        if token.isEmpty {
            didPersist = secureStore.remove(account: account)
        } else {
            didPersist = secureStore.save(
                token,
                for: account,
                accessibility: .whenUnlockedThisDeviceOnly
            )
        }
        if didPersist {
            defaults.removeObject(forKey: legacySpeechHTTPAuthTokenKey)
        }
        return didPersist
    }
}
