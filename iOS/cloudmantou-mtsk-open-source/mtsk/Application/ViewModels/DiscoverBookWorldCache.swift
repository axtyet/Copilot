import Foundation

struct DiscoverBookWorldRequestKey: Hashable {
    let sourceAlias: String
    let entryID: String
    let actionKey: String
    let filterKey: String?
    let filterValue: String?
    let filtersFingerprint: String
    let preferredGroup: DiscoverFilterGroup
    let pageIndex: Int

    init(sourceAlias: String, entry: DiscoverFilterEntry, pageIndex: Int) {
        self.sourceAlias = sourceAlias
        self.entryID = entry.id
        self.actionKey = entry.actionKey
        self.filterKey = entry.filterKey
        self.filterValue = entry.filterValue
        self.filtersFingerprint = entry.additionalFilters
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "&")
        self.preferredGroup = entry.group
        self.pageIndex = pageIndex
    }

    var listIdentity: String {
        [
            sourceAlias,
            entryID,
            actionKey,
            filterKey ?? "",
            filterValue ?? "",
            filtersFingerprint,
            preferredGroup.rawValue
        ]
        .joined(separator: "|")
    }

    /// 旧页镜像的存储键：与内存缓存同一组维度，另带页码。
    var mirrorIdentity: String {
        "\(listIdentity)|page=\(pageIndex)"
    }
}

struct DiscoverBookWorldCache {
    private struct CachedPage {
        let output: FetchSourceBookWorldOutput
        let loadedAt: Date
    }

    private var pages: [DiscoverBookWorldRequestKey: CachedPage] = [:]
    private let ttl: TimeInterval
    private let maxPageCount: Int
    /// `removeAll()` 的次数。请求发出时记下它，完成时用 `store(_:for:ifGeneration:)` 入缓存：
    /// 期间若缓存被作废（规则变了、用户点了重试/换源重试），迟到的旧结果就不会把它写回去。
    private(set) var generation = 0

    init(ttl: TimeInterval = 300, maxPageCount: Int = 48) {
        self.ttl = ttl
        self.maxPageCount = maxPageCount
    }

    mutating func output(for key: DiscoverBookWorldRequestKey, now: Date = Date()) -> FetchSourceBookWorldOutput? {
        guard let page = pages[key] else {
            return nil
        }
        guard now.timeIntervalSince(page.loadedAt) <= ttl else {
            pages[key] = nil
            return nil
        }
        return page.output
    }

    mutating func store(_ output: FetchSourceBookWorldOutput, for key: DiscoverBookWorldRequestKey, now: Date = Date()) {
        pages[key] = CachedPage(output: output, loadedAt: now)
        evictOverflowIfNeeded()
    }

    /// 只在发出请求之后缓存没有被 `removeAll()` 作废时才入缓存。返回是否写入。
    @discardableResult
    mutating func store(
        _ output: FetchSourceBookWorldOutput,
        for key: DiscoverBookWorldRequestKey,
        ifGeneration requestGeneration: Int,
        now: Date = Date()
    ) -> Bool {
        guard requestGeneration == generation else { return false }
        store(output, for: key, now: now)
        return true
    }

    mutating func removeAll() {
        pages.removeAll()
        generation &+= 1
    }

    private mutating func evictOverflowIfNeeded() {
        guard pages.count > maxPageCount else {
            return
        }
        let overflow = pages.count - maxPageCount
        let keysToRemove = pages
            .sorted { $0.value.loadedAt < $1.value.loadedAt }
            .prefix(overflow)
            .map(\.key)
        keysToRemove.forEach { pages[$0] = nil }
    }
}
