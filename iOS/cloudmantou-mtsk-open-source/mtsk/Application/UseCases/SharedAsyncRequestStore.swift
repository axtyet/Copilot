import Foundation

/// Coalesces requests while each caller retains its own cancellation boundary.
/// The underlying download stops only when its last subscriber leaves.
final class SharedAsyncRequestStore<Value>: @unchecked Sendable {
    private struct Entry {
        let token: UUID
        let task: Task<Void, Never>
        var priority: TaskPriority
        var waiters: [UUID: CheckedContinuation<Value, Error>]
    }
    private struct Failure {
        let error: Error
        let date: Date
    }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var failures: [String: Failure] = [:]
    private let failureTTL: TimeInterval

    init(failureTTL: TimeInterval = 0) {
        self.failureTTL = failureTTL
    }

    func subscriberCount(for key: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]?.waiters.count ?? 0
    }

    func value(for key: String, operation: @escaping () async throws -> Value) async throws -> Value {
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let failure = failures[key], Date().timeIntervalSince(failure.date) < failureTTL {
                    lock.unlock()
                    continuation.resume(throwing: failure.error)
                    return
                }
                failures[key] = nil
                if var entry = entries[key] {
                    entry.waiters[waiterID] = continuation
                    // 共享任务沿用第一个调用者的优先级；前台读者加入后台预取时需要显式升级。
                    let priority = Task.currentPriority
                    if priority > entry.priority {
                        entry.priority = priority
                        let shared = entry.task
                        Task(priority: priority) { await shared.value }
                    }
                    entries[key] = entry
                } else {
                    let token = UUID()
                    let priority = Task.currentPriority
                    let task = Task(priority: priority) {
                        let result: Result<Value, Error>
                        do { result = .success(try await operation()) }
                        catch { result = .failure(error) }
                        self.finish(key: key, token: token, result: result)
                    }
                    entries[key] = Entry(token: token, task: task, priority: priority, waiters: [waiterID: continuation])
                }
                lock.unlock()
            }
        } onCancel: {
            self.cancel(key: key, waiterID: waiterID)
        }
    }

    private func cancel(key: String, waiterID: UUID) {
        lock.lock()
        guard var entry = entries[key], let continuation = entry.waiters.removeValue(forKey: waiterID) else {
            lock.unlock()
            return
        }
        let stopsDownload = entry.waiters.isEmpty
        if stopsDownload { entries[key] = nil }
        else { entries[key] = entry }
        lock.unlock()
        if stopsDownload { entry.task.cancel() }
        continuation.resume(throwing: CancellationError())
    }

    private func finish(key: String, token: UUID, result: Result<Value, Error>) {
        lock.lock()
        guard let entry = entries[key], entry.token == token else {
            lock.unlock()
            return
        }
        entries[key] = nil
        if case .failure(let error) = result, !(error is CancellationError), failureTTL > 0 {
            failures = failures.filter { Date().timeIntervalSince($0.value.date) < failureTTL }
            failures[key] = Failure(error: error, date: Date())
        }
        lock.unlock()
        for continuation in entry.waiters.values { continuation.resume(with: result) }
    }
}
