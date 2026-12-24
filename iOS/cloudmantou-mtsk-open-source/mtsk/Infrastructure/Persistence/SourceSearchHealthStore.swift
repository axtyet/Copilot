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

import Foundation

final class SourceSearchHealthStore: @unchecked Sendable {
    static let shared = SourceSearchHealthStore()

    /// 连续失败到这个次数，站点管理页就标出来。
    static let flagThreshold = 5

    private let defaults: UserDefaults
    private let lock = NSLock()
    private let key = "sourceSearchHealth.consecutiveFailures"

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

    /// 按一轮搜索的报告记账。同一个源在一轮里有多条报告时，任意一条成功就算成功。
    func record(reports: [SourceRunReport]) {
        var succeeded = Set<String>()
        var failed = Set<String>()
        for report in reports {
            if report.success {
                succeeded.insert(report.sourceID)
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
    }

    /// 被拦（`[blocked]`）和没搜到（`[empty]`）都不是站点坏了：既不记失败，也不清旧账。
    static func countsAsFailure(_ report: SourceRunReport) -> Bool {
        guard !report.success else { return false }
        let message = report.message ?? ""
        return !message.hasPrefix("[blocked]") && !message.hasPrefix("[empty]")
    }

    /// 用户重新启用或删除书源时清掉旧账：重新启用意味着用户想再给它一次机会。
    func reset(aliases: some Sequence<String>) {
        lock.lock()
        defer { lock.unlock() }
        var counts = load()
        let before = counts.count
        for alias in aliases {
            counts[alias] = nil
        }
        if counts.count != before {
            save(counts)
        }
    }

    private func load() -> [String: Int] {
        defaults.dictionary(forKey: key) as? [String: Int] ?? [:]
    }

    private func save(_ counts: [String: Int]) {
        if counts.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(counts, forKey: key)
        }
    }
}
