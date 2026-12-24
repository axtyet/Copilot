//
//  SourceLock.swift
//  mtsk
//
//  Android `SourceLock`（legado@592a0a2d）的 iOS 移植，
//  提供书源级 singleFlight（请求与任务合并）、lock（排他互斥）与 tick（自增轮询计数）。
//

import Foundation
import Darwin

enum SourceLockError: LocalizedError, Equatable {
    case invalidName(String)
    case missingSource(String)
    case timeout(String)
    case invalidWait(String)

    var errorDescription: String? {
        switch self {
        case .invalidName(let msg),
             .missingSource(let msg),
             .timeout(let msg),
             .invalidWait(let msg):
            return msg
        }
    }
}

enum SourceLock {

    static let maxWaitMs: Double = 300_000
    static let defaultWaitMs: Double = 15_000
    private static let maxCounters: Int = 4096

    private class LockEntry {
        let lock = NSRecursiveLock()
        var users: Int = 0
        var ownerThread: pthread_t?
    }

    private final class FlightEntry: LockEntry {
        var epoch: Int64 = 0
    }

    /// A reference-counted table with its own short-lived lock. The tables used to be bare
    /// `static var` dictionaries passed as `inout` into `withEntry`, which keeps the exclusive
    /// access to the global alive for the whole `action`. A same-thread re-entrant call (the
    /// documented behaviour of both `lock` and `singleFlight`) then began a second modify access
    /// to the same global, which Swift's exclusivity enforcement traps on. Entries are now only
    /// touched inside `acquire`/`release`.
    private final class EntryTable<T: LockEntry> {
        private var entries: [String: T] = [:]
        private let tableLock = NSLock()

        func acquire(_ key: String, create: () -> T) -> T {
            tableLock.lock()
            defer { tableLock.unlock() }
            let entry: T
            if let existing = entries[key] {
                entry = existing
            } else {
                entry = create()
                entries[key] = entry
            }
            entry.users += 1
            return entry
        }

        func release(_ key: String, _ entry: T) {
            tableLock.lock()
            defer { tableLock.unlock() }
            entry.users -= 1
            if entry.users <= 0 {
                entries.removeValue(forKey: key)
            }
        }
    }

    private static let flights = EntryTable<FlightEntry>()
    private static let locks = EntryTable<LockEntry>()

    // MARK: - Single Flight

    /// 同一 key 的并发调用合并为一次执行；后续等待者复用完成状态，跳过重复执行；
    /// 任务失败时不推进 epoch，允许重试；同一线程重入直接返回。
    static func singleFlight(key: String, waitMs: Double = defaultWaitMs, action: () throws -> Void) throws {
        try validateWait(waitMs)
        try withEntry(table: flights, key: key, create: { FlightEntry() }) { flight in
            if let owner = flight.ownerThread, pthread_equal(owner, pthread_self()) != 0 {
                return
            }
            let entryEpoch = flight.epoch
            let deadline = Date().addingTimeInterval(waitMs / 1000.0)
            guard flight.lock.lock(before: deadline) else {
                throw SourceLockError.timeout("singleFlight 等待超时: \(key) (\(Int(waitMs))ms)")
            }
            flight.ownerThread = pthread_self()
            defer {
                flight.ownerThread = nil
                flight.lock.unlock()
            }
            if flight.epoch != entryEpoch {
                return
            }
            try action()
            flight.epoch += 1
        }
    }

    // MARK: - Lock

    /// 同一 key 严格串行执行；支持同一线程递归重入；超出 waitMs 抛出超时错误。
    static func lock(key: String, waitMs: Double = defaultWaitMs, action: () throws -> Void) throws {
        try validateWait(waitMs)
        try withEntry(table: locks, key: key, create: { LockEntry() }) { entry in
            let deadline = Date().addingTimeInterval(waitMs / 1000.0)
            guard entry.lock.lock(before: deadline) else {
                throw SourceLockError.timeout("lock 等待超时: \(key) (\(Int(waitMs))ms)")
            }
            entry.ownerThread = pthread_self()
            defer {
                entry.ownerThread = nil
                entry.lock.unlock()
            }
            try action()
        }
    }

    // MARK: - Reference Counted Lifecycle

    private static func withEntry<T: LockEntry>(
        table: EntryTable<T>,
        key: String,
        create: () -> T,
        action: (T) throws -> Void
    ) rethrows {
        let entry = table.acquire(key, create: create)
        defer { table.release(key, entry) }
        try action(entry)
    }

    // MARK: - Tick Counter

    private static let counterLock = NSLock()
    private static let counters = LRUCache<String, Int>(capacity: maxCounters)

    /// 返回当前计数器的值并自增（起始为 0）；达到 Int32.max 后重置为 0；
    /// 全局保留最近使用的 4096 个 key。
    static func tick(key: String) -> Int {
        counterLock.lock()
        defer { counterLock.unlock() }
        let current = counters.get(key) ?? 0
        let next = (current == Int(Int32.max)) ? 0 : current + 1
        counters.set(key, value: next)
        return current
    }

    // MARK: - Validation

    private static func validateWait(_ waitMs: Double) throws {
        guard waitMs.isFinite, waitMs >= 0, waitMs <= maxWaitMs else {
            throw SourceLockError.invalidWait("timeoutMs 必须在 0..\(Int(maxWaitMs)) 之间")
        }
    }

    // MARK: - LRU Cache

    private final class LRUCache<Key: Hashable, Value> {
        private final class Node {
            let key: Key
            var value: Value
            var prev: Node?
            var next: Node?
            init(key: Key, value: Value) {
                self.key = key
                self.value = value
            }
        }

        private let capacity: Int
        private var map: [Key: Node] = [:]
        private var head: Node?
        private var tail: Node?

        init(capacity: Int) {
            self.capacity = capacity
        }

        func get(_ key: Key) -> Value? {
            guard let node = map[key] else { return nil }
            moveToHead(node)
            return node.value
        }

        func set(_ key: Key, value: Value) {
            if let node = map[key] {
                node.value = value
                moveToHead(node)
            } else {
                let node = Node(key: key, value: value)
                map[key] = node
                addToHead(node)
                if map.count > capacity {
                    removeTail()
                }
            }
        }

        private func addToHead(_ node: Node) {
            node.next = head
            node.prev = nil
            head?.prev = node
            head = node
            if tail == nil { tail = node }
        }

        private func removeNode(_ node: Node) {
            if let prev = node.prev {
                prev.next = node.next
            } else {
                head = node.next
            }
            if let next = node.next {
                next.prev = node.prev
            } else {
                tail = node.prev
            }
            node.prev = nil
            node.next = nil
        }

        private func moveToHead(_ node: Node) {
            guard head !== node else { return }
            removeNode(node)
            addToHead(node)
        }

        private func removeTail() {
            guard let last = tail else { return }
            map.removeValue(forKey: last.key)
            removeNode(last)
        }
    }
}
