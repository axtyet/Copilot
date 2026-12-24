import Foundation

/// One ordered parse per source/rules/book. Prefix consumers never restart the
/// parser, and a slow consumer retains only the latest prefix, not an event log.
actor ReaderCatalogSessionStore {
    typealias Output = ([ChapterItem], SourceRunReport)
    typealias Publish = @Sendable ([ChapterItem]) async -> Void
    typealias Operation = (@escaping Publish) async throws -> Output

    struct Target: Sendable {
        let chapterURL: String?
        var chapterIndex: Int? = nil
        var followingCount = 1

        func isReady(in chapters: [ChapterItem]) -> Bool {
            let readable = chapters.filter { !$0.isVolume && !ChapterListPlausibility.isNavigationTitle($0.title) }
            let index: Int?
            if let chapterURL, !chapterURL.isEmpty {
                index = readable.firstIndex { normalizedChapterURLMatchText($0.url) == normalizedChapterURLMatchText(chapterURL) }
            } else if let chapterIndex {
                index = readable.firstIndex { $0.index >= chapterIndex }
            } else { index = readable.isEmpty ? nil : 0 }
            guard let index else { return false }
            return readable.count - index - 1 >= followingCount
        }
    }

    private struct Waiter {
        let target: Target?
        let continuation: CheckedContinuation<Output, Error>
    }
    private struct Entry {
        let generation: UUID
        var task: Task<Void, Never>?
        var priority: TaskPriority = .medium
        var prefix: [ChapterItem] = []
        var deliveredPrefix = false
        var waiters: [UUID: Waiter] = [:]
    }
    private var entries: [String: Entry] = [:]
    private var failures: [String: (error: Error, date: Date)] = [:]
    private let failureTTL: TimeInterval

    /// `failureTTL` 内对同一 key 的失败直接复用，避免失败目录被预取/后台同步反复重试。
    init(failureTTL: TimeInterval = 0) {
        self.failureTTL = failureTTL
    }

    func value(for key: String, target: Target? = nil, operation: @escaping Operation) async throws -> Output {
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let failure = failures[key], Date().timeIntervalSince(failure.date) < failureTTL {
                    continuation.resume(throwing: failure.error)
                    return
                }
                failures[key] = nil
                if var entry = entries[key] {
                    if let target, target.isReady(in: entry.prefix) {
                        entry.deliveredPrefix = true
                        entries[key] = entry
                        continuation.resume(returning: prefixOutput(entry.prefix))
                    } else {
                        entry.waiters[waiterID] = Waiter(target: target, continuation: continuation)
                        // 共享任务沿用第一个调用者的优先级；前台读者加入后台预取的会话时需要显式升级。
                        let priority = Task.currentPriority
                        if priority > entry.priority, let shared = entry.task {
                            entry.priority = priority
                            Task(priority: priority) { await shared.value }
                        }
                        entries[key] = entry
                    }
                    return
                }
                let generation = UUID()
                entries[key] = Entry(generation: generation, priority: Task.currentPriority,
                                     waiters: [waiterID: Waiter(target: target, continuation: continuation)])
                let task = Task(priority: Task.currentPriority) {
                    let result: Result<Output, Error>
                    do {
                        result = .success(try await operation { prefix in
                            await self.publish(prefix, key: key, generation: generation)
                        })
                    } catch { result = .failure(error) }
                    await self.finish(result, key: key, generation: generation)
                }
                entries[key]?.task = task
            }
        } onCancel: {
            Task { await self.cancel(key: key, waiterID: waiterID) }
        }
    }

    /// 只终止没有任何等待者的会话（已交付前缀后无人接收的后台解析）。
    /// 仍有等待者的会话属于其他调用方（详情页、换源等），不能被后台暂停连带取消。
    func cancelOrphans() {
        for (key, entry) in entries where entry.waiters.isEmpty {
            entries[key] = nil
            entry.task?.cancel()
        }
    }

    func cancelAll() {
        let active = entries.values
        entries.removeAll()
        for entry in active {
            entry.task?.cancel()
            for waiter in entry.waiters.values { waiter.continuation.resume(throwing: CancellationError()) }
        }
    }

    private func publish(_ prefix: [ChapterItem], key: String, generation: UUID) {
        guard var entry = entries[key], entry.generation == generation else { return }
        entry.prefix = prefix
        let ready = entry.waiters.filter { $0.value.target?.isReady(in: prefix) == true }
        if !ready.isEmpty { entry.deliveredPrefix = true }
        for (id, _) in ready { entry.waiters[id] = nil }
        entries[key] = entry
        for waiter in ready.values { waiter.continuation.resume(returning: prefixOutput(prefix)) }
    }

    private func prefixOutput(_ prefix: [ChapterItem]) -> Output {
        (prefix, SourceRunReport(sourceID: prefix.first?.sourceID ?? "", sourceName: "",
            actionID: "chapterList", success: true, runtimeEngine: "catalog-session", requestURL: nil,
            message: "partial=opening-prefix", elapsedMs: 0))
    }

    private func finish(_ result: Result<Output, Error>, key: String, generation: UUID) {
        guard let entry = entries[key], entry.generation == generation else { return }
        entries[key] = nil
        if failureTTL > 0, case .failure(let error) = result, !(error is CancellationError) {
            failures = failures.filter { Date().timeIntervalSince($0.value.date) < failureTTL }
            failures[key] = (error, Date())
        }
        for waiter in entry.waiters.values { waiter.continuation.resume(with: result) }
    }

    private func cancel(key: String, waiterID: UUID) {
        guard var entry = entries[key], let waiter = entry.waiters.removeValue(forKey: waiterID) else { return }
        if entry.waiters.isEmpty, !entry.deliveredPrefix {
            entries[key] = nil
            entry.task?.cancel()
        } else { entries[key] = entry }
        waiter.continuation.resume(throwing: CancellationError())
    }
}
