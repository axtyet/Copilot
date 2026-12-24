//
//  SourceHealthTracker.swift
//  mtsk
//
//  书源健康度 PR4：按书源 ID 累加 SourceHealthState，供阅读时的真实抓取结果写入、
//  供设置页/错误卡片读出。只在本次 App 运行期间有效（不持久化）——重启后重新观察，
//  符合"看的是现在好不好用"而不是"精确历史评分"的设计意图。
//

import Foundation

@MainActor
final class SourceHealthTracker {
    /// 生产代码使用 `.shared`；单测需要隔离时直接 `SourceHealthTracker()` 开一个新实例，
    /// 不会互相污染。
    static let shared = SourceHealthTracker()

    private var states: [String: SourceHealthState] = [:]

    func recordOutcome(sourceID: String, success: Bool, latencyMs: Int?, at date: Date = Date()) {
        let trimmed = sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var state = states[trimmed] ?? SourceHealthState()
        state.record(success: success, latencyMs: latencyMs, at: date)
        states[trimmed] = state
    }

    func state(for sourceID: String) -> SourceHealthState {
        states[sourceID] ?? SourceHealthState()
    }

    func tier(for sourceID: String) -> SourceHealthTier {
        state(for: sourceID).tier
    }
}
