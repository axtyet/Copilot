//
//  Logger.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Combine
import Darwin
import Foundation
import OSLog
import UIKit

/// Severity for diagnostic log entries. Used by the export preview to
/// focus on errors, and by export filtering (PR3).
enum LogLevel: String, Codable, CaseIterable {
    case debug
    case info
    case warning
    case error
}

/// Closed set of log categories. Raw strings from older call sites and
/// persisted lines map through `init(lenientRawValue:)` so unknown values
/// degrade to `.app` instead of being dropped.
enum LogCategory: String, Codable, CaseIterable {
    case app
    case engine
    case network
    case auth
    case backup
    case search
    case source
    case reader
    case bookshelf
    case page
    case webview
    case debug
    case storage
    case parser
    case chapterList = "chapter-list"
    case sourceSwitch = "source-switch"
    case diagnostic
    /// App 界面主题：启动时选中的主题、导入 / 安装 / 切换 / 删除。
    case theme

    init(lenientRawValue: String) {
        self = LogCategory(rawValue: lenientRawValue) ?? .app
    }
}

@MainActor
final class AppLogger: ObservableObject {
    struct LogEntry: Identifiable, Hashable {
        let id = UUID()
        let timestamp: Date
        let category: LogCategory
        let level: LogLevel
        let message: String
    }

    /// Active shard size before rotation. Four shards ≈ 2MB total.
    nonisolated static let maxShardBytes = 512 * 1024
    nonisolated static let maxShardFiles = 4
    nonisolated static let activeShardName = "app.log.jsonl"

    @Published private(set) var entries: [LogEntry] = []
    private let persistenceQueue = DispatchQueue(label: "com.mantou.mtsk.diagnostic-log", qos: .utility)
    private let persistentDirectory: URL?
    /// State is confined to persistenceQueue; queued writes retain it until their final append.
    private let persistentWriter: DiagnosticLogWriter?
    /// 1s dedup windows for `logRuntime`, guarded by `runtimeDedupLock`
    /// because `logRuntime` runs off the main actor.
    private nonisolated struct RuntimeDedupEntry {
        var message: String
        var category: LogCategory
        var level: LogLevel
        var windowStart: Date
        var suppressed: Int
    }
    private nonisolated(unsafe) var runtimeDedup: [String: RuntimeDedupEntry] = [:]
    private let runtimeDedupLock = NSLock()
    private let osLogger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "mtsk",
        category: "app"
    )
    private nonisolated static let runtimeLogger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "mtsk",
        category: "runtime"
    )

    /// `persistentDirectory` is injectable for tests; `nil` resolves to the
    /// real Application Support `diagnostics/` directory.
    init(persistentDirectory: URL? = nil) {
        if let persistentDirectory {
            self.persistentDirectory = persistentDirectory
            try? FileManager.default.createDirectory(
                at: persistentDirectory,
                withIntermediateDirectories: true
            )
        } else {
            self.persistentDirectory = Self.makePersistentDirectory()
        }
        if let directory = self.persistentDirectory {
            let writer = DiagnosticLogWriter(directory: directory)
            self.persistentWriter = writer
            persistenceQueue.async { writer.prepare() }
        } else {
            self.persistentWriter = nil
        }
        if persistentDirectory == nil {
            // Production directory only: never prune a test-injected folder.
            pruneOldExportFiles()
        }
    }

    func log(
        _ message: String,
        category: LogCategory = .app,
        level: LogLevel = .info,
        storeInMemory: Bool = true
    ) {
        persist(message: message, category: category, level: level)
        if storeInMemory {
            entries.insert(
                LogEntry(timestamp: Date(), category: category, level: level, message: message),
                at: 0
            )
            if entries.count > 200 {
                entries = Array(entries.prefix(200))
            }
        }
        osLogger.debug("[\(category.rawValue, privacy: .public)] \(message, privacy: .public)")
    }

    enum RuntimeLogResetError: LocalizedError {
        case persistentWriterUnavailable

        var errorDescription: String? {
            switch self {
            case .persistentWriterUnavailable:
                return "运行日志持久化写入器不可用"
            }
        }
    }

    /// 清空当前实例的本机运行日志（内存缓冲、去重窗口与 4 个运行日志分片），
    /// 并在串行 `persistenceQueue` 上确立重置边界，随后继续正常记录新日志。
    func resetRuntimeLogs() async throws {
        guard let writer = persistentWriter else {
            throw RuntimeLogResetError.persistentWriterUnavailable
        }
        entries.removeAll()
        let queue = persistenceQueue
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            runtimeDedupLock.lock()
            runtimeDedup.removeAll()
            queue.async {
                do {
                    try writer.reset()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            runtimeDedupLock.unlock()
        }
        log("runtime logs reset", category: .diagnostic, level: .info)
    }

    /// Compatibility forwarder for existing string-category call sites.
    /// New code should use the `LogCategory` overload directly.
    func log(_ message: String, category: String, storeInMemory: Bool = true) {
        log(message, category: LogCategory(lenientRawValue: category), storeInMemory: storeInMemory)
    }

    /// Compatibility forwarder for existing string-category call sites
    /// that also specify a level.
    func log(_ message: String, category: String, level: LogLevel, storeInMemory: Bool = true) {
        log(
            message,
            category: LogCategory(lenientRawValue: category),
            level: level,
            storeInMemory: storeInMemory
        )
    }

    /// High-frequency runtime channel (network, JS bridge, engine parse).
    /// Dual-writes to os_log and the persistent shards so these logs survive
    /// in exports. Crash-safe: the first occurrence of a message persists
    /// immediately; exact repeats within 1s are merged (`…(+N条重复已合并)`),
    /// and single lines truncate at 300 chars. Never logs bodies/cookies —
    /// callers must pass only method/host/status/counts.
    /// Default level is `.debug` so exports can filter noise (PR3).
    nonisolated func logRuntime(_ message: String, category: String = "app", level: LogLevel = .debug) {
        // Source scripts can log JSON request options and bare Cookie values.
        // Redact before both os_log and disk; export-only redaction is too late.
        let message = Self.redactSensitiveValues(in: message)
        Self.runtimeLogger.debug("[\(category, privacy: .public)] \(message, privacy: .public)")
        let truncated = message.count > 300 ? String(message.prefix(300)) + "…(truncated)" : message
        let logCategory = LogCategory(lenientRawValue: category)
        let now = Date()
        let dedupKey = "\(logCategory.rawValue):\(truncated.prefix(120))"

        runtimeDedupLock.lock()
        defer { runtimeDedupLock.unlock() }
        if var entry = runtimeDedup[dedupKey], now.timeIntervalSince(entry.windowStart) < 1.0 {
            entry.suppressed += 1
            runtimeDedup[dedupKey] = entry
            return
        }
        var flushed: [(message: String, category: LogCategory, level: LogLevel, suppressed: Int)] = []
        for (key, entry) in runtimeDedup where now.timeIntervalSince(entry.windowStart) >= 1.0 {
            if entry.suppressed > 0 {
                flushed.append((entry.message, entry.category, entry.level, entry.suppressed))
            }
            runtimeDedup.removeValue(forKey: key)
        }
        if runtimeDedup.count > 200 {
            runtimeDedup.removeAll()
        }
        runtimeDedup[dedupKey] = RuntimeDedupEntry(
            message: truncated,
            category: logCategory,
            level: level,
            windowStart: now,
            suppressed: 0
        )

        persistRuntime(message: truncated, category: logCategory, level: level)
        for item in flushed {
            persistRuntime(
                message: "\(item.message)…(+\(item.suppressed)条重复已合并)",
                category: item.category,
                level: item.level
            )
        }
    }

    /// Preview model for the pre-share confirmation sheet: counts plus the
    /// first 100 lines (redacted display text, sensitive lines flagged).
    struct DiagnosticExportPreview {
        struct SampleLine: Identifiable {
            let id = UUID()
            let timestamp: String
            let category: String
            let level: String
            let message: String
            let isSensitive: Bool
        }

        static let empty = DiagnosticExportPreview(
            totalCount: 0,
            levelCounts: [],
            categoryCounts: [],
            sensitiveCount: 0,
            sample: [],
            hasReplayReport: false,
            systemCrashReportCount: 0
        )

        let totalCount: Int
        let levelCounts: [(level: String, count: Int)]
        let categoryCounts: [(category: String, count: Int)]
        let sensitiveCount: Int
        let sample: [SampleLine]
        let hasReplayReport: Bool
        /// MetricKit 交来的系统崩溃/卡死诊断份数（见 `CrashDiagnosticsCollector`）。
        let systemCrashReportCount: Int

        var hasExportableContent: Bool { totalCount > 0 || systemCrashReportCount > 0 }
    }

    enum DiagnosticExportError: LocalizedError {
        case encodingFailed
        case writeFailed(underlying: Error)

        var errorDescription: String? {
            switch self {
            case .encodingFailed:
                return "诊断数据编码失败"
            case .writeFailed(let underlying):
                return "诊断文件写入失败：\(underlying.localizedDescription)"
            }
        }
    }

    /// Snapshot of pending export content for the preview sheet.
    /// Nonisolated so the UI can build it off the main thread.
    nonisolated func buildExportPreview(maxSample: Int = 100) -> DiagnosticExportPreview {
        guard let directory = persistentDirectory else { return .empty }
        let records = persistenceQueue.sync {
            Self.tailRecords(in: directory, pinnedCategories: Self.exportPinnedCategories)
        }
        let hasReplayReport = Self.latestReplayURL() != nil
        let systemCrashReportCount = CrashReportStore.defaultDirectory().map { CrashReportStore(directory: $0).count() } ?? 0
        guard !records.isEmpty else {
            return DiagnosticExportPreview(
                totalCount: 0,
                levelCounts: [],
                categoryCounts: [],
                sensitiveCount: 0,
                sample: [],
                hasReplayReport: hasReplayReport,
                systemCrashReportCount: systemCrashReportCount
            )
        }
        var levelCounts: [String: Int] = [:]
        var categoryCounts: [String: Int] = [:]
        var sensitiveCount = 0
        var sample: [DiagnosticExportPreview.SampleLine] = []
        for record in records {
            let level = record["level"] as? String ?? LogLevel.info.rawValue
            let category = record["category"] as? String ?? LogCategory.app.rawValue
            levelCounts[level, default: 0] += 1
            categoryCounts[category, default: 0] += 1
            let message = record["message"] as? String ?? ""
            let redacted = Self.redactSensitiveValues(in: message)
            let isSensitive = redacted != message
            if isSensitive {
                sensitiveCount += 1
            }
            if sample.count < maxSample {
                sample.append(
                    DiagnosticExportPreview.SampleLine(
                        timestamp: record["timestamp"] as? String ?? "",
                        category: category,
                        level: level,
                        message: redacted,
                        isSensitive: isSensitive
                    )
                )
            }
        }
        let orderedLevels = LogLevel.allCases.map(\.rawValue)
        let orderedCategories = LogCategory.allCases.map(\.rawValue)
        func rank(_ key: String, in order: [String]) -> Int {
            order.firstIndex(of: key) ?? Int.max
        }
        return DiagnosticExportPreview(
            totalCount: records.count,
            levelCounts: levelCounts.sorted { rank($0.key, in: orderedLevels) < rank($1.key, in: orderedLevels) }
                .map { (level: $0.key, count: $0.value) },
            categoryCounts: categoryCounts.sorted { rank($0.key, in: orderedCategories) < rank($1.key, in: orderedCategories) }
                .map { (category: $0.key, count: $0.value) },
            sensitiveCount: sensitiveCount,
            sample: sample,
            hasReplayReport: hasReplayReport,
            systemCrashReportCount: systemCrashReportCount
        )
    }

    /// Export a shareable diagnostic document for in-app troubleshooting.
    ///
    /// Values are stored unredacted on disk (see `redactSensitiveValues`);
    /// redaction is applied here at export time and in the export preview.
    /// - Parameters:
    ///   - excludingCategories: log categories to leave out.
    ///   - excludingSensitive: drop sensitive lines and omit the replay report.
    func exportDiagnosticLog(
        excludingCategories: Set<LogCategory> = [],
        excludingSensitive: Bool = false
    ) throws -> URL {
        let exportedAt = DiagnosticLogTimestampFormatter.shared.string(from: Date())
        let bundle = Bundle.main

        var records = unredactedLogRecords()
        if !excludingCategories.isEmpty {
            records = records.filter { record in
                let category = LogCategory(lenientRawValue: record["category"] as? String ?? "")
                return !excludingCategories.contains(category)
            }
        }
        if excludingSensitive {
            records = records.filter { record in
                guard let message = record["message"] as? String else { return true }
                return Self.redactSensitiveValues(in: message) == message
            }
        }
        let logs = records.map { record -> [String: Any] in
            var sanitized = record
            if let message = record["message"] as? String {
                sanitized["message"] = Self.redactSensitiveValues(in: message)
            }
            return sanitized
        }

        var payload: [String: Any] = [
            "exportedAt": exportedAt,
            "app": [
                "name": bundle.infoDictionary?["CFBundleDisplayName"] as? String
                    ?? bundle.infoDictionary?["CFBundleName"] as? String
                    ?? "mtsk",
                "bundleIdentifier": bundle.bundleIdentifier ?? "mtsk",
                "version": bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
                "build": bundle.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
            ],
            "device": [
                "model": UIDevice.current.model,
                "hardwareModel": Self.hardwareModelIdentifier(),
                "systemName": UIDevice.current.systemName,
                "systemVersion": UIDevice.current.systemVersion,
                "locale": Locale.current.identifier,
                "preferredLanguages": Array(Locale.preferredLanguages.prefix(3)),
                "timeZone": TimeZone.current.identifier,
                "lowPowerMode": ProcessInfo.processInfo.isLowPowerModeEnabled
            ],
            "logs": logs
        ]

        // The replay report used to embed its own log copy unredacted, so the
        // same token appeared twice (redacted + raw). Redact every string now.
        if !excludingSensitive,
           let replayURL = Self.latestReplayURL(),
           let replayData = try? Data(contentsOf: replayURL),
           let replayObject = try? JSONSerialization.jsonObject(with: replayData) {
            payload["latestReplay"] = Self.redactedJSON(replayObject)
        }

        // 系统崩溃诊断只有调用栈、异常类型和设备信息，不含用户内容；剔除敏感行时也照样附带。
        if let crashDirectory = CrashReportStore.defaultDirectory() {
            let reports = CrashReportStore(directory: crashDirectory).loadAll()
            if !reports.isEmpty {
                payload["systemDiagnostics"] = Self.redactedJSON(reports)
            }
        }

        let data: Data
        do {
            data = try JSONSerialization.data(
                withJSONObject: payload,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
        } catch {
            throw DiagnosticExportError.encodingFailed
        }
        let outputDirectory = try applicationSupportURL()
            .appendingPathComponent("diagnostics", isDirectory: true)
        try FileManager.default.createDirectory(
            at: outputDirectory,
            withIntermediateDirectories: true
        )

        let stamp = DateFormatter.diagnosticFileStamp.string(from: Date())
        let outputURL = outputDirectory.appendingPathComponent("mtsk_diagnostics_\(stamp).json")
        do {
            try data.write(to: outputURL, options: .atomic)
        } catch {
            throw DiagnosticExportError.writeFailed(underlying: error)
        }
        pruneOldExportFiles()
        let fileSizeKB = (try? FileManager.default.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.intValue ?? 0
        log("diagnostic log exported: \(outputURL.lastPathComponent) (\(logs.count) records, \(fileSizeKB / 1024)KB)", category: .diagnostic)
        return outputURL
    }

    private func applicationSupportURL() throws -> URL {
        try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
    }

    private func persist(message: String, category: LogCategory, level: LogLevel) {
        persistRuntime(message: message, category: category, level: level)
    }

    /// Capture the event time on the caller; encoding and disk work stay on the serial queue.
    nonisolated private func persistRuntime(message: String, category: LogCategory, level: LogLevel) {
        guard let persistentWriter else { return }
        let timestamp = Date()
        persistenceQueue.async {
            guard let line = Self.encodeLine(
                message: message, category: category, level: level, timestamp: timestamp
            ) else { return }
            persistentWriter.append(line)
        }
    }

    /// Raw (unredacted) tail for export and preview. Redaction happens at
    /// export/preview time so predictions match the shipped file exactly.
    private func unredactedLogRecords() -> [[String: Any]] {
        if let persistentDirectory {
            let records = persistenceQueue.sync {
                Self.tailRecords(in: persistentDirectory, pinnedCategories: Self.exportPinnedCategories)
            }
            if !records.isEmpty {
                return records
            }
        }

        return entries.reversed().map { entry in
            [
                "timestamp": DiagnosticLogTimestampFormatter.shared.string(from: entry.timestamp),
                "category": entry.category.rawValue,
                "level": entry.level.rawValue,
                "message": entry.message
            ]
        }
    }

    /// Existing replay report URL, if the debugger ever wrote one.
    nonisolated static func latestReplayURL() -> URL? {
        guard let appSupportURL = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else {
            return nil
        }
        let url = appSupportURL
            .appendingPathComponent("replay_logs", isDirectory: true)
            .appendingPathComponent("latest_replay.json")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Recursively redacts every string in a decoded JSON value.
    /// `iPhone8,4` rather than the generic `iPhone` from `UIDevice.model`.
    nonisolated static func hardwareModelIdentifier() -> String {
        var info = utsname()
        uname(&info)
        let identifier = withUnsafeBytes(of: &info.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
        return identifier.isEmpty ? "unknown" : identifier
    }

    nonisolated static func redactedJSON(_ value: Any) -> Any {
        if let string = value as? String {
            return redactSensitiveValues(in: string)
        }
        if let array = value as? [Any] {
            return array.map { redactedJSON($0) }
        }
        if let dict = value as? [String: Any] {
            return dict.mapValues { redactedJSON($0) }
        }
        return value
    }

    /// Keeps only the newest export/replay files so these directories stop
    /// growing without bound. Log shards are never touched here.
    private func pruneOldExportFiles() {
        guard let base = try? applicationSupportURL() else { return }
        let diagnostics = base.appendingPathComponent("diagnostics", isDirectory: true)
        Self.pruneFiles(in: diagnostics, prefix: "mtsk_diagnostics_", suffix: ".json", keeping: 8)
        let replays = base.appendingPathComponent("replay_logs", isDirectory: true)
        Self.pruneFiles(
            in: replays,
            prefix: "replay_",
            suffix: ".json",
            keeping: 5,
            alwaysKeep: ["latest_replay.json"]
        )
    }

    nonisolated static func pruneFiles(
        in directory: URL,
        prefix: String,
        suffix: String,
        keeping: Int,
        alwaysKeep: Set<String> = []
    ) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else {
            return
        }
        // Stamp names (yyyyMMdd_HHmmss) sort chronologically.
        let sorted = urls
            .map(\.lastPathComponent)
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(suffix) && !alwaysKeep.contains($0) }
            .sorted(by: >)
        for name in sorted.dropFirst(keeping) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    // MARK: - Sharded JSONL persistence (testable entry points)

    /// Single JSONL line encoder shared by `persist` and `persistRuntime`.
    nonisolated static func encodeLine(
        message: String, category: LogCategory, level: LogLevel, timestamp: Date = Date()
    ) -> Data? {
        guard let data = try? JSONSerialization.data(withJSONObject: [
            "timestamp": DiagnosticLogTimestampFormatter.shared.string(from: timestamp),
            "category": category.rawValue,
            "level": level.rawValue,
            "message": message
        ]) else {
            return nil
        }
        var line = data
        line.append(0x0A)
        return line
    }

    /// Atomic append to the active shard (with rotation). Serial-queue only.
    nonisolated static func appendLine(_ line: Data, to directory: URL) {
        rotateShardsIfNeeded(in: directory)
        let activeURL = shardURLs(in: directory)[0]
        if !FileManager.default.fileExists(atPath: activeURL.path) {
            FileManager.default.createFile(atPath: activeURL.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: activeURL) else {
            return
        }
        handle.seekToEndOfFile()
        handle.write(line)
        try? handle.close()
    }

    /// Shard URLs oldest-last: `[active, .1, .2, .3]`.
    /// The pre-rotation single `app.log.jsonl` file migrates in place as the
    /// active shard, so no data migration is needed.
    nonisolated static func shardURLs(in directory: URL, maxFiles: Int = maxShardFiles) -> [URL] {
        (0..<maxFiles).map { index in
            if index == 0 {
                return directory.appendingPathComponent(activeShardName)
            }
            return directory.appendingPathComponent("app.log.\(index).jsonl")
        }
    }

    /// Rotate when the active shard exceeds `maxFileBytes`: drop the oldest
    /// shard and shift the chain (`active` → `.1` → `.2` → `.3`).
    /// Runs on `persistenceQueue` (or synchronously at init); never deletes
    /// history the way the old >1MB wipe did.
    nonisolated static func rotateShardsIfNeeded(
        in directory: URL,
        maxFileBytes: Int = maxShardBytes,
        maxFiles: Int = maxShardFiles
    ) {
        let shards = shardURLs(in: directory, maxFiles: maxFiles)
        guard let activeURL = shards.first else { return }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: activeURL.path),
              let fileSize = attributes[.size] as? NSNumber,
              fileSize.intValue > maxFileBytes else {
            return
        }
        if shards.count > 1, let oldestURL = shards.last {
            try? FileManager.default.removeItem(at: oldestURL)
        }
        for index in stride(from: shards.count - 1, through: 1, by: -1) {
            let source = shards[index - 1]
            let destination = shards[index]
            guard FileManager.default.fileExists(atPath: source.path) else { continue }
            try? FileManager.default.removeItem(at: destination)
            try? FileManager.default.moveItem(at: source, to: destination)
        }
    }

    /// 导出时尾部窗口之外也保留的类别：一次全局搜索能写上千行引擎日志，
    /// 只留尾部 500 行会把「search start / first result」这些阶段耗时挤掉（10-28 真机导出即如此）。
    /// 这两类每次搜索只有几行，全留也不占地方。
    nonisolated static let exportPinnedCategories: Set<String> = ["search", "diagnostic"]
    /// 尾部窗口之外最多再补多少行被保留类别的记录。
    nonisolated static let maxPinnedLines = 1_000

    /// Chronological tail across all shards (oldest shard first), capped at
    /// `maxLines`. Lines missing `level` (pre-PR1 data) surface without it;
    /// callers default them to `.info` where a level is required.
    /// Older lines whose category is in `pinnedCategories` are kept too (newest
    /// `maxPinnedLines` of them), merged back in chronological order.
    nonisolated static func tailRecords(
        in directory: URL,
        maxLines: Int = 500,
        maxFiles: Int = maxShardFiles,
        pinnedCategories: Set<String> = [],
        maxPinnedLines: Int = maxPinnedLines
    ) -> [[String: Any]] {
        // shardURLs is newest-first; reverse for chronological order.
        let chronological = shardURLs(in: directory, maxFiles: maxFiles).reversed()
        var lines: [Data] = []
        for shardURL in chronological {
            guard let data = try? Data(contentsOf: shardURL) else { continue }
            lines.append(contentsOf: data.split(separator: 0x0A).map { Data($0) })
        }
        let tailStart = max(lines.count - maxLines, 0)
        var kept: [Data] = []
        if !pinnedCategories.isEmpty, tailStart > 0 {
            // 按字节找 "category":"x"，不必把几千行逐行 JSON 解码；键的顺序不固定，但这个片段总是连着写的。
            let needles = pinnedCategories.map { Data("\"category\":\"\($0)\"".utf8) }
            kept = lines[..<tailStart]
                .filter { line in needles.contains { line.range(of: $0) != nil } }
                .suffix(maxPinnedLines)
        }
        return (kept + lines[tailStart...])
            .compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    private static func makePersistentDirectory() -> URL? {
        guard let appSupportURL = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else {
            return nil
        }

        let directory = appSupportURL.appendingPathComponent("diagnostics", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    // NSRegularExpression is immutable and safe to share across runtime and export callers.
    nonisolated private static let sensitivePatterns: [NSRegularExpression] = [
        #"(?i)(authorization|cookie|set-cookie|password|passwd|(?<![a-z0-9_-])[a-z0-9_-]*token|deviceid|secret|api[_-]?key|user_key)[\\"']*\s*[:=]\s*[^\r\n]+"#,
        #"(?i)source_login_handoff\?[^\s"<>]+"#,
        #"(?i)(?<![a-z0-9.!#$%&'*+/=?^_`{|}~-])[a-z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-z0-9-]+(?:\.[a-z0-9-]+)+"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    nonisolated private static func redactSensitiveValues(in message: String) -> String {
        var redacted = message
        // Cover quoted/escaped JSON keys as well as name=value Cookie logs.
        // Preserve the full-tail redaction contract for nested request options.
        for (index, regex) in sensitivePatterns.enumerated() {
            // Both variable-length prefixes start at the beginning of their maximal
            // character run. Retrying every suffix makes long harmless text quadratic.
            if index == 0, !redacted.contains(":"), !redacted.contains("=") { continue }
            if index == 2, !redacted.contains("@") { continue }
            redacted = regex.stringByReplacingMatches(
                in: redacted, range: NSRange(redacted.startIndex..<redacted.endIndex, in: redacted),
                withTemplate: "<redacted>"
            )
        }
        return redacted
    }
}

extension DateFormatter {
    static let diagnosticFileStamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter
    }()
}

/// ISO8601DateFormatter is reused without cross-thread mutable access.
private final class DiagnosticLogTimestampFormatter: @unchecked Sendable {
    static let shared = DiagnosticLogTimestampFormatter()
    private let formatter = ISO8601DateFormatter()
    private let lock = NSLock()

    func string(from date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return formatter.string(from: date)
    }
}

/// Used exclusively on one logger's persistenceQueue. Every append still reaches the kernel
/// immediately; there is no delayed batch whose tail could disappear on process termination.
private final class DiagnosticLogWriter: @unchecked Sendable {
    private let directory: URL
    private var handle: FileHandle?
    private var activeBytes = 0

    init(directory: URL) { self.directory = directory }
    deinit { try? handle?.close() }

    func prepare() {
        guard handle == nil else { return }
        AppLogger.rotateShardsIfNeeded(in: directory)
    }

    func append(_ line: Data) {
        if handle != nil, activeBytes > AppLogger.maxShardBytes {
            close()
            AppLogger.rotateShardsIfNeeded(in: directory)
        }
        guard openIfNeeded(), let handle else { return }
        do {
            try handle.write(contentsOf: line)
            activeBytes += line.count
        } catch {
            // Retry opening on the next event, matching the old per-line recovery behavior.
            close()
        }
    }

    func reset() throws {
        close()
        var firstError: Error?
        for shardURL in AppLogger.shardURLs(in: directory) {
            do {
                try FileManager.default.removeItem(at: shardURL)
            } catch let error as NSError
                where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
                continue
            } catch let error as NSError
                where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
                continue
            } catch {
                if firstError == nil {
                    firstError = error
                }
            }
        }
        if let firstError {
            throw firstError
        }
    }

    private func openIfNeeded() -> Bool {
        if handle != nil { return true }
        let activeURL = AppLogger.shardURLs(in: directory)[0]
        let descriptor = Darwin.open(activeURL.path, O_WRONLY | O_CREAT | O_APPEND, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { return false }
        let opened = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var attributes = stat()
        if fstat(descriptor, &attributes) == 0 {
            activeBytes = Int(attributes.st_size)
        } else {
            try? opened.close()
            return false
        }
        handle = opened
        return true
    }

    private func close() {
        try? handle?.close()
        handle = nil
        activeBytes = 0
    }
}
