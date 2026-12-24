import Foundation

/// Resolves the storage environment and Keychain service for lifetime transaction history.
/// Debug builds opt into sandbox/Xcode persistence via launch arguments so tests stay isolated;
/// non-Debug builds automatically isolate TestFlight / App Review sandbox receipts from production.
struct LifetimeEntitlementCacheConfiguration: Equatable, Sendable {
    let environment: String
    let keychainService: String

    static var isDebugBuild: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    static func resolve(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environmentVariables: [String: String] = ProcessInfo.processInfo.environment,
        appStoreReceiptURL: URL? = Bundle.main.appStoreReceiptURL,
        isDebugBuild: Bool = Self.isDebugBuild
    ) -> Self {
        var environment = "production"
        var serviceSuffix = ""
        if isDebugBuild {
            // Dedicated test builds use isolated Keychain entries on a test device.
            if arguments.contains("-premium-lifetime-sandbox") { environment = "sandbox" }
            if arguments.contains("-premium-lifetime-xcode") {
                environment = "xcode"
                if let value = environmentVariables["MTSK_LIFETIME_TEST_ID"],
                   let testID = UUID(uuidString: value) {
                    serviceSuffix = ".\(testID.uuidString)"
                }
            }
        } else if appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" {
            environment = "sandbox"
        }
        return Self(
            environment: environment,
            keychainService: "com.mtsk.purchases.\(environment)\(serviceSuffix)"
        )
    }
}

protocol LifetimeEntitlementRecordStore {
    func load() throws -> Data?
    func save(_ data: Data) throws
}

/// Only verified StoreKit snapshots enter through record(_:). Keep revocations
/// beside grants so an old response can't restore a revoked purchase on relaunch.
@MainActor
final class LifetimeEntitlementCache {
    private struct Payload: Codable {
        var version = 1
        let records: [LifetimePurchaseRecord]
        var installationID: UUID?
        var verifiedIDs: Set<UInt64>?

    }

    private let store: any LifetimeEntitlementRecordStore
    private let environment: String
    private let logger: AppLogger?
    private var records: [UInt64: LifetimePurchaseRecord] = [:]
    private let installationID: UUID?
    private var verifiedIDs = Set<UInt64>()
    private var needsSave = false
    private(set) var hasLoaded = false

    init(store: any LifetimeEntitlementRecordStore, environment: String = "production", installationID: UUID? = nil, logger: AppLogger? = nil) {
        self.installationID = installationID
        self.store = store
        self.environment = environment
        self.logger = logger
    }

    static let installationIdentifierFileName = "storekit-installation-id"

    // Keep the identifier in the app container, outside preferences and backups.
    // A stale Keychain payload alone must never unlock a new installation.
    static func installationIdentifier(in directory: URL) -> UUID? {
        let file = directory.appendingPathComponent(installationIdentifierFileName)
        do {
            let id: UUID
            if FileManager.default.fileExists(atPath: file.path) {
                id = try JSONDecoder().decode(UUID.self, from: Data(contentsOf: file))
            } else {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                id = UUID()
                try JSONEncoder().encode(id).write(to: file, options: .atomic)
            }
            var url = file
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
            return id
        } catch {
            return nil
        }
    }

    var hasInstallationPurchase: Bool {
        verifiedIDs.contains { id in
            guard let record = records[id] else { return false }
            return record.revocationDate == nil
        }
    }

    func loadIfNeeded() {
        guard !hasLoaded else { return }
        do {
            let data = try store.load()
            hasLoaded = true
            guard let data else { return }
            guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
                  payload.version == 1,
                  payload.records.allSatisfy({ $0.isValid(in: environment) }) else {
                logger?.log("[purchase] ignored invalid lifetime cache", category: "purchase")
                return
            }
            for record in payload.records { merge(record) }
            if let installationID, installationID == payload.installationID {
                verifiedIDs.formUnion(payload.verifiedIDs ?? [])
            }
        } catch {
            logger?.log("[purchase] lifetime cache temporarily unreadable", category: "purchase")
        }
    }

    func record(_ record: LifetimePurchaseRecord) {
        guard record.isValid(in: environment) else { return }
        if merge(record) { needsSave = true }
        let id = record.originalTransactionID
        if records[id]?.revocationDate != nil {
            if verifiedIDs.remove(id) != nil { needsSave = true }
        } else if installationID != nil, record.revocationDate == nil, verifiedIDs.insert(id).inserted {
            needsSave = true
        }
    }

    func permits(_ record: LifetimePurchaseRecord) -> Bool {
        guard record.isValid(in: environment) else { return true }
        return records[record.originalTransactionID]?.revocationDate == nil
    }

    /// A failed write leaves the evidence in memory for the next refresh. The
    /// caller also leaves the StoreKit delivery unfinished so it can be replayed.
    @discardableResult
    func flush() -> Bool {
        guard needsSave else { return true }
        guard hasLoaded else { return false }
        do {
            let payload = Payload(records: Array(records.values), installationID: installationID, verifiedIDs: verifiedIDs)
            let data = try JSONEncoder().encode(payload)
            try store.save(data)
            needsSave = false
            return true
        } catch {
            logger?.log("[purchase] lifetime cache write failed", category: "purchase")
            return false
        }
    }

    @discardableResult
    private func merge(_ record: LifetimePurchaseRecord) -> Bool {
        let id = record.originalTransactionID
        if let previous = records[id], !record.supersedes(previous) { return false }
        records[id] = record
        return true
    }
}
