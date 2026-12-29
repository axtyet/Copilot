//
//  SourceSearchHealthStore.swift
//  mtsk
//
//  日常搜索里每个书源连续失败了多少次。
//
//  86 个源的实测里，56 个每次搜索都失败（Android 同样失败，站点侧的问题），它们贡献 0 条结果，
//  却每次都占一个最长 20 秒的超时名额——全源搜索要 40–120 秒收敛主要就是它们拖的。
//  「检测站点」能查出来，但它是用户手动发起的一次性任务；这里把每次搜索的结论累计下来，
//  站点管理页据此标出「搜索屡次失败」并提供一键禁用，决定权留给用户，不自动禁用。
//
//  计数规则：
//  - 有一次成功就清零；失败（不含 `[blocked]`，那是登录/验证一类需要用户处理的）+1
//  - 只在整轮搜索至少有一个源出了结果时才记账：全军覆没多半是用户断网，不是书源坏了
//  - 用户中途停止的搜索不会走到记账这一步
//
//  同时累计成功/失败总次数（同一记账口径），供推荐采样合成健康分（成功率）；
//  站点管理页的标红口径不变，仍只看连续失败。
//

import Foundation

final class SourceSearchHealthStore: @unchecked Sendable {
    static let shared = SourceSearchHealthStore()

    /// 连续失败到这个次数，站点管理页就标出来。
    static let flagThreshold = 5

    private let defaults: UserDefaults
    private let lock = NSLock()
    private let key = "sourceSearchHealth.consecutiveFailures"
    private let totalsKey = "sourceSearchHealth.totals"
    /// alias → 上次记账失败的 epoch 秒：推荐半开探测按它轮换死源
    /// （最久没试过的先探），成功清零时一并删除。
    private let lastFailureKey = "sourceSearchHealth.lastFailureAt"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func consecutiveFailures(alias: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return load()[alias] ?? 0
    }

    /// 连续失败次数达到阈值的书源。
    func flaggedAliases() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set(load().filter { $0.value >= Self.flagThreshold }.keys)
    }

    /// 单个书源的健康快照：连续失败 + 累计成功率（无样本时 successRate 为 nil）
    /// + 上次失败时间（半开探测轮换用，无记录为 nil）。
    struct Health: Equatable {
        let consecutiveFailures: Int
        let successCount: Int
        let failureCount: Int
        var lastFailureAt: Date? = nil
        var sampleCount: Int { successCount + failureCount }
        var successRate: Double? {
            sampleCount > 0 ? Double(successCount) / Double(sampleCount) : nil
        }
    }

    /// 批量健康快照（推荐采样一次取全池，避免逐源加锁读 UserDefaults）。
    func healthByAlias() -> [String: Health] {
        lock.lock()
        defer { lock.unlock() }
        let counts = load()
        let totals = loadTotals()
        let lastFailures = loadLastFailures()
        var result: [String: Health] = [:]
        for alias in Set(counts.keys).union(totals.keys).union(lastFailures.keys) {
            let total = totals[alias] ?? [0, 0]
            result[alias] = Health(
                consecutiveFailures: counts[alias] ?? 0,
                successCount: total.first ?? 0,
                failureCount: total.count > 1 ? total[1] : 0,
                lastFailureAt: lastFailures[alias].map { Date(timeIntervalSince1970: $0) }
            )
        }
        return result
    }

    /// 按一轮搜索的报告记账。同一个源在一轮里有多条报告时，任意一条成功就算成功。
    /// 推荐召回截止取消的慢源以 `[slow]` 报告进来（见 SearchBooksUseCase）：
    /// 与普通失败同账（连续计数 + 成功率），只是消息可区分——永远慢的源
    /// 若不记账，健康分永不下降、每轮照占截止名额；成功一次即全清，
    /// 半开探测成功同样恢复。`now` 可注入供单测锁定失败时间。
    func record(reports: [SourceRunReport], now: Date = Date()) {
        var succeeded = Set<String>()
        var failed = Set<String>()
        for report in reports {
            if report.success {
                // 推荐结果缓存命中/早停跳过不是新的成功证据，不清连续失败、不计成功率。
                if !(report.message?.hasPrefix("[cached") ?? false),
                   !(report.message?.hasPrefix("[skipped]") ?? false) {
                    succeeded.insert(report.sourceID)
                }
            } else if Self.countsAsFailure(report) {
                failed.insert(report.sourceID)
            }
        }
        failed.subtract(succeeded)
        guard !succeeded.isEmpty || !failed.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }
        var counts = load()
        for alias in succeeded {
            counts[alias] = nil
        }
        for alias in failed {
            counts[alias, default: 0] += 1
        }
        save(counts)
        var totals = loadTotals()
        for alias in succeeded {
            var total = totals[alias] ?? [0, 0]
            total[0] += 1
            totals[alias] = total
        }
        for alias in failed {
            var total = totals[alias] ?? [0, 0]
            if total.count < 2 { total += [0] }
            total[1] += 1
            totals[alias] = total
        }
        saveTotals(totals)
        var lastFailures = loadLastFailures()
        for alias in succeeded {
            lastFailures[alias] = nil
        }
        for alias in failed {
            lastFailures[alias] = now.timeIntervalSince1970
        }
        saveLastFailures(lastFailures)
    }

    /// 被拦（`[blocked]`）和没搜到（`[empty]`）都不是站点坏了：既不记失败，也不清旧账。
    /// 缓存命中（`[cached]`/`[cached-fail]`）与早停跳过（`[skipped]`）不是
    /// 本轮真实请求结论，同样不重复记账（首次失败时已记过）。
    /// 截止慢源（`[slow]`）是真实请求结论，计入失败。
    static func countsAsFailure(_ report: SourceRunReport) -> Bool {
        guard !report.success else { return false }
        let message = report.message ?? ""
        return !message.hasPrefix("[blocked]") && !message.hasPrefix("[empty]")
            && !message.hasPrefix("[cached") && !message.hasPrefix("[skipped]")
    }

    /// 用户重新启用或删除书源时清掉旧账：重新启用意味着用户想再给它一次机会。
    func reset(aliases: some Sequence<String>) {
        lock.lock()
        defer { lock.unlock() }
        var counts = load()
        var totals = loadTotals()
        var lastFailures = loadLastFailures()
        let before = counts.count
        let totalsBefore = totals.count
        let lastFailuresBefore = lastFailures.count
        for alias in aliases {
            counts[alias] = nil
            totals[alias] = nil
            lastFailures[alias] = nil
        }
        if counts.count != before {
            save(counts)
        }
        if totals.count != totalsBefore {
            saveTotals(totals)
        }
        if lastFailures.count != lastFailuresBefore {
            saveLastFailures(lastFailures)
        }
    }

    private func load() -> [String: Int] {
        defaults.dictionary(forKey: key) as? [String: Int] ?? [:]
    }

    /// totals 形如 alias → [成功次数, 失败次数]。
    private func loadTotals() -> [String: [Int]] {
        defaults.dictionary(forKey: totalsKey) as? [String: [Int]] ?? [:]
    }

    private func saveTotals(_ totals: [String: [Int]]) {
        if totals.isEmpty {
            defaults.removeObject(forKey: totalsKey)
        } else {
            defaults.set(totals, forKey: totalsKey)
        }
    }

    private func loadLastFailures() -> [String: Double] {
        defaults.dictionary(forKey: lastFailureKey) as? [String: Double] ?? [:]
    }

    private func saveLastFailures(_ lastFailures: [String: Double]) {
        if lastFailures.isEmpty {
            defaults.removeObject(forKey: lastFailureKey)
        } else {
            defaults.set(lastFailures, forKey: lastFailureKey)
        }
    }

    private func save(_ counts: [String: Int]) {
        if counts.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(counts, forKey: key)
        }
    }
}
