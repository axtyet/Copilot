//
//  RSSSubscriptionStore.swift
//  mtsk
//
//  Created by Codex on 2026/5/10.
//

import Foundation

struct RSSSubscription: Codable, Hashable, Identifiable {
    let id: String
    var title: String
    var url: String
    var lastUpdatedAt: Date?
    var unreadCount: Int
    var ruleSource: LegadoRSSRuleSource?
    var nextPageURL: String?
    var currentPage: Int?

    init(
        id: String = UUID().uuidString,
        title: String,
        url: String,
        lastUpdatedAt: Date? = nil,
        unreadCount: Int = 0,
        ruleSource: LegadoRSSRuleSource? = nil,
        nextPageURL: String? = nil,
        currentPage: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.lastUpdatedAt = lastUpdatedAt
        self.unreadCount = unreadCount
        self.ruleSource = ruleSource
        self.nextPageURL = nextPageURL
        self.currentPage = currentPage
    }

    var displayGroup: String {
        ruleSource?.sourceGroup?.nonEmpty ?? "默认"
    }

    var sortOrder: Int {
        ruleSource?.customOrder ?? 0
    }
}

struct RSSArticleRecord: Codable, Hashable, Identifiable {
    let id: String
    let subscriptionID: String
    var title: String
    var link: String?
    var author: String?
    var summary: String?
    var content: String?
    var imageURL: String?
    var publishedAt: String?
    var read: Bool
    var fetchedAt: Date
    var sourceKind: String?
    var renderStyle: String?
    var injectJS: String?
    var contentWhitelist: String?
    var contentBlacklist: String?
    var shouldOverrideUrlLoading: String?

    var displayText: String {
        let source = (content?.nonEmpty ?? summary?.nonEmpty ?? "")
        return source.strippingRSSHTML.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum RSSSubscriptionStoreError: LocalizedError {
    case corruptedData(key: String)
    case encodingFailed(key: String, reason: String)
    case persistenceFailed(key: String)

    var errorDescription: String? {
        switch self {
        case .corruptedData:
            return "RSS 本地数据已损坏，且没有可恢复的有效副本。"
        case .encodingFailed(_, let reason):
            return "RSS 数据编码失败：\(reason)"
        case .persistenceFailed:
            return "RSS 本地数据写入失败，原数据已保留。"
        }
    }
}

struct RSSSubscriptionStore {
    private enum Keys {
        static let subscriptions = "rss.subscriptions"
        static let subscriptionsRecovery = "rss.subscriptions.recovery"
        static let articles = "rss.articles"
        static let articlesRecovery = "rss.articles.recovery"

        static let legacyKeys = [
            subscriptions,
            subscriptionsRecovery,
            articles,
            articlesRecovery
        ]
    }

    private struct SnapshotEnvelope: Codable {
        let schemaVersion: Int
        let generation: UInt64
        let savedAt: Date
        let subscriptions: [RSSSubscription]
        let articles: [RSSArticleRecord]
    }

    private static let currentSchemaVersion = 1
    private static let persistenceLock = NSLock()

    let userDefaults: UserDefaults
    private let snapshotURL: URL
    private var recoveryURL: URL {
        snapshotURL.appendingPathExtension("recovery")
    }

    init(userDefaults: UserDefaults = .standard, snapshotURL: URL? = nil) {
        self.userDefaults = userDefaults
        self.snapshotURL = snapshotURL ?? Self.defaultSnapshotURL()
    }

    func loadSubscriptions() -> [RSSSubscription] {
        locked {
            (try? loadSubscriptionsUnlocked()) ?? []
        }
    }

    func loadSubscriptionsResult() -> Result<[RSSSubscription], RSSSubscriptionStoreError> {
        locked {
            do {
                return .success(try loadSubscriptionsUnlocked())
            } catch let error as RSSSubscriptionStoreError {
                return .failure(error)
            } catch {
                return .failure(.corruptedData(key: Keys.subscriptions))
            }
        }
    }

    @discardableResult
    func saveSubscriptions(_ subscriptions: [RSSSubscription]) -> Bool {
        locked {
            do {
                let previous = try loadSnapshotUnlocked()
                _ = try persist(
                    subscriptions: subscriptions,
                    articles: previous.articles,
                    after: previous
                )
                return true
            } catch {
                return false
            }
        }
    }

    /// Replaces the complete RSS state in one envelope. Backup restore uses
    /// this instead of recreating the removed legacy UserDefaults keys.
    @discardableResult
    func replaceAll(
        subscriptions: [RSSSubscription],
        articles: [RSSArticleRecord]
    ) -> Bool {
        locked {
            do {
                let previous = try loadSnapshotUnlocked()
                _ = try persist(
                    subscriptions: subscriptions,
                    articles: articles,
                    after: previous
                )
                return true
            } catch {
                return false
            }
        }
    }

    func loadArticles() -> [RSSArticleRecord] {
        locked {
            (try? loadArticlesUnlocked()) ?? []
        }
    }

    func loadArticlesResult() -> Result<[RSSArticleRecord], RSSSubscriptionStoreError> {
        locked {
            do {
                return .success(try loadArticlesUnlocked())
            } catch let error as RSSSubscriptionStoreError {
                return .failure(error)
            } catch {
                return .failure(.corruptedData(key: Keys.articles))
            }
        }
    }

    func articles(for subscriptionID: String) -> [RSSArticleRecord] {
        locked {
            guard let articles = try? loadArticlesUnlocked() else { return [] }
            return Self.articles(articles, for: subscriptionID)
        }
    }

    func articlesResult(for subscriptionID: String) -> Result<[RSSArticleRecord], RSSSubscriptionStoreError> {
        locked {
            do {
                return .success(Self.articles(try loadArticlesUnlocked(), for: subscriptionID))
            } catch let error as RSSSubscriptionStoreError {
                return .failure(error)
            } catch {
                return .failure(.corruptedData(key: Keys.articles))
            }
        }
    }

    @discardableResult
    func upsertSubscription(_ subscription: RSSSubscription) -> Bool {
        locked {
            do {
                let previous = try loadSnapshotUnlocked()
                var subscriptions = previous.subscriptions
                let normalizedURL = Self.normalizedURL(subscription.url)
                subscriptions.removeAll {
                    $0.id == subscription.id || (
                        normalizedURL != nil && Self.normalizedURL($0.url) == normalizedURL
                    )
                }
                subscriptions.append(subscription)
                _ = try persist(
                    subscriptions: subscriptions,
                    articles: previous.articles,
                    after: previous
                )
                return true
            } catch {
                return false
            }
        }
    }

    @discardableResult
    func removeSubscription(id: String) -> Bool {
        locked {
            do {
                let previous = try loadSnapshotUnlocked()
                _ = try persist(
                    subscriptions: previous.subscriptions.filter { $0.id != id },
                    articles: previous.articles.filter { $0.subscriptionID != id },
                    after: previous
                )
                return true
            } catch {
                return false
            }
        }
    }

    @discardableResult
    func merge(
        feedInfo: LegadoRSSFeedInfo,
        subscription: RSSSubscription
    ) throws -> (subscription: RSSSubscription, articles: [RSSArticleRecord]) {
        try locked {
            let previous = try loadSnapshotUnlocked()
            let existingArticles = previous.articles
            // 订阅源里同一篇文章可能出现两次，重复键保留最新一条，避免直接崩溃。
            let existingByID = Dictionary(existingArticles.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            let now = Date()
            let incoming = feedInfo.entries.map { entry in
                let id = Self.articleID(subscriptionID: subscription.id, entry: entry)
                let existing = existingByID[id]
                return RSSArticleRecord(
                    id: id,
                    subscriptionID: subscription.id,
                    title: entry.title.nonEmpty ?? "无标题",
                    link: entry.link,
                    author: entry.author,
                    summary: entry.description,
                    content: entry.content,
                    imageURL: entry.imageURL,
                    publishedAt: entry.pubDate?.formatted(date: .abbreviated, time: .shortened),
                    read: existing?.read ?? false,
                    fetchedAt: existing?.fetchedAt ?? now,
                    sourceKind: subscription.ruleSource == nil ? "feed" : "rule",
                    renderStyle: subscription.ruleSource?.style,
                    injectJS: subscription.ruleSource?.injectJs,
                    contentWhitelist: subscription.ruleSource?.contentWhitelist,
                    contentBlacklist: subscription.ruleSource?.contentBlacklist,
                    shouldOverrideUrlLoading: subscription.ruleSource?.shouldOverrideUrlLoading
                )
            }
            let normalizedIncoming = Self.normalizedArticles(incoming)
            let incomingIDs = Set(normalizedIncoming.map(\.id))
            let mergedArticles = Self.retainingNewest(
                Self.normalizedArticles(
                    existingArticles.filter {
                        $0.subscriptionID != subscription.id || !incomingIDs.contains($0.id)
                    } + normalizedIncoming
                ),
                for: subscription.id,
                keeping: incomingIDs
            )

            var updatedSubscription = subscription
            updatedSubscription.title = feedInfo.title.nonEmpty ?? subscription.title
            updatedSubscription.lastUpdatedAt = now
            updatedSubscription.unreadCount = mergedArticles.filter {
                $0.subscriptionID == subscription.id && !$0.read
            }.count
            var subscriptions = previous.subscriptions
            let updatedURL = Self.normalizedURL(updatedSubscription.url)
            subscriptions.removeAll {
                $0.id == updatedSubscription.id || (
                    updatedURL != nil && Self.normalizedURL($0.url) == updatedURL
                )
            }
            subscriptions.append(updatedSubscription)
            let persisted = try persist(
                subscriptions: subscriptions,
                articles: mergedArticles,
                after: previous
            )
            let persistedSubscription = persisted.subscriptions.first {
                $0.id == updatedSubscription.id
            } ?? updatedSubscription
            return (
                persistedSubscription,
                Self.articles(persisted.articles, for: subscription.id)
            )
        }
    }

    @discardableResult
    func updateArticleContent(articleID: String, content: String) -> Bool {
        mutateArticle(articleID: articleID) { article in
            article.content = content
            article.read = true
        }
    }

    @discardableResult
    func markRead(articleID: String) -> Bool {
        mutateArticle(articleID: articleID) { article in
            article.read = true
        }
    }

    private func mutateArticle(
        articleID: String,
        mutation: (inout RSSArticleRecord) -> Void
    ) -> Bool {
        locked {
            do {
                let previous = try loadSnapshotUnlocked()
                var articles = previous.articles
                guard let index = articles.firstIndex(where: { $0.id == articleID }) else {
                    return true
                }
                let subscriptions = previous.subscriptions
                mutation(&articles[index])
                _ = try persist(
                    subscriptions: subscriptions,
                    articles: articles,
                    after: previous
                )
                return true
            } catch {
                return false
            }
        }
    }

    /// 每个订阅最多留这么多篇：文章连正文全在一个 JSON 里，永不过期会让每次读写越来越慢。
    static let maxArticlesPerSubscription = 200

    /// 本次刷新拿到的文章全部保留，其余按抓取时间从新到旧补满上限。
    static func retainingNewest(
        _ articles: [RSSArticleRecord],
        for subscriptionID: String,
        keeping incomingIDs: Set<String>
    ) -> [RSSArticleRecord] {
        let own = articles.filter { $0.subscriptionID == subscriptionID }
        guard own.count > maxArticlesPerSubscription else { return articles }
        let limit = max(maxArticlesPerSubscription, incomingIDs.count)
        let older = own.filter { !incomingIDs.contains($0.id) }.sorted { $0.fetchedAt > $1.fetchedAt }
        let kept = Set(older.prefix(max(0, limit - incomingIDs.count)).map(\.id)).union(incomingIDs)
        return articles.filter { $0.subscriptionID != subscriptionID || kept.contains($0.id) }
    }

    private static func subscriptionSortOrder(_ lhs: RSSSubscription, _ rhs: RSSSubscription) -> Bool {
        if lhs.displayGroup != rhs.displayGroup {
            return lhs.displayGroup.localizedStandardCompare(rhs.displayGroup) == .orderedAscending
        }
        if lhs.sortOrder != rhs.sortOrder {
            return lhs.sortOrder < rhs.sortOrder
        }
        let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
        if titleOrder != .orderedSame {
            return titleOrder == .orderedAscending
        }
        if lhs.url != rhs.url {
            return lhs.url < rhs.url
        }
        return lhs.id < rhs.id
    }

    private static func normalizedSubscriptions(_ subscriptions: [RSSSubscription]) -> [RSSSubscription] {
        let indexed = Array(subscriptions.enumerated())
        let lastIndexByID = indexed.reduce(into: [String: Int]()) { result, item in
            result[item.element.id] = item.offset
        }
        let uniqueByID = indexed.filter { lastIndexByID[$0.element.id] == $0.offset }
        let lastIndexByURL = uniqueByID.reduce(into: [String: Int]()) { result, item in
            if let url = normalizedURL(item.element.url) {
                result[url] = item.offset
            }
        }
        return uniqueByID
            .filter { item in
                guard let url = normalizedURL(item.element.url) else { return true }
                return lastIndexByURL[url] == item.offset
            }
            .map(\.element)
            .sorted(by: subscriptionSortOrder)
    }

    private static func normalizedArticles(_ articles: [RSSArticleRecord]) -> [RSSArticleRecord] {
        let indexed = Array(articles.enumerated())
        let lastIndexByID = indexed.reduce(into: [String: Int]()) { result, item in
            result[item.element.id] = item.offset
        }
        return indexed
            .filter { lastIndexByID[$0.element.id] == $0.offset }
            .map(\.element)
            .sorted(by: articleSortOrder)
    }

    private static func articleSortOrder(_ lhs: RSSArticleRecord, _ rhs: RSSArticleRecord) -> Bool {
        if lhs.subscriptionID != rhs.subscriptionID {
            return lhs.subscriptionID < rhs.subscriptionID
        }
        if lhs.fetchedAt != rhs.fetchedAt {
            return lhs.fetchedAt > rhs.fetchedAt
        }
        let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
        if titleOrder != .orderedSame {
            return titleOrder == .orderedAscending
        }
        return lhs.id < rhs.id
    }

    private static func articles(
        _ articles: [RSSArticleRecord],
        for subscriptionID: String
    ) -> [RSSArticleRecord] {
        articles
            .filter { $0.subscriptionID == subscriptionID }
            .sorted(by: articleSortOrder)
    }

    private static func normalizedURL(_ rawValue: String) -> String? {
        rawValue.nonEmpty
    }

    private func loadSubscriptionsUnlocked() throws -> [RSSSubscription] {
        try loadSnapshotUnlocked().subscriptions
    }

    private func loadArticlesUnlocked() throws -> [RSSArticleRecord] {
        try loadSnapshotUnlocked().articles
    }

    private func loadSnapshotUnlocked() throws -> SnapshotEnvelope {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: snapshotURL.path) {
            do {
                let snapshot = try decodeSnapshot(Data(contentsOf: snapshotURL))
                removeLegacyPayload()
                return snapshot
            } catch {
                return try recoverSnapshotOrLegacy()
            }
        }
        if fileManager.fileExists(atPath: recoveryURL.path) {
            if let recovered = try? decodeSnapshot(Data(contentsOf: recoveryURL)) {
                try restoreSnapshot(recovered)
                removeLegacyPayload()
                return recovered
            }
            guard hasLegacyPayload else {
                throw RSSSubscriptionStoreError.corruptedData(key: recoveryURL.path)
            }
            return try migrateLegacyPayload()
        }
        if hasLegacyPayload {
            return try migrateLegacyPayload()
        }
        return Self.makeSnapshot(generation: 0, subscriptions: [], articles: [])
    }

    private func recoverSnapshotOrLegacy() throws -> SnapshotEnvelope {
        if FileManager.default.fileExists(atPath: recoveryURL.path),
           let recovered = try? decodeSnapshot(Data(contentsOf: recoveryURL)) {
            try restoreSnapshot(recovered)
            removeLegacyPayload()
            return recovered
        }
        guard hasLegacyPayload else {
            throw RSSSubscriptionStoreError.corruptedData(key: snapshotURL.path)
        }
        return try migrateLegacyPayload()
    }

    private func migrateLegacyPayload() throws -> SnapshotEnvelope {
        let subscriptions: [RSSSubscription] = try decodeLegacy(
            [RSSSubscription].self,
            key: Keys.subscriptions,
            recoveryKey: Keys.subscriptionsRecovery,
            defaultValue: []
        )
        let articles: [RSSArticleRecord] = try decodeLegacy(
            [RSSArticleRecord].self,
            key: Keys.articles,
            recoveryKey: Keys.articlesRecovery,
            defaultValue: []
        )
        let snapshot = Self.makeSnapshot(
            generation: 1,
            subscriptions: subscriptions,
            articles: articles
        )
        try writeSnapshot(snapshot)
        removeLegacyPayload()
        return snapshot
    }

    private func decodeLegacy<T: Decodable>(
        _ type: T.Type,
        key: String,
        recoveryKey: String,
        defaultValue: T
    ) throws -> T {
        if let primaryJSON = userDefaults.string(forKey: key) {
            if let primary = decodeLegacy(type, json: primaryJSON) {
                return primary
            }
            if let recoveryJSON = userDefaults.string(forKey: recoveryKey),
               let recovered = decodeLegacy(type, json: recoveryJSON) {
                return recovered
            }
            throw RSSSubscriptionStoreError.corruptedData(key: key)
        }
        if let recoveryJSON = userDefaults.string(forKey: recoveryKey),
           let recovered = decodeLegacy(type, json: recoveryJSON) {
            return recovered
        }
        return defaultValue
    }

    private func decodeLegacy<T: Decodable>(_ type: T.Type, json: String) -> T? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder.rssStoreDecoder.decode(type, from: data)
    }

    private func persist(
        subscriptions: [RSSSubscription],
        articles: [RSSArticleRecord],
        after previous: SnapshotEnvelope
    ) throws -> SnapshotEnvelope {
        let snapshot = Self.makeSnapshot(
            generation: previous.generation == .max ? .max : previous.generation + 1,
            subscriptions: subscriptions,
            articles: articles
        )
        try writeSnapshot(snapshot)
        return snapshot
    }

    private static func makeSnapshot(
        generation: UInt64,
        subscriptions: [RSSSubscription],
        articles: [RSSArticleRecord]
    ) -> SnapshotEnvelope {
        let normalizedArticles = normalizedArticles(articles)
        let unreadCounts = normalizedArticles.reduce(into: [String: Int]()) { counts, article in
            if !article.read {
                counts[article.subscriptionID, default: 0] += 1
            }
        }
        let normalizedSubscriptions = normalizedSubscriptions(subscriptions).map { subscription in
            var normalized = subscription
            normalized.unreadCount = unreadCounts[subscription.id, default: 0]
            return normalized
        }
        return SnapshotEnvelope(
            schemaVersion: currentSchemaVersion,
            generation: generation,
            savedAt: Date(),
            subscriptions: normalizedSubscriptions,
            articles: normalizedArticles
        )
    }

    private func writeSnapshot(_ snapshot: SnapshotEnvelope) throws {
        let data: Data
        do {
            data = try JSONEncoder.rssStoreEncoder.encode(snapshot)
        } catch {
            throw RSSSubscriptionStoreError.encodingFailed(
                key: snapshotURL.path,
                reason: error.localizedDescription
            )
        }

        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(
                at: snapshotURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let previousData = try? Data(contentsOf: snapshotURL)
            let hasValidPrevious = previousData.flatMap { try? decodeSnapshot($0) } != nil
            if hasValidPrevious, let previousData {
                try previousData.write(to: recoveryURL, options: .atomic)
            }
            do {
                try data.write(to: snapshotURL, options: .atomic)
                guard try Data(contentsOf: snapshotURL) == data else {
                    throw RSSSubscriptionStoreError.persistenceFailed(key: snapshotURL.path)
                }
            } catch {
                if hasValidPrevious, let previousData {
                    try? previousData.write(to: snapshotURL, options: .atomic)
                }
                throw error
            }
            if !hasValidPrevious {
                try? data.write(to: recoveryURL, options: .atomic)
            }
        } catch let error as RSSSubscriptionStoreError {
            throw error
        } catch {
            throw RSSSubscriptionStoreError.persistenceFailed(key: snapshotURL.path)
        }
    }

    private func decodeSnapshot(_ data: Data) throws -> SnapshotEnvelope {
        let snapshot: SnapshotEnvelope
        do {
            snapshot = try JSONDecoder.rssStoreDecoder.decode(SnapshotEnvelope.self, from: data)
        } catch {
            throw RSSSubscriptionStoreError.corruptedData(key: snapshotURL.path)
        }
        guard snapshot.schemaVersion == Self.currentSchemaVersion else {
            throw RSSSubscriptionStoreError.corruptedData(key: snapshotURL.path)
        }
        let normalized = Self.makeSnapshot(
            generation: snapshot.generation,
            subscriptions: snapshot.subscriptions,
            articles: snapshot.articles
        )
        return SnapshotEnvelope(
            schemaVersion: normalized.schemaVersion,
            generation: normalized.generation,
            savedAt: snapshot.savedAt,
            subscriptions: normalized.subscriptions,
            articles: normalized.articles
        )
    }

    private func restoreSnapshot(_ snapshot: SnapshotEnvelope) throws {
        do {
            let data = try JSONEncoder.rssStoreEncoder.encode(snapshot)
            try FileManager.default.createDirectory(
                at: snapshotURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: snapshotURL, options: .atomic)
            guard try Data(contentsOf: snapshotURL) == data else {
                throw RSSSubscriptionStoreError.persistenceFailed(key: snapshotURL.path)
            }
        } catch {
            throw RSSSubscriptionStoreError.persistenceFailed(key: snapshotURL.path)
        }
    }

    private var hasLegacyPayload: Bool {
        Keys.legacyKeys.contains { userDefaults.object(forKey: $0) != nil }
    }

    private func removeLegacyPayload() {
        Keys.legacyKeys.forEach(userDefaults.removeObject(forKey:))
    }

    private static func defaultSnapshotURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("mtsk", isDirectory: true)
            .appendingPathComponent("rss-store-v1.json", isDirectory: false)
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        Self.persistenceLock.lock()
        defer { Self.persistenceLock.unlock() }
        return try body()
    }

    private static func articleID(subscriptionID: String, entry: LegadoRSSEntry) -> String {
        let identity = entry.link?.nonEmpty ?? entry.title
        return "\(subscriptionID)::\(identity)"
    }
}

// 所有读写都经 persistenceLock 串行化；UserDefaults 本身线程安全。
extension RSSSubscriptionStore: @unchecked Sendable {}

extension RSSSubscriptionStore {
    /// 点开文章时调用：整份快照读写放到后台，不卡主线程。
    func markReadOffMain(articleID: String) async -> Bool {
        let store = self
        return await Task.detached(priority: .userInitiated) { store.markRead(articleID: articleID) }.value
    }

    func updateArticleContentOffMain(articleID: String, content: String) async -> Bool {
        let store = self
        return await Task.detached(priority: .userInitiated) {
            store.updateArticleContent(articleID: articleID, content: content)
        }.value
    }
}

private extension JSONEncoder {
    static var rssStoreEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

private extension JSONDecoder {
    static var rssStoreDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var strippingRSSHTML: String {
        var output = replacingOccurrences(of: "<style[\\s\\S]*?</style>", with: "", options: [.regularExpression, .caseInsensitive])
        output = output.replacingOccurrences(of: "<script[\\s\\S]*?</script>", with: "", options: [.regularExpression, .caseInsensitive])
        output = output.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
        output = output.replacingOccurrences(of: "</p>", with: "\n", options: .caseInsensitive)
        output = output.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return output
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
    }
}
