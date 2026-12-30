//
//  LoginUIVoiceSelectionCoordinator.swift
//  mtsk
//
//  语音包 loginUi 音色切换的进程级串行队列：同一语音包同时只执行一个切换动作，
//  快速连续选择按顺序执行（最后一次选择生效）；不同语音包互不阻塞。
//

import Foundation

final class LoginUIVoiceSelectionCoordinator: @unchecked Sendable {
    static let shared = LoginUIVoiceSelectionCoordinator()

    private let lock = NSLock()
    private var tails: [UUID: Task<Void, Error>] = [:]
#if DEBUG
    private var debugEnqueuedCounts: [UUID: Int] = [:]
#endif

    /// 把一次音色切换追加到指定语音包的串行队列末尾。
    /// 前一个切换失败不会阻断后一个；返回的 Task 可 await 结果或取消等待。
    @discardableResult
    func enqueue(
        profileID: UUID,
        operation: @escaping @Sendable () async throws -> Void
    ) -> Task<Void, Error> {
        lock.lock()
        let previous = tails[profileID]
        let task = Task {
            _ = await previous?.result
            try Task.checkCancellation()
            try await operation()
        }
        tails[profileID] = task
#if DEBUG
        debugEnqueuedCounts[profileID, default: 0] += 1
#endif
        lock.unlock()
        return task
    }

    /// 等待指定语音包当前排队的切换全部收尾。
    func waitForIdle(profileID: UUID) async {
        let tail = lock.withLock { tails[profileID] }
        _ = await tail?.result
    }

#if DEBUG
    /// 测试用：指定语音包累计登记入队的次数（含已完成任务），用于确认选择确实已提交。
    func debugEnqueuedCount(profileID: UUID) -> Int {
        lock.withLock { debugEnqueuedCounts[profileID] ?? 0 }
    }
#endif

    /// 是否应该把这次点击追加进串行队列。
    /// 存在在途选择时不能用“持久化值已经等于目标”去重：A→B→A 中 B 尚未完成时
    /// 持久化仍是 A，直接返回会把最后一次 A 丢掉，B 完成后反而覆盖成 B。
    nonisolated static func shouldEnqueue(target: String, persisted: String?, hasInFlight: Bool) -> Bool {
        if hasInFlight { return true }
        return persisted != target
    }
}
