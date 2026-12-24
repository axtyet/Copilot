//
//  SourceHealthState.swift
//  mtsk
//
//  书源健康度 PR4：把"这个书源最近好不好用"归纳成三档（良好/偶有超时/连续失败），
//  只看最近一段真实阅读里的成功/失败和耗时，不做精确评分数字——纯函数，不碰网络、
//  不碰数据库。有状态的累加部分在 SourceHealthTracker 里。
//

import Foundation
import SwiftUI

/// 三档健康状态；`.unknown` 表示这个书源在本次使用期间还没有被真实读取过，
/// 不该在列表里显示任何标签（不能把"没数据"误当成"良好"）。
enum SourceHealthTier: Equatable {
    case unknown
    case good
    case warn
    case bad
}

struct SourceHealthState: Equatable {
    /// 连续失败达到这个次数直接判定「连续失败」，和 ReaderChapterFailureTracker
    /// 的冷却阈值保持一致（都是三次），不另发明一套节奏。
    static let consecutiveFailuresForBad = 3
    /// 「偶有超时」只看最近这么多次里有没有失败，太久以前的失败不该一直占着警告。
    static let maxRecentOutcomes = 8
    /// 成功但耗时超过这个值也算「偶有超时」，即使没有真正失败。
    static let slowLatencyThresholdMs = 2500

    private(set) var consecutiveFailures = 0
    /// 最近若干次的成功/失败，最旧的在最前面；只用来判断"是不是偶尔失败过"，不做加权计算。
    private(set) var recentOutcomes: [Bool] = []
    /// 只在成功时更新；失败时保留上一次成功的耗时参考意义不大，直接置空更诚实。
    private(set) var lastLatencyMs: Int?
    private(set) var lastCheckedAt: Date?

    mutating func record(success: Bool, latencyMs: Int?, at date: Date) {
        consecutiveFailures = success ? 0 : consecutiveFailures + 1
        recentOutcomes.append(success)
        if recentOutcomes.count > Self.maxRecentOutcomes {
            recentOutcomes.removeFirst(recentOutcomes.count - Self.maxRecentOutcomes)
        }
        lastLatencyMs = success ? latencyMs : nil
        lastCheckedAt = date
    }

    var tier: SourceHealthTier {
        guard lastCheckedAt != nil else { return .unknown }
        if consecutiveFailures >= Self.consecutiveFailuresForBad { return .bad }
        let hadRecentFailure = recentOutcomes.contains(false)
        let isSlow = (lastLatencyMs ?? 0) > Self.slowLatencyThresholdMs
        if hadRecentFailure || isSlow { return .warn }
        return .good
    }
}

/// 三档健康状态的展示文案与颜色；颜色沿用 SourceDetailView 里「已启用/已禁用」
/// 同一套系统语义色（.green/.orange/.red），不另配一套彩色圆点。
enum SourceHealthLabel {
    static func text(for state: SourceHealthState) -> String? {
        switch state.tier {
        case .unknown:
            return nil
        case .good:
            if let ms = state.lastLatencyMs { return String(localized: "良好 · \(ms)ms") }
            return String(localized: "良好")
        case .warn:
            return String(localized: "偶有超时")
        case .bad:
            return String(localized: "连续失败")
        }
    }

    static func systemImage(for state: SourceHealthState) -> String {
        switch state.tier {
        case .unknown, .good:
            return "checkmark.circle.fill"
        case .warn:
            return "exclamationmark.triangle.fill"
        case .bad:
            return "xmark.circle.fill"
        }
    }

    static func tintColor(for state: SourceHealthState) -> Color {
        switch state.tier {
        case .unknown:
            return .secondary
        case .good:
            return .green
        case .warn:
            return .orange
        case .bad:
            return .red
        }
    }
}
