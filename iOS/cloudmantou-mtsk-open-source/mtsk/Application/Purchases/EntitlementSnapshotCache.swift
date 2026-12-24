//
//  EntitlementSnapshotCache.swift
//  mtsk
//
//  上次从 StoreKit 验证得到的权益结果（Keychain 保存）。
//
//  仅保存上次验证结果的摘要。当前进程的权益与降级均依据 StoreKit 查询结果。
//

import Foundation

/// 一份已验证交易里与权益有关的字段（已剔除撤销和未知商品）。
struct EntitlementGrant: Codable, Equatable, Sendable {
    let productID: String
    /// 订阅 / 宽限期的到期时间；终身版为 nil。
    let expirationDate: Date?

    init(productID: String, expirationDate: Date? = nil) {
        self.productID = productID
        self.expirationDate = expirationDate
    }
}

/// 某次 StoreKit 结果对应的权益快照。只保存原始凭据，是否有效按当前时间重算。
struct EntitlementSnapshot: Equatable, Sendable {
    let grants: [EntitlementGrant]
    let resolvedAt: Date

    func entitlements(now: Date) -> Set<PremiumEntitlement> {
        var result: Set<PremiumEntitlement> = []
        for grant in grants {
            guard let product = PremiumProduct(rawValue: grant.productID) else { continue }
            if let expiration = grant.expirationDate, expiration <= now { continue }
            result.insert(product.entitlement)
        }
        return result
    }

    /// 仍有效的订阅里最早的到期时间；没有会到期 / 仍有效的订阅就是 nil。
    func nextExpiration(now: Date) -> Date? {
        grants
            .filter { grant in PremiumProduct(rawValue: grant.productID) != nil }
            .compactMap(\.expirationDate)
            .filter { $0 > now }
            .min()
    }
}

@MainActor
final class EntitlementSnapshotCache {
    /// Keychain 里的独立条目，与终身版交易记录（pro-lifetime.v1）分开存，互不覆盖。
    static let keychainAccount = "entitlement-snapshot.v1"

    private struct Payload: Codable {
        var version = 1
        let environment: String
        let grants: [EntitlementGrant]
        let resolvedAt: Date
    }

    let environment: String
    private let store: any LifetimeEntitlementRecordStore
    private let logger: AppLogger?

    init(store: any LifetimeEntitlementRecordStore, environment: String = "production", logger: AppLogger? = nil) {
        self.store = store
        self.environment = environment
        self.logger = logger
    }

    /// 读取上次保存的快照；损坏、版本或环境不符一律忽略，当作没有缓存。
    func load() -> EntitlementSnapshot? {
        do {
            guard let data = try store.load() else { return nil }
            guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
                  payload.version == 1,
                  payload.environment == environment else {
                logger?.log("[purchase] ignored invalid entitlement snapshot", category: "purchase")
                return nil
            }
            return EntitlementSnapshot(grants: payload.grants, resolvedAt: payload.resolvedAt)
        } catch {
            logger?.log("[purchase] entitlement snapshot unreadable", category: "purchase")
            return nil
        }
    }

    func save(grants: [EntitlementGrant], resolvedAt: Date) {
        let payload = Payload(environment: environment, grants: grants, resolvedAt: resolvedAt)
        do {
            try store.save(JSONEncoder().encode(payload))
        } catch {
            logger?.log("[purchase] entitlement snapshot write failed", category: "purchase")
        }
    }
}
