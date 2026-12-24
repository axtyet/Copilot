import Foundation
import Testing
@testable import mtsk

private actor SnapshotPurchaseClient: PremiumStoreClient {
    var snapshots: [PremiumTransactionSnapshot] = []

    func configure(snapshots: [PremiumTransactionSnapshot] = []) {
        self.snapshots = snapshots
    }
    nonisolated func currentEntitlements() async -> [PremiumTransactionSnapshot] {
        await snapshots
    }
    nonisolated func loadProducts(ids: [String]) async throws -> [PremiumProductInfo] { [] }
    nonisolated func sync() async throws {}
    nonisolated func purchase(productID: String) async throws -> PremiumPurchaseOutcome {
        .purchased(.init(snapshot: .init(productID: productID)))
    }
    nonisolated func transactionUpdates() -> AsyncStream<PremiumTransactionDelivery> { AsyncStream { $0.finish() } }
}

private final class SnapshotMemoryStore: LifetimeEntitlementRecordStore {
    private var data: Data?

    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
}

@Suite("Entitlement snapshot cache")
@MainActor
struct EntitlementSnapshotCacheTests {
    private func entryVisibleDefaults() -> (UserDefaults, String) {
        let suite = "entitlement-snapshot-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: PremiumAvailability.entryVisibleKey)
        return (defaults, suite)
    }

    @Test("a refresh writes a snapshot, but a relaunch still waits for StoreKit")
    func hydratesFromSnapshot() async throws {
        let client = SnapshotPurchaseClient()
        await client.configure(snapshots: [.init(productID: PremiumProduct.proLifetime.rawValue)])
        let memory = SnapshotMemoryStore()
        let first = EntitlementStore(client: client, snapshotCache: EntitlementSnapshotCache(store: memory))
        await first.refreshEntitlements()
        #expect(first.has(.pro))
        #expect(try memory.load() != nil)

        // 新进程仍需验证当前 Apple 账号的交易。
        let relaunched = EntitlementStore(
            client: SnapshotPurchaseClient(),
            snapshotCache: EntitlementSnapshotCache(store: memory)
        )
        #expect(!relaunched.has(.pro))
        #expect(relaunched.purchasedEntitlements.isEmpty)
        #expect(!relaunched.hasResolvedEntitlements)
        #expect(!relaunched.hasAuthoritativeEntitlements)

        let (defaults, suite) = entryVisibleDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = PremiumGate(entitlements: relaunched, defaults: defaults)
        #expect(gate.resolvedAccess(to: .themeImport) == nil)
        #expect(gate.resolvedAccess(to: .premiumThemes) == nil)
    }

    @Test("a negative snapshot does not rule out purchases on the current account")
    func negativeSnapshotWaitsForStoreKit() async throws {
        let memory = SnapshotMemoryStore()
        let seedClient = SnapshotPurchaseClient()
        let seed = EntitlementStore(client: seedClient, snapshotCache: EntitlementSnapshotCache(store: memory))
        await seed.refreshEntitlements()
        #expect(try memory.load() != nil)

        let relaunched = EntitlementStore(
            client: SnapshotPurchaseClient(),
            snapshotCache: EntitlementSnapshotCache(store: memory)
        )
        #expect(!relaunched.has(.pro))
        #expect(!relaunched.hasResolvedEntitlements)
        let (defaults, suite) = entryVisibleDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = PremiumGate(entitlements: relaunched, defaults: defaults)
        #expect(gate.resolvedAccess(to: .themeImport) == nil)
    }

    @Test("without a snapshot the gate has no decision until StoreKit returns")
    func noSnapshotHasNoDecision() async {
        let store = EntitlementStore(
            client: SnapshotPurchaseClient(),
            snapshotCache: EntitlementSnapshotCache(store: SnapshotMemoryStore())
        )
        #expect(!store.hasResolvedEntitlements)
        let (defaults, suite) = entryVisibleDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = PremiumGate(entitlements: store, defaults: defaults)
        #expect(gate.resolvedAccess(to: .themeImport) == nil)
    }

    @Test("cached subscriptions are re-evaluated against the current time")
    func cachedSubscriptionExpiresLocally() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let memory = SnapshotMemoryStore()
        let cache = EntitlementSnapshotCache(store: memory)
        cache.save(
            grants: [.init(productID: PremiumProduct.aiListeningMonthly.rawValue,
                           expirationDate: now.addingTimeInterval(-60))],
            resolvedAt: now.addingTimeInterval(-3600)
        )
        let store = EntitlementStore(client: SnapshotPurchaseClient(), now: { now }, snapshotCache: cache)
        #expect(!store.has(.aiListening))
        #expect(store.purchasedEntitlements.isEmpty)
        #expect(!store.hasResolvedEntitlements)

        cache.save(
            grants: [
                .init(productID: PremiumProduct.proLifetime.rawValue),
                .init(productID: PremiumProduct.aiListeningMonthly.rawValue,
                      expirationDate: now.addingTimeInterval(60)),
            ],
            resolvedAt: now
        )
        let active = EntitlementStore(client: SnapshotPurchaseClient(), now: { now }, snapshotCache: cache)
        #expect(cache.load()?.entitlements(now: now) == [.pro, .aiListening])
        #expect(!active.has(.pro))
        #expect(!active.has(.aiListening))
    }

    @Test("a snapshot from another environment is ignored")
    func environmentIsolation() {
        let memory = SnapshotMemoryStore()
        EntitlementSnapshotCache(store: memory, environment: "production")
            .save(grants: [.init(productID: PremiumProduct.proLifetime.rawValue)], resolvedAt: Date())
        let sandboxCache = EntitlementSnapshotCache(store: memory, environment: "sandbox")
        #expect(sandboxCache.load() == nil)
        let store = EntitlementStore(client: SnapshotPurchaseClient(), snapshotCache: sandboxCache)
        #expect(!store.has(.pro))
        #expect(!store.hasResolvedEntitlements)
    }

    @Test("a revoked purchase overwrites the snapshot so the next launch stays locked")
    func refreshOverwritesRevokedSnapshot() async {
        let client = SnapshotPurchaseClient()
        await client.configure(snapshots: [.init(productID: PremiumProduct.proLifetime.rawValue)])
        let memory = SnapshotMemoryStore()
        let store = EntitlementStore(client: client, snapshotCache: EntitlementSnapshotCache(store: memory))
        await store.refreshEntitlements()
        #expect(store.has(.pro))

        await client.configure(snapshots: [.init(productID: PremiumProduct.proLifetime.rawValue, revocationDate: Date())])
        await store.refreshEntitlements()
        #expect(!store.has(.pro))

        let relaunched = EntitlementStore(
            client: SnapshotPurchaseClient(),
            snapshotCache: EntitlementSnapshotCache(store: memory)
        )
        #expect(!relaunched.has(.pro))
        #expect(!relaunched.hasResolvedEntitlements)
    }

    @Test("a cached snapshot does not trigger a downgrade before StoreKit resolves")
    func downgradeWaitsForAuthoritativeResult() async throws {
        let memory = SnapshotMemoryStore()
        EntitlementSnapshotCache(store: memory).save(grants: [], resolvedAt: Date())
        let store = EntitlementStore(
            client: SnapshotPurchaseClient(),
            snapshotCache: EntitlementSnapshotCache(store: memory)
        )
        let (defaults, suite) = entryVisibleDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = PremiumGate(entitlements: store, defaults: defaults)
        var downgrades = 0
        gate.onDowngrade { _ in downgrades += 1 }
        gate.start()

        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(downgrades == 0)

        await store.refreshEntitlements()
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(downgrades == 1)
    }
}
