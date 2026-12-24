//
//  ReaderCacheSupport.swift
//  mtsk
//
//  Created by Codex on 2026/5/3.
//

import Foundation
#if canImport(UIKit)
import UIKit
#endif

enum ReaderContentFingerprint {
    static func make(for text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= prime
        }
        return "\(text.utf8.count)-\(String(hash, radix: 16))"
    }
}

/// 是否在显示前为章节准备富文本（WebKit HTML 导入 → `RichTextCache`）。
///
/// 现行 UIKit 阅读内核不消费富文本：`ReaderRendererHost.attributedText` 只声明、
/// 从不下传给 bridge，内联图/段评走宿主的 `mediaHTML` 装饰路径。因此这里默认关闭，
/// 避免含 `<img>/<comment>` 的章节在首帧前白等 1~3 次 WebKit 导入。
/// 保留成开关，是为了将来有引擎真正消费富文本时一处打开；
/// 打开后 `execute(prepareDisplayRichText:)` 默认值、`prepareForDisplay`
/// 调用点与 `ReaderView` 的缓存读取会一起恢复。
enum ReaderRichTextPolicy {
    static let preparesDisplayAttributes = false
}

enum ReaderRichTextKey {
    static func make(sourceID: String, chapterURL: String?, cleanContent: String) -> String {
        [
            sourceID,
            normalizedChapterURLMatchText(chapterURL),
            ReaderContentFingerprint.make(for: cleanContent)
        ].joined(separator: "|")
    }
}

struct ReaderAttributedText: @unchecked Sendable {
    private let storage: NSAttributedString
    let fingerprint: String

    init(_ value: NSAttributedString) {
        let copy = value.copy() as? NSAttributedString ?? NSAttributedString(attributedString: value)
        storage = copy
        fingerprint = Self.makeFingerprint(for: copy)
    }

    var string: String {
        storage.string
    }

    var length: Int {
        storage.length
    }

    func copyAttributedString() -> NSAttributedString {
        storage.copy() as? NSAttributedString ?? NSAttributedString(attributedString: storage)
    }

    func attributedSubstring(for pageRange: ReaderPageRange) -> NSAttributedString {
        let range = pageRange.clamped(to: storage.length)
        guard range.length > 0 else { return NSAttributedString(string: "") }
        return storage.attributedSubstring(from: NSRange(location: range.location, length: range.length))
    }

    private static func makeFingerprint(for attributed: NSAttributedString) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3

        func feed(_ value: String) {
            for byte in value.utf8 {
                hash ^= UInt64(byte)
                hash &*= prime
            }
        }

        feed(ReaderContentFingerprint.make(for: attributed.string))
        for sampleRange in attributeSampleRanges(length: attributed.length) {
            attributed.enumerateAttributes(
                in: sampleRange,
                options: []
            ) { attributes, range, _ in
                feed("\(range.location):\(range.length)")
                for key in attributes.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
                    feed(key.rawValue)
                    if key == .font {
                        #if canImport(UIKit)
                        if let font = attributes[key] as? UIFont {
                            feed(font.fontName)
                            feed(String(font.fontDescriptor.symbolicTraits.rawValue))
                            continue
                        }
                        #endif
                    }
                    feed(String(describing: attributes[key] ?? "nil"))
                }
            }
        }

        return "\(attributed.length)-\(String(hash, radix: 16))"
    }

    private static func attributeSampleRanges(length: Int) -> [NSRange] {
        guard length > 0 else { return [] }
        let sampleLength = min(2048, length)
        let candidates = [
            NSRange(location: 0, length: sampleLength),
            NSRange(location: max((length - sampleLength) / 2, 0), length: sampleLength),
            NSRange(location: max(length - sampleLength, 0), length: sampleLength)
        ]

        var merged: [NSRange] = []
        for range in candidates.sorted(by: { $0.location < $1.location }) {
            guard range.length > 0 else { continue }
            if let last = merged.last,
               last.location + last.length >= range.location {
                let end = max(last.location + last.length, range.location + range.length)
                merged[merged.count - 1] = NSRange(location: last.location, length: end - last.location)
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}

actor RichTextCache {
    static let shared = RichTextCache()

    private let maxItemCount: Int
    private var cache: [String: ReaderAttributedText] = [:]
    private var accessDates: [String: Date] = [:]
    private var preparationKeys: [String: String] = [:]

    init(maxItemCount: Int = 8) {
        self.maxItemCount = max(maxItemCount, 1)
    }

    func get(_ key: String) -> ReaderAttributedText? {
        guard let value = cache[key] else { return nil }
        accessDates[key] = Date()
        return value
    }

    func get(_ key: String, preparationKey: String) -> ReaderAttributedText? {
        guard preparationKeys[key] == preparationKey else { return nil }
        return get(key)
    }

    func set(_ key: String, _ value: NSAttributedString) {
        preparationKeys[key] = nil
        cache[key] = ReaderAttributedText(value)
        accessDates[key] = Date()
        pruneIfNeeded()
    }

    func set(_ key: String, _ value: ReaderAttributedText, preparationKey: String? = nil) {
        preparationKeys[key] = preparationKey
        cache[key] = ReaderAttributedText(value.copyAttributedString())
        accessDates[key] = Date()
        pruneIfNeeded()
    }

    func remove(_ key: String) {
        cache[key] = nil
        accessDates[key] = nil
        preparationKeys[key] = nil
    }

    private func pruneIfNeeded() {
        guard cache.count > maxItemCount else { return }
        let overflow = cache.count - maxItemCount
        let keys = accessDates
            .sorted { $0.value < $1.value }
            .prefix(overflow)
            .map(\.key)
        for key in keys {
            cache[key] = nil
            accessDates[key] = nil
            preparationKeys[key] = nil
        }
    }
}

struct ReaderPageRange: Hashable, Sendable {
    let location: Int
    let length: Int

    static let empty = ReaderPageRange(location: 0, length: 0)

    var endLocation: Int {
        location + length
    }

    func clamped(to textLength: Int) -> ReaderPageRange {
        guard textLength > 0 else { return .empty }
        let resolvedLocation = min(max(location, 0), textLength)
        let resolvedEnd = min(max(endLocation, resolvedLocation), textLength)
        return ReaderPageRange(
            location: resolvedLocation,
            length: max(resolvedEnd - resolvedLocation, 0)
        )
    }

    func text(in source: NSString) -> String {
        let range = clamped(to: source.length)
        guard range.length > 0 else { return "" }
        return source.substring(with: NSRange(location: range.location, length: range.length))
    }
}

struct ReaderCachedChapterPages: Sendable {
    let cacheKey: String
    let bookID: String
    let chapterID: String
    let chapterIndex: Int
    let title: String
    let pageRanges: [ReaderPageRange]
    let loadedAt: Date

    var totalPages: Int { pageRanges.count }

    var totalCharacterCount: Int {
        title.count + pageRanges.reduce(0) { $0 + $1.length }
    }
}

struct ReaderChapterPageCacheBudget: Sendable {
    let maxChapterCount: Int
    let maxTotalCharacters: Int

    static let `default` = ReaderChapterPageCacheBudget(
        maxChapterCount: 7,
        maxTotalCharacters: 500_000
    )
}

actor ReaderChapterPageCache {
    static let shared = ReaderChapterPageCache()

    private let budget: ReaderChapterPageCacheBudget
    private var items: [String: ReaderCachedChapterPages] = [:]

    init(budget: ReaderChapterPageCacheBudget = .default) {
        self.budget = budget
    }

    func pageRanges(for cacheKey: String) -> [ReaderPageRange]? {
        items[cacheKey]?.pageRanges
    }

    nonisolated func cachedPageRanges(for cacheKey: String) -> [ReaderPageRange]? {
        ReaderChapterPageCacheMirror.shared.pageRanges(for: cacheKey)
    }

    func store(_ item: ReaderCachedChapterPages) {
        items[item.cacheKey] = item
        ReaderChapterPageCacheMirror.shared.store(item)
    }

    func prune(
        bookID: String,
        around chapterIndex: Int,
        maxCount: Int? = nil,
        maxTotalCharacters: Int? = nil
    ) {
        // 清理其它书的条目，换书后旧书条目清空，同时清 ReaderChapterPageCacheMirror
        let otherBookKeys = items.values.filter { $0.bookID != bookID }.map(\.cacheKey)
        for key in otherBookKeys {
            items[key] = nil
        }
        if !otherBookKeys.isEmpty {
            ReaderChapterPageCacheMirror.shared.remove(keys: otherBookKeys)
        }

        let resolvedCount = max(maxCount ?? budget.maxChapterCount, 1)
        let resolvedCharacters = max(maxTotalCharacters ?? budget.maxTotalCharacters, 1)
        let relevantItems = items.values
            .filter { $0.bookID == bookID }
            .sorted {
                let lhsDistance = abs($0.chapterIndex - chapterIndex)
                let rhsDistance = abs($1.chapterIndex - chapterIndex)
                if lhsDistance == rhsDistance {
                    return $0.loadedAt > $1.loadedAt
                }
                return lhsDistance < rhsDistance
            }

        var keptKeys: Set<String> = []
        var keptCharacterCount = 0

        for item in relevantItems {
            let nextCount = keptKeys.count + 1
            let nextCharacterCount = keptCharacterCount + item.totalCharacterCount
            if nextCount <= resolvedCount && nextCharacterCount <= resolvedCharacters {
                keptKeys.insert(item.cacheKey)
                keptCharacterCount = nextCharacterCount
            }
        }

        if keptKeys.isEmpty, let first = relevantItems.first {
            keptKeys.insert(first.cacheKey)
        }

        let removeKeys = relevantItems
            .map(\.cacheKey)
            .filter { !keptKeys.contains($0) }
        for key in removeKeys {
            items[key] = nil
        }
        ReaderChapterPageCacheMirror.shared.remove(keys: removeKeys)
    }

    /// 换书时显式清理其他书的缓存条目
    func removeAllExcept(bookID: String) {
        let otherBookKeys = items.values.filter { $0.bookID != bookID }.map(\.cacheKey)
        for key in otherBookKeys {
            items[key] = nil
        }
        if !otherBookKeys.isEmpty {
            ReaderChapterPageCacheMirror.shared.remove(keys: otherBookKeys)
        }
    }

    /// 全部清理（内存告警/重置）
    func removeAll() {
        let allKeys = Array(items.keys)
        items.removeAll()
        ReaderChapterPageCacheMirror.shared.remove(keys: allKeys)
    }

    func cachedChapterCount(bookID: String) -> Int {
        items.values.filter { $0.bookID == bookID }.count
    }

    func totalCharacterCount(bookID: String) -> Int {
        items.values
            .filter { $0.bookID == bookID }
            .reduce(0) { $0 + $1.totalCharacterCount }
    }
}

final class ReaderChapterPageCacheMirror {
    static let shared = ReaderChapterPageCacheMirror()

    private let lock = NSLock()
    private var items: [String: [ReaderPageRange]] = [:]

    func pageRanges(for cacheKey: String) -> [ReaderPageRange]? {
        lock.lock()
        let value = items[cacheKey]
        lock.unlock()
        return value
    }

    func store(_ item: ReaderCachedChapterPages) {
        lock.lock()
        items[item.cacheKey] = item.pageRanges
        lock.unlock()
    }

    func remove(keys: [String]) {
        guard !keys.isEmpty else { return }
        lock.lock()
        for key in keys {
            items[key] = nil
        }
        lock.unlock()
    }

    func count() -> Int {
        lock.lock()
        let count = items.count
        lock.unlock()
        return count
    }
}

struct ReaderPrefetchPolicy {
    static let maxPrefetchableContentLength = 120_000
    static let forwardCountKey = "reader.prefetch.forwardCount"
    static let forwardCountChoices = [1, 3, 5]

    static func configuredForwardCount(defaults: UserDefaults = .standard) -> Int {
        let configured = defaults.integer(forKey: forwardCountKey)
        return forwardCountChoices.contains(configured) ? configured : normalForwardCount
    }

    static let normalForwardCount = 5
    static let acceleratedForwardCount = 5
    static let previousCount = 3
    /// 必须容得下整个文本窗口（前 + 当前 + 后），否则预取到的章节会被立刻淘汰、白花网络；
    /// 实际内存仍由 `memoryTextBudget` 兜底。
    static let memoryChapterCount = previousCount + 1 + acceleratedForwardCount
    // UTF-16 text budget, independent of the three-chapter page layout window.
    static let memoryTextBudget = 1_200_000

    /// Counts readable chapters, not raw TOC rows (volumes are skipped).
    /// `count` 是向后章数，`backwardCount` 是向前章数；交替取，向后优先。
    static func nearbyIndices(around center: Int, chapters: [ChapterItem], count: Int = normalForwardCount,
                              backwardCount: Int = previousCount,
                              isReadable: (ChapterItem) -> Bool) -> [Int] {
        guard chapters.indices.contains(center), count > 0 else { return [] }
        func scan(from start: Int, step: Int, limit: Int) -> [Int] {
            var indices: [Int] = [], cursor = start
            while chapters.indices.contains(cursor), indices.count < limit {
                if isReadable(chapters[cursor]) { indices.append(cursor) }
                cursor += step
            }
            return indices
        }
        let forward = scan(from: center + 1, step: 1, limit: count)
        let backward = scan(from: center - 1, step: -1, limit: max(0, backwardCount))
        var result: [Int] = []
        for distance in 0..<max(forward.count, backward.count) {
            if distance < forward.count { result.append(forward[distance]) }
            if distance < backward.count { result.append(backward[distance]) }
        }
        return result
    }

    static func shouldPrefetch(currentContentLength: Int, chapterCount: Int) -> Bool {
        guard chapterCount > 1 else { return false }
        return currentContentLength <= maxPrefetchableContentLength
    }
}

/// Energy guard for automatic chapter prefetch (presentation policy, not Core).
///
/// - Serious thermal state keeps only the next readable chapter. Critical
///   thermal state pauses all automatic prefetch; foreground loads stay available.
/// - Low Power Mode disables the delayed expansion wave; the initial
///   next-chapter prefetch is still allowed so normal reading stays smooth.
enum ReaderEnergyPolicy {
    static func allowsAutomaticPrefetch(
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState,
        isLowPowerModeEnabled: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    ) -> Bool {
        switch thermalState {
        case .critical:
            return false
        case .nominal, .fair, .serious:
            break
        @unknown default:
            break
        }
        return true
    }

    static func allowsExpandedPrefetch(
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState,
        isLowPowerModeEnabled: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    ) -> Bool {
        guard allowsAutomaticPrefetch(
            thermalState: thermalState,
            isLowPowerModeEnabled: isLowPowerModeEnabled
        ) else { return false }
        return !isLowPowerModeEnabled && thermalState != .serious
    }
}
