import Foundation

/// One JSON-RPC session with the Core in this process.
final class CoreSession: @unchecked Sendable {
    private static let memoryLimit: UInt64 = 50 << 20
    private static let memoryMargin: UInt64 = 2 << 20
    /// Where the Core's own watchdog starts to hold MITM back.
    static let memoryArmed = memoryLimit - 2 * memoryMargin

    private let lock = NSLock()
    private var session: UInt64 = 0
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private var onEvent: (([String: Any]) -> Void)?
    private static let watched = ["state": true]

    func open() throws {
        var options = ConcordIosOptions(
            worker_threads: 0, memory_limit: Self.memoryLimit, memory_safety_margin: Self.memoryMargin)
        ScriptHost.install()
        guard concord_start(&options) == 0 else { throw CoreError("the core did not start") }
        let context = Unmanaged.passRetained(self).toOpaque()
        let opened = concord_open_callback({ context, data, len in
            guard let context, let data else { return false }
            Unmanaged<CoreSession>.fromOpaque(context).takeUnretainedValue()
                .receive(Data(bytes: data, count: len))
            return true
        }, context, { context in
            guard let context else { return }
            Unmanaged<CoreSession>.fromOpaque(context).takeRetainedValue().failAll()
        })
        guard opened != 0 else { throw CoreError("the core refused the session") }
        lock.withLock { session = opened }
    }

    func close() {
        let closing = lock.withLock { () -> UInt64 in
            defer { session = 0 }
            return session
        }
        if closing != 0 { concord_close(closing) }
        failAll()
    }

    /// With `once`, a stream ends as it has answered.
    @discardableResult
    func call(
        _ method: String, _ params: [String: Any] = [:], timeout: TimeInterval = 30, once: Bool = false
    ) async throws -> [String: Any] {
        let (id, target) = lock.withLock { () -> (Int, UInt64) in
            defer { nextID += 1 }
            return (nextID, session)
        }
        guard target != 0 else { throw CoreError("\(method): the session is closed") }
        let message = try JSONSerialization.data(
            withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        defer { if once { notify("$/cancel", ["id": id]) } }
        return try await withCheckedThrowingContinuation { continuation in
            lock.withLock { pending[id] = continuation }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.finish(id, .failure(CoreError("\(method): timed out after \(Int(timeout))s")))
            }
            let sent = message.withUnsafeBytes {
                concord_send(target, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
            }
            if sent == 0 { finish(id, .failure(CoreError("\(method): the session is gone"))) }
        }
    }

    func watchEvents(_ handler: @escaping ([String: Any]) -> Void) async throws {
        lock.withLock { onEvent = handler }
        try await call("events.watch", Self.watched)
    }

    private func receiveEvents(_ params: [String: Any]) {
        if params["resync"] as? Bool == true {
            Task { [weak self] in
                try await Task.sleep(nanoseconds: 1_000_000_000)
                try await self?.call("events.watch", Self.watched)
            }
            return
        }
        let handler = lock.withLock { onEvent }
        for event in params["data"] as? [[String: Any]] ?? [] { handler?(event) }
        guard let sub = params["sub"] else { return }
        // Not within the Core's own delivery.
        DispatchQueue.global().async { [weak self] in self?.notify("$/credit", ["sub": sub, "n": 1]) }
    }

    private func notify(_ method: String, _ params: [String: Any]) {
        let target = lock.withLock { session }
        guard target != 0, let message = try? JSONSerialization.data(
            withJSONObject: ["jsonrpc": "2.0", "method": method, "params": params]) else { return }
        _ = message.withUnsafeBytes {
            concord_send(target, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        }
    }

    private func receive(_ data: Data) {
        guard let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        if message["method"] as? String == "$/event" {
            return receiveEvents(message["params"] as? [String: Any] ?? [:])
        }
        guard let id = message["id"] as? Int else { return }
        if let error = message["error"] as? [String: Any] {
            let detail = (try? JSONSerialization.data(withJSONObject: error))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "unknown error"
            finish(id, .failure(CoreError(detail)))
        } else {
            finish(id, .success(message["result"] as? [String: Any] ?? [:]))
        }
    }

    private func finish(_ id: Int, _ result: Result<[String: Any], Error>) {
        lock.withLock { pending.removeValue(forKey: id) }?.resume(with: result)
    }

    private func failAll() {
        let waiting = lock.withLock { () -> [CheckedContinuation<[String: Any], Error>] in
            defer { pending.removeAll() }
            return Array(pending.values)
        }
        for continuation in waiting { continuation.resume(throwing: CoreError("the session ended")) }
    }
}
