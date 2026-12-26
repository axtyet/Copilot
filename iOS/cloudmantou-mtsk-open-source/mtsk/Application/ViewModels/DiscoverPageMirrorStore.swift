//
//  DiscoverPageMirrorStore.swift
//  mtsk
//
//  香色源发现页的「旧页镜像」值模型与磁盘存储：发现请求超过 24 小时后先展示上一次成功拉到的第一页，
//  同时后台拉新结果做差异比对；有新内容或用户手动刷新时才重载界面。
//  磁盘读写由通用 `DiskSnapshotStore` 负责，这里只定义发现页载荷与指纹拼法。
//

import Foundation

/// 某一书源、某一发现入口、某一筛选条件的第一页快照。
struct DiscoverPageMirror: Codable, Equatable, Sendable {
    /// `DiscoverBookWorldRequestKey.mirrorIdentity`：书源 / 入口 / 筛选 / 分组 / 页码。
    let identity: String
    let sourceAlias: String
    /// 书源规则指纹：规则、原始 JSON 变了就不再复用旧页。
    let ruleFingerprint: String
    /// 登录态 / 源变量 / Cookie 分区指纹：换了账号或登录状态后不复用旧页。
    let authFingerprint: String
    /// 上一次从网络确认这份内容的时间；超过有效期即视为「旧页镜像」。
    let savedAt: Date
    let items: [SearchBookItem]
    let canLoadMore: Bool
    let fallbackTrace: [String]

    var sourceResolution: DiscoverSourceResolution {
        DiscoverSourceResolution(originalSource: sourceAlias, activeSource: sourceAlias, fallbackApplied: false)
    }

    func isExpired(at now: Date = Date(), ttl: TimeInterval) -> Bool {
        now.timeIntervalSince(savedAt) >= ttl
    }
}

/// 新旧第一页结果的差异；`isEmpty` 表示没有新内容、下架、换序或字段变化，界面无需重载。
struct DiscoverPageDiff: Equatable, Sendable {
    let addedIDs: [String]
    let removedIDs: [String]
    let reorderedIDs: [String]
    let changedIDs: [String]

    var isEmpty: Bool {
        addedIDs.isEmpty && removedIDs.isEmpty && reorderedIDs.isEmpty && changedIDs.isEmpty
    }

    var hasNewContent: Bool {
        !addedIDs.isEmpty
    }
}

enum DiscoverPageMirrorDiff {
    /// 按 `SearchBookItem.id`（书源 + 详情地址）比对；重复项只认第一次出现，与列表去重规则一致。
    static func compare(old: [SearchBookItem], new: [SearchBookItem]) -> DiscoverPageDiff {
        let oldItems = deduplicated(old)
        let newItems = deduplicated(new)
        let oldOrder = oldItems.map(\.id)
        let newOrder = newItems.map(\.id)
        let oldIDs = Set(oldOrder)
        let newIDs = Set(newOrder)

        let addedIDs = newOrder.filter { !oldIDs.contains($0) }
        let removedIDs = oldOrder.filter { !newIDs.contains($0) }
        let commonOldOrder = oldOrder.filter { newIDs.contains($0) }
        let commonNewOrder = newOrder.filter { oldIDs.contains($0) }
        let reorderedIDs = commonOldOrder == commonNewOrder ? [] : commonNewOrder

        let oldByID = Dictionary(uniqueKeysWithValues: oldItems.map { ($0.id, $0) })
        let changedIDs = newItems.compactMap { item -> String? in
            guard let previous = oldByID[item.id] else { return nil }
            return sameItem(previous, item) ? nil : item.id
        }

        return DiscoverPageDiff(
            addedIDs: addedIDs,
            removedIDs: removedIDs,
            reorderedIDs: reorderedIDs,
            changedIDs: changedIDs
        )
    }

    private static func deduplicated(_ items: [SearchBookItem]) -> [SearchBookItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }

    private static func sameItem(_ lhs: SearchBookItem, _ rhs: SearchBookItem) -> Bool {
        lhs == rhs && lhs.detailRequestUrl == rhs.detailRequestUrl && lhs.infoHtml == rhs.infoHtml
    }
}

/// 发现页镜像落盘的载荷部分；定位与失效信息由 `SnapshotRecord` 承担。
struct DiscoverPageMirrorPayload: Codable, Equatable, Sendable {
    let items: [SearchBookItem]
    let canLoadMore: Bool
    let fallbackTrace: [String]
}

/// 发现页旧页镜像的磁盘存储（`Caches/discover-mirror`，系统可随时清理；被清后自动退回普通加载）。
actor DiscoverPageMirrorStore {
    static let shared = DiscoverPageMirrorStore()

    private let snapshots: DiskSnapshotStore<DiscoverPageMirrorPayload>

    init(
        directory: URL? = nil,
        maxMirrorCount: Int = 96,
        maxTotalBytes: Int = 16 * 1024 * 1024
    ) {
        self.snapshots = DiskSnapshotStore(
            namespace: "discover-mirror",
            directory: directory,
            maxRecordCount: maxMirrorCount,
            maxTotalBytes: maxTotalBytes
        )
    }

    /// 只返回来源、规则、登录态都匹配的镜像；不匹配的旧文件由通用存储直接删掉。
    func mirror(
        identity: String,
        sourceAlias: String,
        ruleFingerprint: String,
        authFingerprint: String
    ) async -> DiscoverPageMirror? {
        guard let record = await snapshots.record(
            forKey: identity,
            partition: sourceAlias,
            fingerprint: Self.fingerprint(rule: ruleFingerprint, auth: authFingerprint)
        ) else {
            return nil
        }
        return DiscoverPageMirror(
            identity: record.key,
            sourceAlias: record.partition,
            ruleFingerprint: ruleFingerprint,
            authFingerprint: authFingerprint,
            savedAt: record.savedAt,
            items: record.payload.items,
            canLoadMore: record.payload.canLoadMore,
            fallbackTrace: record.payload.fallbackTrace
        )
    }

    func save(_ mirror: DiscoverPageMirror) async {
        await snapshots.save(
            DiscoverPageMirrorPayload(
                items: mirror.items,
                canLoadMore: mirror.canLoadMore,
                fallbackTrace: mirror.fallbackTrace
            ),
            forKey: mirror.identity,
            partition: mirror.sourceAlias,
            fingerprint: Self.fingerprint(rule: mirror.ruleFingerprint, auth: mirror.authFingerprint),
            savedAt: mirror.savedAt
        )
    }

    /// 用户手动刷新、重试或换源重试后，该书的旧页镜像全部作废。
    func removeAll(sourceAlias: String) async {
        await snapshots.removeAll(partition: sourceAlias)
    }

    private static func fingerprint(rule: String, auth: String) -> String {
        "\(rule)|\(auth)"
    }
}
