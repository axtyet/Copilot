//
//  SourceCheckJobModels.swift
//  mtsk
//
//  Persistent model for source-check batches. A job owns its queue, so pages
//  are observers — never owners — of a running check.
//

import Foundation

protocol SourceCheckJobRepositoryProtocol: Sendable {
    func saveJob(_ job: SourceCheckJobRecord) async throws
    func saveItem(_ item: SourceCheckItemRecord) async throws
    func items(jobID: String) async throws -> [SourceCheckItemRecord]
    func fetchJob(id: String) async throws -> SourceCheckJobRecord?
    func updateJobTotalCount(id: String, totalCount: Int) async throws
    func latestUnfinishedJob() async throws -> SourceCheckJobRecord?
    @discardableResult func markStaleRunningAsInterrupted() async throws -> Int
}

/// Application job outcomes include cancellation and preflight skips. Keep
/// their persisted raw values stable without extending the frozen engine enum.
enum SourceCheckOutcome: String, Codable, Hashable, Sendable, CaseIterable {
    case success
    case blocked
    case fail
    case cancelled
    case skipped

    init(executionOutcome: SourceExecutionOutcome) {
        switch executionOutcome {
        case .success: self = .success
        case .blocked: self = .blocked
        case .fail: self = .fail
        case .cancelled: self = .cancelled
        case .skipped: self = .skipped
        }
    }
}

/// Batch lifecycle. `paused` still owns its queue; `cancelled`/`done` are
/// terminal. There is no "background" state here: the scheduler (PR4) only
/// decides when the worker may run, it never forks a second queue.
enum SourceCheckJobStatus: String, Codable, Sendable {
    case running
    case paused
    case done
    case cancelled
}

/// Per-source lifecycle inside a job.
enum SourceCheckItemStatus: String, Codable, Sendable {
    case pending
    case running
    case passed
    case failed
    case skipped
    case cancelled
    /// Abandoned without running: source deleted/changed mid-run, or a
    /// previous process died mid-item. Never a verdict on the source.
    case interrupted

    var isTerminal: Bool {
        switch self {
        case .pending, .running:
            return false
        case .passed, .failed, .skipped, .cancelled, .interrupted:
            return true
        }
    }
}

struct SourceCheckJobRecord: Codable, Sendable, Identifiable {
    var id: String { jobID }

    let jobID: String
    let createdAt: Date
    let keyword: String
    let mode: String
    var status: SourceCheckJobStatus
    var totalCount: Int
    var finishedAt: Date?
    /// Disable-on-verdict was armed for this batch. Persisted so a resumed
    /// job keeps the user's choice.
    var autoDisable: Bool

    init(
        jobID: String = UUID().uuidString,
        createdAt: Date = Date(),
        keyword: String,
        mode: String = "full",
        status: SourceCheckJobStatus = .running,
        totalCount: Int,
        finishedAt: Date? = nil,
        autoDisable: Bool = false
    ) {
        self.jobID = jobID
        self.createdAt = createdAt
        self.keyword = keyword
        self.mode = mode
        self.status = status
        self.totalCount = totalCount
        self.finishedAt = finishedAt
        self.autoDisable = autoDisable
    }
}

struct SourceCheckItemRecord: Codable, Sendable {
    let jobID: String
    let sourceAlias: String
    let sourceName: String
    /// `StoredSource.updatedAt` at enqueue time. A mismatch at dispatch means
    /// the user edited the source mid-run: skip, never overwrite new config
    /// with a stale check.
    let sourceRevision: Double
    var status: SourceCheckItemStatus
    var outcomeRaw: String?
    var failureGroup: String?
    var stagesJSON: String?
    var startedAt: Date?
    var finishedAt: Date?
    var note: String?

    init(
        jobID: String,
        sourceAlias: String,
        sourceName: String,
        sourceRevision: Double,
        status: SourceCheckItemStatus = .pending,
        outcomeRaw: String? = nil,
        failureGroup: String? = nil,
        stagesJSON: String? = nil,
        startedAt: Date? = nil,
        finishedAt: Date? = nil,
        note: String? = nil
    ) {
        self.jobID = jobID
        self.sourceAlias = sourceAlias
        self.sourceName = sourceName
        self.sourceRevision = sourceRevision
        self.status = status
        self.outcomeRaw = outcomeRaw
        self.failureGroup = failureGroup
        self.stagesJSON = stagesJSON
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.note = note
    }

    var outcome: SourceCheckOutcome? {
        outcomeRaw.flatMap(SourceCheckOutcome.init(rawValue:))
    }
}

/// Single authority for bottom-of-screen check UI. Exactly one container is
/// rendered from this state; parallel progress/result props only feed its
/// content. Terminal states carry their job so a stale timer or an older
/// job can never overwrite newer UI.
enum SourceCheckDisplayState: Equatable, Sendable {
    case idle
    case running(jobID: String)
    case paused(jobID: String)
    case cancelling(jobID: String)
    case completed(jobID: String, passed: Int, failed: Int, timeout: Int, skipped: Int, cancelled: Int, disabled: Int)
    case cancelled(jobID: String, done: Int, total: Int)
    case resumable(jobID: String, remaining: Int)

    var jobID: String? {
        switch self {
        case .idle:
            return nil
        case .running(let id), .paused(let id), .cancelling(let id),
             .completed(let id, _, _, _, _, _, _), .cancelled(let id, _, _), .resumable(let id, _):
            return id
        }
    }

    /// 检测结束后给用户的一句话：全部通过才说「检测成功」，否则带上失败/超时数量。
    var completionSummary: String? {
        guard case let .completed(_, passed, failed, timeout, skipped, cancelled, disabled) = self else { return nil }
        let problems = failed + timeout
        if problems == 0 && cancelled == 0 {
            return skipped > 0 ? "检测完成：通过 \(passed)，跳过 \(skipped)" : "检测成功"
        }
        var parts = ["通过 \(passed)"]
        if failed > 0 { parts.append("失败 \(failed)") }
        if timeout > 0 { parts.append("超时 \(timeout)") }
        if cancelled > 0 { parts.append("取消 \(cancelled)") }
        if disabled > 0 { parts.append("已禁用 \(disabled)") }
        return "检测完成：" + parts.joined(separator: "，")
    }

    var isResumable: Bool {
        if case .resumable = self { return true }
        return false
    }
}

/// Decides whether a finished check may auto-disable its source. Only
/// genuine, determinate failures qualify: timeouts are indeterminate
/// (often just a bad network), and blocked/cancelled/skipped checks carry
/// no verdict at all.
enum SourceCheckAutoDisablePolicy {
    static func shouldDisable(result: SourceCheckResult) -> Bool {
        guard result.outcome == .fail else { return false }
        guard let group = result.failureGroup?.trimmingCharacters(in: .whitespacesAndNewlines),
              !group.isEmpty else { return false }
        return group != "校验超时"
    }
}
