import Foundation
import Testing
@testable import mtsk

private actor DistributionPurchaseClient: PremiumStoreClient {
    var snapshots: [PremiumTransactionSnapshot] = []
    var failProducts = false
    var failSync = false
    var blockQuery = false
    private var pending: CheckedContinuation<[PremiumTransactionSnapshot], Never>?
    private(set) var purchases = 0
    var isWaiting: Bool { pending != nil }

    func configure(snapshots: [PremiumTransactionSnapshot] = [], failProducts: Bool = false,
                   failSync: Bool = false, blockQuery: Bool = false) {
        self.snapshots = snapshots
        self.failProducts = failProducts
        self.failSync = failSync
        self.blockQuery = blockQuery
    }
    func finishQuery() { blockQuery = false; pending?.resume(returning: snapshots); pending = nil }
    func currentEntitlements() async -> [PremiumTransactionSnapshot] {
        if blockQuery { return await withCheckedContinuation { pending = $0 } }
        return snapshots
    }
    func loadProducts(ids: [String]) async throws -> [PremiumProductInfo] {
        if failProducts { throw URLError(.notConnectedToInternet) }
        return []
    }
    func sync() async throws {
        if failSync { throw URLError(.notConnectedToInternet) }
    }
    func purchase(productID: String) async throws -> PremiumPurchaseOutcome {
        purchases += 1
        return .purchased(.init(snapshot: .init(productID: productID)))
    }
    nonisolated func transactionUpdates() -> AsyncStream<PremiumTransactionDelivery> { AsyncStream { $0.finish() } }
}

private final class DistributionTransactionHistory: LifetimeEntitlementRecordStore {
    private var data: Data?

    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
}

@Suite("TestFlight and App Store purchase requirements")
@MainActor
struct TestFlightProAccessTests {
    @Test("the default policy follows the compiled build channel")
    func compiledDefault() {
        let store = EntitlementStore(client: DistributionPurchaseClient())
        #expect(PremiumBuildPolicy.current == .storeKit)
        #expect(store.proAccessSource == .none)
        #expect(!store.has(.pro))
        #expect(store.purchasedEntitlements.isEmpty)
        #expect(!store.has(.aiListening))
    }

    @Test("a blocked StoreKit query grants neither Pro nor AI")
    func offlineColdStart() async throws {
        let client = DistributionPurchaseClient()
        await client.configure(blockQuery: true)
        let store = EntitlementStore(client: client)
        let gate = PremiumGate(entitlements: store)
        let refresh = Task { await store.refreshEntitlements() }
        defer { Task { await client.finishQuery() } }
        for _ in 0..<100 {
            if await client.isWaiting { break }
            await Task.yield()
        }
        #expect(await client.isWaiting)
        #expect(!store.hasResolvedEntitlements)
        for feature in PremiumFeature.features(for: .pro) {
            #expect(!gate.allows(feature))
            await #expect(throws: PremiumEntitlementsUnavailableError.self) {
                try await gate.requireResolved(feature, timeout: 0)
            }
        }
        #expect(!store.hasResolvedAccess(to: .officialAIListening))
        #expect(!gate.allows(.officialAIListening))
        #expect(store.proStatusText.isEmpty)
        #expect(await client.purchases == 0)
        await client.finishQuery()
        await refresh.value
        #expect(!store.has(.pro))
    }

    @Test("failed product lookup and an empty entitlement refresh leave Pro locked")
    func failedProducts() async {
        let client = DistributionPurchaseClient()
        await client.configure(failProducts: true)
        let store = EntitlementStore(client: client)
        await store.loadProducts()
        await store.refreshEntitlements()
        #expect(!store.has(.pro))
        #expect(store.purchasedEntitlements.isEmpty)
        #expect(store.proAccessSource == .none)
        #expect(store.productsState != .loaded)
        #expect(await client.purchases == 0)
    }

    @Test("empty restore leaves Pro locked")
    func restoreDoesNotFabricatePurchase() async {
        let store = EntitlementStore(client: DistributionPurchaseClient())
        await store.restorePurchases()
        #expect(store.message?.contains("没有找到") == true)
        #expect(store.purchasedEntitlements.isEmpty)
        #expect(!store.has(.pro))
    }

    @Test("a purchase result with no verified transaction is not mistaken for a real unlock")
    func purchaseNeedsVerifiedEntitlement() async {
        let store = EntitlementStore(client: DistributionPurchaseClient())
        await store.purchase(.proLifetime)
        #expect(store.message?.contains("权益稍后生效") == true)
        #expect(store.proAccessSource == .none)
        #expect(store.purchasedEntitlements.isEmpty)
    }

    @Test("verified purchases restore normally and refund removes access")
    func purchaseAndRefund() async {
        let client = DistributionPurchaseClient()
        await client.configure(snapshots: [.init(productID: PremiumProduct.proLifetime.rawValue)])
        let store = EntitlementStore(client: client)
        await store.restorePurchases()
        #expect(store.proAccessSource == .purchase)
        #expect(store.message == "已恢复：Pro 终身版。")
        await client.configure(snapshots: [.init(productID: PremiumProduct.proLifetime.rawValue,
                                                 revocationDate: Date())])
        await store.refreshEntitlements()
        #expect(store.purchasedEntitlements.isEmpty)
        #expect(!store.has(.pro))
        #expect(store.proAccessSource == .none)
    }

    @Test("verified lifetime Pro survives account changes only for this installation", arguments: ["production", "sandbox"])
    func installationAccess(environment: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let installation = try #require(LifetimeEntitlementCache.installationIdentifier(in: folder))
        #expect(LifetimeEntitlementCache.installationIdentifier(in: folder) == installation)
        let history = DistributionTransactionHistory()
        let client = DistributionPurchaseClient()
        func launch(_ id: UUID, channel: String) -> EntitlementStore {
            let cache = LifetimeEntitlementCache(store: history, environment: channel, installationID: id)
            return EntitlementStore(client: client, lifetimeCache: cache)
        }
        let now = Date()
        func snapshot(revoked: Bool) -> PremiumTransactionSnapshot {
            let record = LifetimePurchaseRecord(
                productID: PremiumProduct.proLifetime.rawValue,
                transactionID: 42, originalTransactionID: 42, appTransactionID: nil,
                purchaseDate: now, signedDate: now, revocationDate: revoked ? now : nil,
                environment: environment, signedTransactionJWS: "verified-fixture"
            )
            return PremiumTransactionSnapshot(productID: record.productID,
                                              revocationDate: record.revocationDate, lifetimeRecord: record)
        }
        let first = launch(installation, channel: environment)
        await first.refreshEntitlements()
        #expect(!first.has(.pro))
        await client.configure(snapshots: [snapshot(revoked: false)])
        await first.refreshEntitlements()
        #expect(first.has(.pro))
        await client.configure()
        await first.refreshEntitlements()
        #expect(first.has(.pro))
        #expect(first.purchasedEntitlements.isEmpty)
        let restarted = launch(installation, channel: environment)
        #expect(restarted.has(.pro))
        await restarted.restorePurchases()
        #expect(restarted.has(.pro))
        #expect(restarted.message?.contains("本次安装") == true)
        let other = launch(installation, channel: environment == "production" ? "sandbox" : "production")
        #expect(!other.has(.pro))
        try FileManager.default.removeItem(at: folder)
        let newID = try #require(LifetimeEntitlementCache.installationIdentifier(in: folder))
        #expect(newID != installation)
        let reinstalled = launch(newID, channel: environment)
        await reinstalled.refreshEntitlements()
        #expect(!reinstalled.has(.pro))
        await client.configure(snapshots: [snapshot(revoked: false)])
        await reinstalled.restorePurchases()
        #expect(reinstalled.has(.pro))
        #expect(launch(newID, channel: environment).has(.pro))
        await client.configure(snapshots: [snapshot(revoked: true)])
        await reinstalled.refreshEntitlements()
        #expect(!reinstalled.has(.pro))
        #expect(!launch(newID, channel: environment).has(.pro))
    }

    @Test("a saved purchase does not unlock Pro without a current StoreKit entitlement")
    func cachedPurchaseRequiresCurrentEntitlement() async throws {
        let client = DistributionPurchaseClient()
        let history = DistributionTransactionHistory()
        let cache = LifetimeEntitlementCache(store: history)
        let now = Date()
        let record = LifetimePurchaseRecord(
            productID: PremiumProduct.proLifetime.rawValue,
            transactionID: 1, originalTransactionID: 1, appTransactionID: nil,
            purchaseDate: now, signedDate: now, revocationDate: nil,
            environment: "production", signedTransactionJWS: "verified-test-fixture"
        )
        let snapshot = PremiumTransactionSnapshot(productID: record.productID, lifetimeRecord: record)
        await client.configure(snapshots: [snapshot])
        let previous = EntitlementStore(client: client, lifetimeCache: cache)
        await previous.restorePurchases()
        #expect(previous.has(.pro))
        let persisted = try history.load()
        _ = try #require(persisted)

        await client.configure()
        await previous.refreshEntitlements()
        #expect(!previous.has(.pro))

        let relaunched = EntitlementStore(client: client, lifetimeCache: LifetimeEntitlementCache(store: history))
        await relaunched.restorePurchases()
        #expect(relaunched.message?.contains("没有找到") == true)
        let gate = PremiumGate(entitlements: relaunched)
        for feature in PremiumFeature.features(for: .pro) {
            #expect(!gate.allows(feature))
        }

        await client.configure(snapshots: [snapshot])
        await relaunched.restorePurchases()
        #expect(relaunched.has(.pro))
        #expect(relaunched.message == "已恢复：Pro 终身版。")
    }

    @Test("existing preferences do not grant Pro or get deleted")
    func switchingBuilds() async throws {
        let suite = "testflight-pro-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: PremiumAvailability.entryVisibleKey)
        defaults.set("ImportedFont", forKey: "tr_fontName")
        let before = defaults.persistentDomain(forName: suite)! as NSDictionary
        let client = DistributionPurchaseClient()
        let production = EntitlementStore(client: client, buildPolicy: .storeKit)
        await production.refreshEntitlements()
        let productionGate = PremiumGate(entitlements: production, defaults: defaults)
        #expect(!productionGate.allows(.customFonts))
        #expect(production.entitlements.isEmpty)
        #expect(before == (defaults.persistentDomain(forName: suite)! as NSDictionary))
    }

    @Test("failed restore cannot grant Pro")
    func failedRestore() async {
        let client = DistributionPurchaseClient()
        await client.configure(failSync: true)
        let store = EntitlementStore(client: client)
        await store.restorePurchases()
        #expect(!store.has(.pro))
        #expect(store.purchasedEntitlements.isEmpty)
        #expect(store.message == "未能完成恢复，请确认已登录 App Store 后重试。")
    }
}
