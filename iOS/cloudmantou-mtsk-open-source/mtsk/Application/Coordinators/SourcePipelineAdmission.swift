//
//  SourcePipelineAdmission.swift
//  mtsk
//
//  传统（声明式）书源管线的准入闸门。
//
//  为什么需要：规则阶段的 JS 走 `JSRuntime.evaluateSync`，它没有期限、就在调用线程上跑，
//  脚本内部还能继续同步阻塞（验证码 120s、WebView 桥 60s、低层 HTTP 60s…）。这些调用来自
//  Swift 并发的任务，占的是协作线程池的线程，而池宽约等于 CPU 核心数。并发搜索一多，池子被占满，
//  连负责「超时」的计时器任务都排不上队，表现就是搜索/换源一起卡死。
//  同一机制在 `LegadoHTTPTransport` 的分片等待注释里已经记录过一次，那次只修了其中一条路径。
//
//  这里只做一件事：**同时进行的同步书源阶段不超过 `limit` 个**，给协作线程池留下余量，
//  让超时计时器、UI 续体和其他功能还能拿到线程。JS 源（mainJs）不走这里——它们在
//  `JSSourceExecution` 的专用队列上执行，本来就不占协作池。
//
//  顺带记录在飞任务与长时持有者，卡顿复现时能直接点名是哪个书源的哪个阶段。
//
//  **等网络时不占名额**（`yieldingPermit`）：闸门要防的是「同步占着线程」，而一次搜索绝大部分时间在
//  `await` 网络，那段时间不占任何线程。原来整个阶段都持有名额，6 核 iPhone 上（上限 4）同时只有
//  4 个源在搜，死源每个还要白占 20 秒。`ResponseLoader.load` 现在在等网络期间把名额让出去，
//  网络回来后插到队首拿回，再继续同步解析。脚本里的同步请求（`performSync`）真的占着线程，不让。
//

import Foundation

final class SourcePipelineAdmission: @unchecked Sendable {
    struct Snapshot: Equatable {
        let inFlight: Int
        let waiting: Int
        let limit: Int
        /// 当前持有时间最长的阶段，用来点名卡住的书源。
        let longestHold: TimeInterval?
        let longestHolder: String?
    }

    /// 留给协作线程池的余量：超时计时器、UI 续体和其他功能至少还能用上这么多线程。
    static let reservedThreads = 2
    /// 持有超过这个时长就记一条日志——正常阶段是毫秒级，长的那个就是嫌疑源。
    static let slowHoldThreshold: TimeInterval = 8

    static let shared = SourcePipelineAdmission()

    /// 当前任务持有的名额（`withPermit` 里设置）。子任务会继承它，所以令牌要能应付并发让出。
    @TaskLocal static var currentPermit: PermitToken?

    let limit: Int
    private let lock = NSLock()
    private var holders: [UInt64: Holder] = [:]
    private var waiters: [Waiter] = []
    private var nextID: UInt64 = 0
    private var logSink: (@Sendable (String) -> Void)?

    init(limit: Int? = nil) {
        if let limit {
            self.limit = max(1, limit)
        } else {
            let cores = ProcessInfo.processInfo.activeProcessorCount
            self.limit = max(2, cores - Self.reservedThreads)
        }
    }

    /// 诊断日志出口（容器注入）。只写阶段、书源别名与耗时，不写请求内容。
    func setLogSink(_ sink: (@Sendable (String) -> Void)?) {
        lock.lock()
        logSink = sink
        lock.unlock()
    }

    func snapshot(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        // 开始时间最早的那个就是持有最久的。
        let longest = holders.values.min { $0.start < $1.start }
        return Snapshot(
            inFlight: holders.count,
            waiting: waiters.count,
            limit: limit,
            longestHold: longest.map { now - $0.start },
            longestHolder: longest.map { "\($0.alias)/\($0.stage)" }
        )
    }

    /// 取到名额后执行 `body`；名额在 `body` 结束（正常、抛错或取消）后一定归还。
    func withPermit<T>(
        alias: String,
        stage: String,
        _ body: () async throws -> T
    ) async throws -> T {
        let id = try await acquire(alias: alias, stage: stage)
        let token = PermitToken(admission: self, alias: alias, stage: stage, id: id)
        defer {
            if let held = token.close() { release(held) }
        }
        // iOS 16.0–16.3 的 Swift Concurrency runtime 在 TaskLocal.withValue 的 pushValue 上
        // 空指针崩溃（真机 iOS 16.1.1 与 16.5.1 均复现：EXC_BAD_ACCESS 0xfffffffffffffff8），iOS 17 起安全。
        // 老系统跳过 TaskLocal：名额归还走上面的 defer，不依赖它，只是 yieldingPermit
        // 读不到令牌、等待期间不再让出名额（限流仍生效，仅吞吐调度降级）。
        if #available(iOS 17.0, *) {
            return try await Self.$currentPermit.withValue(token) {
                try await body()
            }
        } else {
            return try await body()
        }
    }

    /// 在 `body`（等网络）期间把当前任务的名额让出去，结束后插到队首拿回。
    /// 当前任务没有名额时原样执行。拿回名额时任务已被取消，会抛 `CancellationError`。
    static func yieldingPermit<T>(_ body: () async throws -> T) async throws -> T {
        guard let token = currentPermit else { return try await body() }
        let admission = token.admission
        if let released = token.beginYield() {
            admission.release(released)
        }
        let result: Result<T, Error>
        do {
            result = .success(try await body())
        } catch {
            result = .failure(error)
        }
        if token.endYield() {
            let id: UInt64
            do {
                id = try await admission.acquire(alias: token.alias, stage: token.stage, atFront: true)
            } catch {
                token.reacquireFailed()
                throw error
            }
            if let surplus = token.install(id) {
                admission.release(surplus)
            }
        }
        return try result.get()
    }

    /// 一次 `withPermit` 的名额。并发子任务可能同时让出：第一个让出时归还，最后一个回来时拿回。
    final class PermitToken: @unchecked Sendable {
        fileprivate let admission: SourcePipelineAdmission
        fileprivate let alias: String
        fileprivate let stage: String
        private let lock = NSLock()
        private var id: UInt64?
        private var yieldDepth = 0
        private var reacquiring = false
        /// `withPermit` 已结束。之后才发请求的非结构化任务不能再拿名额，否则就永远不还了。
        private var closed = false

        fileprivate init(admission: SourcePipelineAdmission, alias: String, stage: String, id: UInt64) {
            self.admission = admission
            self.alias = alias
            self.stage = stage
            self.id = id
        }

        /// 返回要归还的名额（只有第一个让出者拿得到）。
        fileprivate func beginYield() -> UInt64? {
            lock.lock()
            defer { lock.unlock() }
            yieldDepth += 1
            guard yieldDepth == 1 else { return nil }
            let held = id
            id = nil
            return held
        }

        /// 返回 true 表示调用方要去拿回名额。
        fileprivate func endYield() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            yieldDepth -= 1
            guard yieldDepth == 0, id == nil, !reacquiring, !closed else { return false }
            reacquiring = true
            return true
        }

        /// 装上拿回的名额。拿回期间又有人让出、或作用域已结束时，返回它让调用方立即归还。
        fileprivate func install(_ newID: UInt64) -> UInt64? {
            lock.lock()
            defer { lock.unlock() }
            reacquiring = false
            if closed || yieldDepth > 0 { return newID }
            id = newID
            return nil
        }

        fileprivate func reacquireFailed() {
            lock.lock()
            reacquiring = false
            lock.unlock()
        }

        /// `withPermit` 结束：返回仍持有的名额。
        fileprivate func close() -> UInt64? {
            lock.lock()
            defer { lock.unlock() }
            closed = true
            let held = id
            id = nil
            return held
        }
    }

    // MARK: - 内部

    private struct Holder {
        let alias: String
        let stage: String
        let start: TimeInterval
    }

    /// 等待者：取消与放行谁先到谁说了算，续体只恢复一次。
    ///
    /// 放行可能早于续体安装：`acquire` 把等待者放进队列、解锁之后，到 `withCheckedThrowingContinuation`
    /// 安装续体之前，别的任务 `release` 就可能放行它。这时名额已经记进持有表，安装时必须当作放行
    /// 立即恢复；以前只有一个 `settled` 标记，放行和取消分不清，会被当成取消抛 `CancellationError`，
    /// 持有表里那条记录永远没人删——名额泄漏，闸门一点点变窄，最后所有搜索都在排队。
    /// internal 只为测试能确定性地复现这个次序。
    final class Waiter: @unchecked Sendable {
        private enum State {
            case pending
            case granted
            case cancelled
        }

        let id: UInt64
        let alias: String
        let stage: String
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Error>?
        private var state = State.pending

        init(id: UInt64, alias: String, stage: String) {
            self.id = id
            self.alias = alias
            self.stage = stage
        }

        /// 返回 false 表示它已经被取消，调用方要把它从队列里移除。
        func install(_ continuation: CheckedContinuation<Void, Error>) -> Bool {
            lock.lock()
            switch state {
            case .pending:
                self.continuation = continuation
                lock.unlock()
                return true
            case .granted:
                lock.unlock()
                continuation.resume()
                return true
            case .cancelled:
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return false
            }
        }

        /// 放行。返回 false 表示它已经被取消，名额要留给下一个。
        func grant() -> Bool {
            lock.lock()
            guard state == .pending else {
                lock.unlock()
                return false
            }
            state = .granted
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume()
            return true
        }

        /// 已经放行就什么都不做：名额归它，`acquire` 正常返回，由 `withPermit` 的 defer 归还。
        func cancel() {
            lock.lock()
            guard state == .pending else {
                lock.unlock()
                return
            }
            state = .cancelled
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(throwing: CancellationError())
        }
    }

    /// `atFront`：网络回来、拿回名额的任务排到队首——它手上的活已经做了一半，先让它做完。
    private func acquire(alias: String, stage: String, atFront: Bool = false) async throws -> UInt64 {
        try Task.checkCancellation()
        let now = ProcessInfo.processInfo.systemUptime

        lock.lock()
        nextID &+= 1
        let id = nextID
        if holders.count < limit {
            holders[id] = Holder(alias: alias, stage: stage, start: now)
            lock.unlock()
            return id
        }
        let waiter = Waiter(id: id, alias: alias, stage: stage)
        if atFront {
            waiters.insert(waiter, at: 0)
        } else {
            waiters.append(waiter)
        }
        lock.unlock()

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if !waiter.install(continuation) {
                    removeWaiter(id: id)
                }
            }
        } onCancel: {
            waiter.cancel()
            removeWaiter(id: id)
        }

        // 放行时名额已经记在持有表里（见 release），这里只补上开始时间。
        lock.lock()
        holders[id] = Holder(alias: alias, stage: stage, start: ProcessInfo.processInfo.systemUptime)
        lock.unlock()
        return id
    }

    private func removeWaiter(id: UInt64) {
        lock.lock()
        waiters.removeAll { $0.id == id }
        lock.unlock()
    }

    private func release(_ id: UInt64) {
        let now = ProcessInfo.processInfo.systemUptime
        var slowReport: String?

        lock.lock()
        if let holder = holders.removeValue(forKey: id) {
            let held = now - holder.start
            if held >= Self.slowHoldThreshold {
                slowReport = "source pipeline held \(String(format: "%.1f", held))s by \(holder.alias)/\(holder.stage) (inFlight=\(holders.count + 1)/\(limit), waiting=\(waiters.count))"
            }
        }
        while let next = waiters.first {
            waiters.removeFirst()
            // 先占住名额再放行：被放行的任务醒来时表里已经有它，不会被别人抢走。
            holders[next.id] = Holder(alias: next.alias, stage: next.stage, start: now)
            if next.grant() { break }
            holders[next.id] = nil
        }
        let sink = logSink
        lock.unlock()

        if let slowReport, let sink {
            sink(slowReport)
        }
    }
}
