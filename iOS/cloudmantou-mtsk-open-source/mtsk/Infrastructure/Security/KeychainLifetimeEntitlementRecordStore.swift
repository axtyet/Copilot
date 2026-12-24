import Foundation

struct KeychainLifetimeEntitlementRecordStore: LifetimeEntitlementRecordStore {
    private let keychain: KeychainCredentialStore
    private let account: String

    init(service: String = "com.mtsk.purchases.production", account: String = "pro-lifetime.v1") {
        keychain = KeychainCredentialStore(service: service)
        self.account = account
    }

    func load() throws -> Data? {
        try keychain.readData(for: account)
    }

    func save(_ data: Data) throws {
        guard keychain.save(data, for: account, accessibility: .afterFirstUnlockThisDeviceOnly) else {
            throw WriteError()
        }
    }

    private struct WriteError: Error {}
}
