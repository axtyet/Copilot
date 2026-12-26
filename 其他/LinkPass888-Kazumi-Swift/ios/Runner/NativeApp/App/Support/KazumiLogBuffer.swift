import Foundation
import os

final class KazumiLogBuffer: Sendable {
    static let shared = KazumiLogBuffer()

    enum Category: String, CaseIterable, Identifiable, Sendable {
        case plugin
        case network
        case player
        case storage

        var id: String { rawValue }

        var title: String {
            switch self {
            case .plugin: String(localized: "规则")
            case .network: String(localized: "网络")
            case .player: String(localized: "播放")
            case .storage: String(localized: "存储")
            }
        }
    }

    struct Entry: Identifiable, Sendable {
        let id = UUID()
        let category: Category
        let timestamp: Date
        let message: String
    }

    private struct RingBucket: Sendable {
        private var buffer: [Entry] = []
        private var nextWriteIndex: Int = 0

        mutating func append(_ entry: Entry, capacity: Int) {
            if buffer.count < capacity {
                buffer.append(entry)
            } else {
                buffer[nextWriteIndex] = entry
                nextWriteIndex = (nextWriteIndex + 1) % capacity
            }
        }

        func entriesInOrder() -> [Entry] {
            guard nextWriteIndex > 0, !buffer.isEmpty else { return buffer }
            var ordered: [Entry] = []
            ordered.reserveCapacity(buffer.count)
            ordered.append(contentsOf: buffer[nextWriteIndex...])
            ordered.append(contentsOf: buffer[..<nextWriteIndex])
            return ordered
        }
    }

    private static let capacity = 1000

    private let storage = OSAllocatedUnfairLock(initialState: [Category: RingBucket]())

    func append(_ message: String, category: Category) {
        let entry = Entry(category: category, timestamp: Date(), message: message)
        storage.withLock { buckets in
            var bucket = buckets[category] ?? RingBucket()
            bucket.append(entry, capacity: Self.capacity)
            buckets[category] = bucket
        }
    }

    func snapshot() -> [Entry] {
        storage.withLock { buckets in
            buckets.values
                .flatMap { $0.entriesInOrder() }
                .sorted { $0.timestamp < $1.timestamp }
        }
    }

    func clear(_ category: Category) {
        storage.withLock { $0[category] = nil }
    }

    func clearAll() {
        storage.withLock { $0.removeAll() }
    }
}

enum KazumiLogExport {
    static func text(from entries: [KazumiLogBuffer.Entry], timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS Z"

        return entries.flatMap { entry in
            let prefix = "[\(formatter.string(from: entry.timestamp))] "
            return entry.message
                .replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: .newlines)
                .map { prefix + $0 }
        }.joined(separator: "\n")
    }
}

extension KazumiLogBuffer {
    static func plugin(_ message: String) {
        KazumiLog.plugin.info("\(message, privacy: .public)")
        shared.append(message, category: .plugin)
    }

    static func network(_ message: String) {
        KazumiLog.network.info("\(message, privacy: .public)")
        shared.append(message, category: .network)
    }

    static func player(_ message: String) {
        KazumiLog.player.info("\(message, privacy: .public)")
        shared.append(message, category: .player)
    }

    static func storage(_ message: String) {
        KazumiLog.storage.info("\(message, privacy: .public)")
        shared.append(message, category: .storage)
    }
}
