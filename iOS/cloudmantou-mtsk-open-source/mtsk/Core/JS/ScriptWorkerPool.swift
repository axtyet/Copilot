//
//  ScriptWorkerPool.swift
//  mtsk
//
//  协议无关的大栈（2 MB）脚本工作线程池与取消/续体复用原语：
//  - 脱离 Swift Concurrency 协作线程池，避免同步 JS 与 60–120s 桥接阻塞拖垮异步调度；
//  - 统一 `ScriptExecutionCancellation`、`ScriptAsyncCompletion` 与分片信号量等待，
//    供 Legado、XBS、JS 源共同复用（零业务依赖，仅 Foundation）。
//

import Foundation

struct ScriptWorkerPoolTimeoutError: Error, LocalizedError, Equatable {
    let seconds: TimeInterval
    var errorDescription: String? { "脚本执行超时（\(seconds)s）" }
}

/// 线程安全取消令牌：兼用于 Swift Task 与同步工作线程间的取消广播。
final class ScriptExecutionCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var observers: [UUID: @Sendable () -> Void] = [:]

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        cancelled = true
        let pending = Array(observers.values)
        observers.removeAll()
        lock.unlock()
        for observer in pending { observer() }
    }

    @discardableResult
    func addObserver(_ observer: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        if cancelled {
            lock.unlock()
            observer()
            return id
        }
        observers[id] = observer
        lock.unlock()
        return id
    }

    func removeObserver(_ id: UUID) {
        lock.lock()
        observers.removeValue(forKey: id)
        lock.unlock()
    }

    func checkCancellation() throws {
        if isCancelled { throw CancellationError() }
    }
}

/// 单次恢复的 async 续体包装：取消/超时先于 install 到达也能保留结果，并自动清理超时定时器。
final class ScriptAsyncCompletion<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var outcome: Result<T, Error>?
    private var finished = false
    private var timeoutWorkItem: DispatchWorkItem?

    init(_ continuation: CheckedContinuation<T, Error>? = nil) {
        self.continuation = continuation
    }

    func install(_ continuation: CheckedContinuation<T, Error>) {
        lock.lock()
        if let outcome {
            self.outcome = nil
            lock.unlock()
            continuation.resume(with: outcome)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func setTimeoutWorkItem(_ workItem: DispatchWorkItem) {
        lock.lock()
        let done = finished
        if !done { timeoutWorkItem = workItem }
        lock.unlock()
        if done { workItem.cancel() }
    }

    @discardableResult
    func finish(_ result: Result<T, Error>) -> Bool {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return false
        }
        finished = true
        let timeout = timeoutWorkItem
        timeoutWorkItem = nil
        if let continuation {
            self.continuation = nil
            lock.unlock()
            timeout?.cancel()
            continuation.resume(with: result)
        } else {
            outcome = result
            lock.unlock()
            timeout?.cancel()
        }
        return true
    }
}

enum ScriptSemaphoreWaitResult: Equatable {
    case signaled
    case cancelled
    case timedOut
}

final class ScriptWorkerPool: @unchecked Sendable {
    static let shared = ScriptWorkerPool()
    static let defaultStackSize = 2 * 1024 * 1024

    private static let cancellationThreadKey = "mtsk.scriptWorkerPool.cancellation"
    private static let workerFlagThreadKey = "mtsk.scriptWorkerPool.isWorker"

    private struct WorkItem {
        let cancellation: ScriptExecutionCancellation?
        let execute: () -> Void
    }

    private let condition = NSCondition()
    private var queue: [WorkItem] = []
    private var workerCount = 0
    private var idleWorkerCount = 0
    private var nextWorkerID = 1

    let maxWorkers: Int
    let stackSize: Int
    private let idleTimeout: TimeInterval

    init(
        maxWorkers: Int? = nil,
        stackSize: Int = ScriptWorkerPool.defaultStackSize,
        idleTimeout: TimeInterval = 30.0
    ) {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        self.maxWorkers = max(1, maxWorkers ?? max(8, min(cores * 2, 16)))
        self.stackSize = max(512 * 1024, ((stackSize + 4095) / 4096) * 4096)
        self.idleTimeout = max(0.5, idleTimeout)
    }

    // MARK: - Thread-local cancellation & sliced wait

    static var isOnWorkerThread: Bool {
        (Thread.current.threadDictionary[workerFlagThreadKey] as? Bool) == true
    }

    static var currentCancellation: ScriptExecutionCancellation? {
        Thread.current.threadDictionary[cancellationThreadKey] as? ScriptExecutionCancellation
    }

    static var isCurrentExecutionCancelled: Bool {
        Task.isCancelled || (currentCancellation?.isCancelled == true)
    }

    static func checkCurrentCancellation() throws {
        if isCurrentExecutionCancelled { throw CancellationError() }
    }

    @discardableResult
    static func addCurrentCancellationObserver(_ observer: @escaping @Sendable () -> Void) -> UUID? {
        currentCancellation?.addObserver(observer)
    }

    static func removeCurrentCancellationObserver(_ id: UUID?) {
        guard let id else { return }
        currentCancellation?.removeObserver(id)
    }

    /// 供同步桥接复用的分片等待：支持线程局部取消立即唤醒与外层截止时间检测，保证 `onAbort` 至多触发一次。
    static func wait(
        semaphore: DispatchSemaphore,
        until deadline: DispatchTime,
        slice: DispatchTimeInterval = .milliseconds(200),
        isExpired: () -> Bool = { false },
        onAbort: (@Sendable () -> Void)? = nil
    ) -> ScriptSemaphoreWaitResult {
        final class AbortOnce: @unchecked Sendable {
            private let lock = NSLock()
            private var action: (@Sendable () -> Void)?
            init(_ action: (@Sendable () -> Void)?) { self.action = action }
            func fire() {
                lock.lock()
                let fn = action
                action = nil
                lock.unlock()
                fn?()
            }
        }
        let abortOnce = AbortOnce(onAbort)

        if isCurrentExecutionCancelled || isExpired() {
            abortOnce.fire()
            return .cancelled
        }
        let observerID = addCurrentCancellationObserver {
            abortOnce.fire()
            semaphore.signal()
        }
        defer { removeCurrentCancellationObserver(observerID) }

        while true {
            if semaphore.wait(timeout: min(DispatchTime.now() + slice, deadline)) == .success {
                if isCurrentExecutionCancelled || isExpired() {
                    abortOnce.fire()
                    return .cancelled
                }
                return .signaled
            }
            if isCurrentExecutionCancelled || isExpired() {
                abortOnce.fire()
                return .cancelled
            }
            if DispatchTime.now() >= deadline {
                abortOnce.fire()
                return .timedOut
            }
        }
    }

    // MARK: - Execution

    func submit(
        _ work: @escaping () -> Void,
        cancellation: ScriptExecutionCancellation? = nil
    ) {
        var threadToStart: Thread?
        condition.lock()
        queue.append(WorkItem(cancellation: cancellation, execute: work))
        // 用 `queue.count > idleWorkerCount` 避免空闲线程尚未醒来时连续入队漏起新线程。
        if queue.count > idleWorkerCount && workerCount < maxWorkers {
            workerCount += 1
            let workerID = nextWorkerID
            nextWorkerID += 1
            let thread = Thread { [weak self] in self?.workerLoop() }
            thread.name = "mtsk.script.worker.\(workerID)"
            thread.qualityOfService = .userInitiated
            thread.stackSize = stackSize
            threadToStart = thread
        }
        condition.signal()
        condition.unlock()
        threadToStart?.start()
    }

    func run<T>(
        timeout: TimeInterval? = nil,
        makeTimeoutError: ((TimeInterval) -> Error)? = nil,
        work: @escaping () throws -> T
    ) async throws -> T {
        let cancellation = ScriptExecutionCancellation()
        let completion = ScriptAsyncCompletion<T>()
        let sanitizedTimeout: TimeInterval? = timeout.map {
            $0.isFinite ? min(max($0, 0.1), 3600) : 3.0
        }

        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                completion.install(continuation)

                if let seconds = sanitizedTimeout {
                    let timeoutWorkItem = DispatchWorkItem {
                        let error = makeTimeoutError?(seconds) ?? ScriptWorkerPoolTimeoutError(seconds: seconds)
                        if completion.finish(.failure(error)) { cancellation.cancel() }
                    }
                    completion.setTimeoutWorkItem(timeoutWorkItem)
                    DispatchQueue.global(qos: .userInitiated).asyncAfter(
                        deadline: .now() + .milliseconds(Int(seconds * 1000)),
                        execute: timeoutWorkItem
                    )
                }

                submit({
                    guard !cancellation.isCancelled else {
                        completion.finish(.failure(CancellationError()))
                        return
                    }
                    do {
                        let value = try work()
                        completion.finish(cancellation.isCancelled ? .failure(CancellationError()) : .success(value))
                    } catch {
                        completion.finish(.failure(error))
                    }
                }, cancellation: cancellation)
            }
        } onCancel: {
            cancellation.cancel()
            completion.finish(.failure(CancellationError()))
        }
    }

    private func workerLoop() {
        let dict = Thread.current.threadDictionary
        dict[Self.workerFlagThreadKey] = true
        defer {
            dict.removeObject(forKey: Self.workerFlagThreadKey)
            dict.removeObject(forKey: Self.cancellationThreadKey)
        }

        while true {
            condition.lock()
            if queue.isEmpty {
                let deadline = Date(timeIntervalSinceNow: idleTimeout)
                idleWorkerCount += 1
                while queue.isEmpty {
                    let signaled = condition.wait(until: deadline)
                    if !signaled && queue.isEmpty {
                        idleWorkerCount -= 1
                        workerCount -= 1
                        condition.unlock()
                        return
                    }
                }
                idleWorkerCount -= 1
            }
            let item = queue.removeFirst()
            condition.unlock()

            autoreleasepool {
                let previous = dict[Self.cancellationThreadKey]
                if let token = item.cancellation {
                    dict[Self.cancellationThreadKey] = token
                } else {
                    dict.removeObject(forKey: Self.cancellationThreadKey)
                }
                defer {
                    if let previous { dict[Self.cancellationThreadKey] = previous }
                    else { dict.removeObject(forKey: Self.cancellationThreadKey) }
                }
                item.execute()
            }
        }
    }
}
