import Foundation
import Security

/// Persists the first successful authorization in the Keychain so it survives
/// app uninstalls, pairing-file changes, and app updates. Records are stored
/// per authorization provider (3uTools/c1f2 and i4/a775).
struct AuthorizationRecord: Codable, Equatable {
    let firstAuthorizedAt: Date
    let udid: String
    let provider: String?
}

enum AuthorizationStore {
    private static let service = "com.sociart.fpsync.authorization"
    private static let legacyAccount = "device-authorization"

    private static func account(for provider: String) -> String {
        provider == "threeu" ? legacyAccount : "device-authorization-\(provider)"
    }

    static func load(provider: String = "threeu") -> AuthorizationRecord? {
        if let record = load(account: account(for: provider)) { return record }
        // Migrate the pre-i4 record, which had no provider field.
        if provider == "threeu", let legacy = load(account: legacyAccount) { return legacy }
        return nil
    }

    private static func load(account: String) -> AuthorizationRecord? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(AuthorizationRecord.self, from: data)
    }

    /// Saves a new authorization for a provider. If this device already has a
    /// record for the same provider, its first authorization date is preserved.
    @discardableResult
    static func save(udid: String, provider: String = "threeu", date: Date = Date()) -> Date {
        if let existing = load(provider: provider),
           existing.udid.caseInsensitiveCompare(udid) == .orderedSame {
            return existing.firstAuthorizedAt
        }
        let record = AuthorizationRecord(firstAuthorizedAt: date, udid: udid, provider: provider)
        guard let data = try? JSONEncoder().encode(record) else { return date }
        let accountName = account(for: provider)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountName
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let addStatus = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        }
        return date
    }
}
