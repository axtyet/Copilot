//
//  SourceVerificationHelp.swift
//  mtsk
//
//  同步浏览器验证事务协调器：
//  - 单弹窗仲裁：前台同一时刻最多呈现一个验证窗口，且尊重外部登录弹窗互斥；
//  - 同源并发合并等待、异源明确拒止（绝不静默返回空正文诱发死循环）；
//  - 发起方取消/超时后保留占位直至弹窗退场完毕，防止 UIKit 动画期间强抢 present 丢回调。
//

import Foundation

struct SourceBrowserVerificationRequest: Sendable, Equatable {
    let sourceKey: String
    let sourceName: String
    let url: String
    let title: String
    let verificationEnable: Bool
    let refetchAfterSuccess: Bool
    let userAgent: String?
}

struct SourceBrowserVerificationOutcome: Sendable, Equatable {
    let body: String?
    let action: SourceBrowserAction

    static let cancelled = SourceBrowserVerificationOutcome(body: nil, action: .cancel)
}

enum SourceBrowserVerificationResolution: Sendable, Equatable {
    case completed(SourceBrowserVerificationOutcome)
    case coalesced(SourceBrowserVerificationOutcome, leaderURL: String)
    case busyWithOtherSource(activeSourceName: String?)
    case cancelled
    case timedOut
}

final class SourceBrowserVerificationCoordinator: @unchecked Sendable {
    static let shared = SourceBrowserVerificationCoordinator()
    private static let waitSlice: TimeInterval = 0.2

    private final class ActiveSession: @unchecked Sendable {
        let id = UUID()
        let sourceKey: String
        let sourceName: String
        let url: String

        private let condition = NSCondition()
        private var outcome: SourceBrowserVerificationOutcome?
        private var blockedByForegroundAuth = false
        private var abandoned = false
        private var isFinished = false

        init(sourceKey: String, sourceName: String, url: String) {
            self.sourceKey = sourceKey
            self.sourceName = sourceName
            self.url = url
        }

        var isAbandoned: Bool {
            condition.lock()
            defer { condition.unlock() }
            return abandoned
        }

        func markAbandoned() {
            condition.lock()
            abandoned = true
            condition.broadcast()
            condition.unlock()
        }

        func complete(
            outcome: SourceBrowserVerificationOutcome,
            blockedByForegroundAuth: Bool = false
        ) {
            condition.lock()
            if !isFinished {
                self.outcome = outcome
                self.blockedByForegroundAuth = blockedByForegroundAuth
                self.isFinished = true
                condition.broadcast()
            }
            condition.unlock()
        }

        func signalWaiters() {
            condition.lock()
            condition.broadcast()
            condition.unlock()
        }

        enum WaitOutcome {
            case finished(SourceBrowserVerificationOutcome, blockedByForegroundAuth: Bool)
            case abandoned
            case cancelled
            case timedOut
        }

        func wait(timeout: TimeInterval, isCancelled: () -> Bool) -> WaitOutcome {
            let deadline = Date(timeIntervalSinceNow: max(timeout, 0.05))
            let observerID = ScriptWorkerPool.addCurrentCancellationObserver { [weak self] in
                self?.signalWaiters()
            }
            defer { ScriptWorkerPool.removeCurrentCancellationObserver(observerID) }

            condition.lock()
            while !isFinished {
                if abandoned {
                    condition.unlock()
                    return .abandoned
                }
                if isCancelled() {
                    condition.unlock()
                    return .cancelled
                }
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 {
                    condition.unlock()
                    return .timedOut
                }
                condition.wait(until: Date(timeIntervalSinceNow: min(remaining, SourceBrowserVerificationCoordinator.waitSlice)))
            }
            let finalOutcome = outcome ?? .cancelled
            let blocked = blockedByForegroundAuth
            condition.unlock()
            return .finished(finalOutcome, blockedByForegroundAuth: blocked)
        }
    }

    private let lock = NSLock()
    private var activeSession: ActiveSession?

    init() {}

    func verifySynchronously(
        _ request: SourceBrowserVerificationRequest,
        timeout: TimeInterval = 120,
        isCancelled: () -> Bool = { ScriptWorkerPool.isCurrentExecutionCancelled },
        canPresentForeground: @escaping @MainActor () -> Bool = { true },
        present: @escaping @MainActor (SourceBrowserVerificationRequest) async -> SourceBrowserVerificationOutcome
    ) -> SourceBrowserVerificationResolution {
        if isCancelled() { return .cancelled }

        let normalizedKey = request.sourceKey.trimmingCharacters(in: .whitespacesAndNewlines)

        enum Role {
            case leader(ActiveSession)
            case coalesced(ActiveSession)
            case busy(activeSourceName: String?)
        }

        let role: Role
        lock.lock()
        if let existing = activeSession {
            if !normalizedKey.isEmpty && existing.sourceKey == normalizedKey && !existing.isAbandoned {
                role = .coalesced(existing)
            } else {
                let name = existing.sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
                role = .busy(activeSourceName: name.isEmpty ? nil : name)
            }
        } else {
            let session = ActiveSession(sourceKey: normalizedKey, sourceName: request.sourceName, url: request.url)
            activeSession = session
            role = .leader(session)
        }
        lock.unlock()

        switch role {
        case .busy(let activeSourceName):
            return .busyWithOtherSource(activeSourceName: activeSourceName)

        case .coalesced(let session):
            switch session.wait(timeout: timeout, isCancelled: isCancelled) {
            case .finished(let outcome, let blocked):
                return blocked ? .busyWithOtherSource(activeSourceName: nil) : .coalesced(outcome, leaderURL: session.url)
            case .abandoned, .cancelled:
                return .cancelled
            case .timedOut:
                return .timedOut
            }

        case .leader(let session):
            // 仅在弹窗任务真正结束（含退场动画）后由 defer 释放 activeSession，避免新窗口撞上退场过程。
            let presentTask = Task { @MainActor [weak self] in
                var outcome: SourceBrowserVerificationOutcome = .cancelled
                var blocked = false
                defer { self?.finishSession(session, outcome: outcome, blockedByForegroundAuth: blocked) }

                guard !Task.isCancelled else { return }
                guard canPresentForeground() else {
                    blocked = true
                    return
                }
                outcome = await present(request)
            }

            switch session.wait(timeout: timeout, isCancelled: isCancelled) {
            case .finished(let outcome, let blocked):
                return blocked ? .busyWithOtherSource(activeSourceName: nil) : .completed(outcome)
            case .abandoned, .cancelled:
                session.markAbandoned()
                presentTask.cancel()
                return .cancelled
            case .timedOut:
                session.markAbandoned()
                presentTask.cancel()
                return .timedOut
            }
        }
    }

    private func finishSession(
        _ session: ActiveSession,
        outcome: SourceBrowserVerificationOutcome,
        blockedByForegroundAuth: Bool
    ) {
        lock.lock()
        if activeSession?.id == session.id {
            activeSession = nil
        }
        lock.unlock()
        session.complete(outcome: outcome, blockedByForegroundAuth: blockedByForegroundAuth)
    }
}
