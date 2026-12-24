//
//  ConfirmedBookContentKindStore.swift
//  mtsk
//
//  按 `(sourceID, bookID)` 持久化缓存由实际正文内容确认的阅读模式，
//  避免每次打开同一本书都重新探测，同时避免误判页污染缓存。
//

import Foundation

/// UserDefaults writes synchronously notify SwiftUI's AppStorage observers.
/// Keep reads and writes on MainActor to match `BookRuntimeKindStore`.
@MainActor
final class ConfirmedBookContentKindStore {
    static let shared = ConfirmedBookContentKindStore()

    private let defaults: UserDefaults
    private let storageKey: String
    private let orderKey: String
    private let limit: Int

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = "mtsk.confirmedBookContentKind.v1",
        limit: Int = 500
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.orderKey = storageKey + ".order"
        self.limit = max(1, limit)
    }

    /// 规范化 `(sourceID, bookID)` 缓存键。
    /// 同一本书无论是传 `sourceID::detailURL` 还是裸 `detailURL`，均归一到相同键，确保全链路命中一致。
    nonisolated static func cacheKey(sourceID: String, bookID: String) -> String? {
        let normalizedSource = sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBook = bookID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedSource.isEmpty, !trimmedBook.isEmpty else { return nil }

        let normalizedBook: String
        if let detailURL = ReadingDataHealth.detailURL(from: trimmedBook) {
            let urlKey = normalizedChapterURLMatchText(detailURL)
            normalizedBook = urlKey.isEmpty ? trimmedBook : urlKey
        } else if trimmedBook.lowercased().hasPrefix("http://") || trimmedBook.lowercased().hasPrefix("https://") {
            let urlKey = normalizedChapterURLMatchText(trimmedBook)
            normalizedBook = urlKey.isEmpty ? trimmedBook : urlKey
        } else {
            normalizedBook = trimmedBook
        }
        guard !normalizedBook.isEmpty else { return nil }
        return normalizedSource + "\u{1f}" + normalizedBook
    }

    /// 写入已确认的实际正文类型（仅接受 `.text`/`.audio`/`.comic`/`.video`）。
    func record(_ kind: BookSourceKind, sourceID: String, bookID: String) {
        guard let normalizedKind = BookContentModeDetector.normalizedReadingKind(kind),
              let key = Self.cacheKey(sourceID: sourceID, bookID: bookID) else {
            return
        }
        var map = defaults.dictionary(forKey: storageKey) as? [String: String] ?? [:]
        var order = defaults.stringArray(forKey: orderKey) ?? []
        map[key] = normalizedKind.stringValue
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > limit {
            map.removeValue(forKey: order.removeFirst())
        }
        defaults.set(map, forKey: storageKey)
        defaults.set(order, forKey: orderKey)
    }

    /// 当检测结果非 nil 时才写入缓存；登录页/验证页返回 nil 时直接跳过。
    @discardableResult
    func recordIfConfirmed(_ kind: BookSourceKind?, sourceID: String, bookID: String) -> Bool {
        guard let kind,
              let normalized = BookContentModeDetector.normalizedReadingKind(kind) else {
            return false
        }
        record(normalized, sourceID: sourceID, bookID: bookID)
        return true
    }

    /// 同时以多个候选标识（如 `bookID`、`detailURL`、`chapterListURL`）写入，保证不同入口查询一致。
    @discardableResult
    func recordIfConfirmed(_ kind: BookSourceKind?, sourceID: String, identifiers: [String?]) -> Bool {
        guard let kind,
              let normalized = BookContentModeDetector.normalizedReadingKind(kind) else {
            return false
        }
        let keys = orderedUniqueKeys(sourceID: sourceID, identifiers: identifiers)
        guard !keys.isEmpty else { return false }
        var map = defaults.dictionary(forKey: storageKey) as? [String: String] ?? [:]
        var order = defaults.stringArray(forKey: orderKey) ?? []
        for key in keys {
            map[key] = normalized.stringValue
            order.removeAll { $0 == key }
            order.append(key)
        }
        while order.count > limit {
            map.removeValue(forKey: order.removeFirst())
        }
        defaults.set(map, forKey: storageKey)
        defaults.set(order, forKey: orderKey)
        return true
    }

    func kind(sourceID: String, bookID: String) -> BookSourceKind? {
        guard let key = Self.cacheKey(sourceID: sourceID, bookID: bookID) else { return nil }
        let map = defaults.dictionary(forKey: storageKey) as? [String: String] ?? [:]
        return BookContentModeDetector.normalizedReadingKind(fromString: map[key])
    }

    func kind(sourceID: String, bookID: String? = nil, urls: [String?] = []) -> BookSourceKind? {
        var identifiers: [String?] = []
        if let bookID { identifiers.append(bookID) }
        identifiers.append(contentsOf: urls)
        let keys = orderedUniqueKeys(sourceID: sourceID, identifiers: identifiers)
        guard !keys.isEmpty else { return nil }
        let map = defaults.dictionary(forKey: storageKey) as? [String: String] ?? [:]
        for key in keys {
            if let resolved = BookContentModeDetector.normalizedReadingKind(fromString: map[key]) {
                return resolved
            }
        }
        return nil
    }

    func sourceType(sourceID: String, bookID: String) -> String? {
        kind(sourceID: sourceID, bookID: bookID)?.stringValue
    }

    func remove(sourceID: String, bookID: String) {
        guard let key = Self.cacheKey(sourceID: sourceID, bookID: bookID) else { return }
        var map = defaults.dictionary(forKey: storageKey) as? [String: String] ?? [:]
        var order = defaults.stringArray(forKey: orderKey) ?? []
        map.removeValue(forKey: key)
        order.removeAll { $0 == key }
        defaults.set(map, forKey: storageKey)
        defaults.set(order, forKey: orderKey)
    }

    func clearAll() {
        defaults.removeObject(forKey: storageKey)
        defaults.removeObject(forKey: orderKey)
    }

    private func orderedUniqueKeys(sourceID: String, identifiers: [String?]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for identifier in identifiers {
            guard let identifier,
                  let key = Self.cacheKey(sourceID: sourceID, bookID: identifier),
                  seen.insert(key).inserted else {
                continue
            }
            result.append(key)
        }
        return result
    }
}
