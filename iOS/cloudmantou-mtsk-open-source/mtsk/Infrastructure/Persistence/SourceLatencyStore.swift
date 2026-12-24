//
//  SourceLatencyStore.swift
//  mtsk
//
//  书源「加载慢」适配：记下每个书源最近成功请求的耗时（指数移动平均），
//  用来让慢源在搜索/换源列表里晚一点排队，也让已知很快的源更早释放并发名额。
//  这里只记成功请求：失败、超时、取消都不是耗时证据，不能拿来判断快慢。
//

import Foundation

/// 快慢分档。集中在纯类型里，调度与换源列表共用同一套阈值。
enum SourceLatencyPolicy {
    static let fastThresholdMs = 1_200
    static let slowThresholdMs = 4_000

    enum Speed: Int {
        case fast = 0
        case normal = 1
        case slow = 2
    }

    static func speed(for latencyMs: Int?) -> Speed {
        guard let latencyMs, latencyMs > 0 else { return .normal }
        if latencyMs <= fastThresholdMs { return .fast }
        if latencyMs > slowThresholdMs { return .slow }
        return .normal
    }

    /// 已知很快的源，全局搜索里不必等满 10 秒——到点就放行，把名额让给后面的源。
    /// 单源搜索和 WebView 源不动，它们本来就该有耐心。
    static func adaptedTimeout(_ base: TimeInterval, latencyMs: Int?) -> TimeInterval {
        guard let latencyMs, speed(for: latencyMs) == .fast else { return base }
        return min(base, 8)
    }
}

/// 轻量的耗时记忆。线程安全，默认写 UserDefaults，重启后仍能把慢源排在后面。
final class SourceLatencyStore: @unchecked Sendable {
    static let shared = SourceLatencyStore()

    private let prefix = "sourceLatency.v1."
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var cache: [String: Int]?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func latencyMs(for alias: String) -> Int? {
        let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        loadIfNeeded()
        return cache?[trimmed]
    }

    func latencies(for aliases: [String]) -> [String: Int] {
        lock.lock()
        defer { lock.unlock() }
        loadIfNeeded()
        var result: [String: Int] = [:]
        for alias in aliases {
            let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let value = cache?[trimmed] {
                result[trimmed] = value
            }
        }
        return result
    }

    /// 新样本占三成，旧均值占七成：一次抖动不会把快源误判成慢源。
    func record(alias: String, elapsedMs: Int) {
        let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, elapsedMs > 0 else { return }
        let sample = min(max(elapsedMs, 1), 60_000)
        lock.lock()
        loadIfNeeded()
        let next: Int
        if let previous = cache?[trimmed] {
            next = max(1, Int((Double(previous) * 0.7 + Double(sample) * 0.3).rounded()))
        } else {
            next = sample
        }
        cache?[trimmed] = next
        defaults.set(next, forKey: prefix + trimmed)
        lock.unlock()
    }

    func reset(aliases: [String]) {
        lock.lock()
        loadIfNeeded()
        for alias in aliases {
            let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            cache?.removeValue(forKey: trimmed)
            defaults.removeObject(forKey: prefix + trimmed)
        }
        lock.unlock()
    }

    /// 只在锁内调用。
    private func loadIfNeeded() {
        guard cache == nil else { return }
        var loaded: [String: Int] = [:]
        for (key, value) in defaults.dictionaryRepresentation() {
            guard key.hasPrefix(prefix) else { continue }
            let alias = String(key.dropFirst(prefix.count))
            if let number = value as? NSNumber {
                loaded[alias] = number.intValue
            }
        }
        cache = loaded
    }
}
