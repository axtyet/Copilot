//
//  ReadAloudStartDecision.swift
//  mtsk
//
//  speech-resume：听书入口决策纯函数（P2 可测）。
//  规则：
//  - 同书正在播 → 不重建（面板负责展示/暂停）。
//  - 同书暂停/失败且有内容 → 原地 resume/retry。
//  - 其余（stop 后重进、跨书、全新）→ 有听书历史则继续听，无历史则从当前位置听。
//

import Foundation

enum ReadAloudPositionPreference: String, CaseIterable {
    case ask
    case lastListened
    case currentReading

    static let defaultsKey = "reader.listening.startPositionPreference"

    static var current: Self {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .ask
    }

    var title: String {
        switch self {
        case .ask: String(localized: "进度不同时询问")
        case .lastListened: String(localized: "继续听书进度")
        case .currentReading: String(localized: "从当前阅读位置开始")
        }
    }
}

/// 听书入口决策结果。
enum ReadAloudStartDecision: Equatable, Sendable {
    /// 什么都不做（同书正在播）。
    case none
    /// 同书暂停/失败：原地 resume（失败走统一重试）。
    case resumePaused
    /// 按存储的听书进度继续。
    case resumeStored
    /// 从当前 Reader 可见位置开始。
    case fromCurrentLocation
}

enum ReadAloudStartDecider {
    static func decide(
        isPlaying: Bool,
        sessionBookID: String?,
        currentBookID: String,
        hasSegments: Bool,
        phase: ReadAloudPhase,
        hasStoredProgress: Bool
    ) -> ReadAloudStartDecision {
        let isSameBook = sessionBookID == currentBookID
        if isPlaying {
            // 播跨书时也要切到本书（调用方随后走存储/当前位置分支）；同书在播才忽略。
            return isSameBook ? .none : (hasStoredProgress ? .resumeStored : .fromCurrentLocation)
        }
        if isSameBook, hasSegments, phase == .paused || phase.isFailed {
            return .resumePaused
        }
        return hasStoredProgress ? .resumeStored : .fromCurrentLocation
    }
}

/// 启动解析结果：决策 + 决策依据的最新听书进度。
struct ReadAloudStartPlan: Equatable, Sendable {
    let decision: ReadAloudStartDecision
    let resume: ReadAloudProgressEntry?
}

/// 听书恢复位置与当前阅读位置冲突时的处理结果。在线与本地阅读器共用同一套规则。
enum ReadAloudPositionChoiceOutcome: Equatable, Sendable {
    /// 按存储的听书进度继续（或本就没有冲突）。
    case proceedStored
    /// 弹选择卡让用户决定继续听还是从阅读位置听。
    case ask
    /// 改从当前阅读位置开始。
    case startFromCurrent
}

enum ReadAloudPositionChoiceResolver {
    /// 纯函数：只依赖启动计划、候选恢复进度、是否需要询问以及用户偏好。
    /// `needsChoice` 由调用方用 `ReadAloudReadingPosition.needsChoice` 计算后传入。
    static func outcome(
        plan: ReadAloudStartPlan,
        candidateResume: ReadAloudProgressEntry?,
        needsChoice: Bool,
        preference: ReadAloudPositionPreference
    ) -> ReadAloudPositionChoiceOutcome {
        guard plan.decision == .resumeStored || plan.decision == .resumePaused,
              candidateResume != nil, needsChoice else { return .proceedStored }
        switch preference {
        case .ask: return .ask
        case .lastListened: return .proceedStored
        case .currentReading: return .startFromCurrent
        }
    }
}

/// 启动请求票据：代次 + 请求时的 bookID，用于丢弃过期异步结果（P1 stale-result）。
struct ReadAloudStartTicket: Equatable, Sendable {
    let generation: UInt64
    let bookID: String

    /// 仅当“仍是最新一次点击”且“Reader 仍在同一本书”时有效。
    func isCurrent(generation: UInt64, bookID: String) -> Bool {
        self.generation == generation && self.bookID == bookID
    }
}

enum ReadAloudStartResolver {
    /// 点击听书时读取一次最新数据库状态再决策（P1）：
    /// Reader 本地缓存的 `readAloudResumeProgress` 只负责展示，
    /// 启动决策永远以 Repository 最新值为准，避免首存与刷新竞态后误走“从头开始”。
    ///
    /// 数据库读取失败必须抛错、由调用方提示重试，绝不能降级为“从当前位置开始”：
    /// 后者会在数据库恢复后以更新的 updatedAt 覆盖正确的听书历史（P1）。
    /// 同书在播/暂停/失败不需要查库，直接返回，避免无谓读取。
    @MainActor
    static func plan(
        currentBookID: String,
        session: ReadAloudSessionStore,
        repository: any ReadAloudProgressRepositoryProtocol
    ) async throws -> ReadAloudStartPlan {
        let sameBook = session.readAloudBookID == currentBookID
        if session.isPlaying, sameBook {
            return ReadAloudStartPlan(decision: .none, resume: nil)
        }
        if sameBook,
           !session.segments.isEmpty,
           session.phase == .paused || session.phase.isFailed {
            return ReadAloudStartPlan(decision: .resumePaused, resume: nil)
        }
        // 只有真正需要决定“继续听还是当前位置”时才读库；失败向上抛。
        let latest = try await repository.fetch(bookID: currentBookID)
        // 读库期间 Session 可能已变化（开播/暂停/切书）：用最新状态重新判定（P1 stale-result）。
        let decision = ReadAloudStartDecider.decide(
            isPlaying: session.isPlaying,
            sessionBookID: session.readAloudBookID,
            currentBookID: currentBookID,
            hasSegments: !session.segments.isEmpty,
            phase: session.phase,
            hasStoredProgress: latest != nil
        )
        return ReadAloudStartPlan(decision: decision, resume: latest)
    }
}
