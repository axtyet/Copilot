import Foundation

/// One opening attempt. Logs contain only a random correlation ID and durations.
final class ReaderOpeningTrace: @unchecked Sendable {
    private let id = UUID().uuidString
    private let started = ProcessInfo.processInfo.systemUptime
    private let logger: AppLogger
    private let lock = NSLock()
    private var reportedFirstScreen = false

    init(logger: AppLogger) { self.logger = logger }

    func mark(_ stage: String, count: Int? = nil) {
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1_000)
        let suffix = count.map { " count=\($0)" } ?? ""
        logger.logRuntime("[reader.open] id=\(id) stage=\(stage) elapsedMs=\(elapsed)\(suffix)", category: "reader")
        // 同一次打开只算一次首屏：换源冲突里打开已有书会清空内容再 load，又触发 contentViewReady，
        // 那次耗时里含着之前的阅读时间，不是打开延迟。
        if stage == "contentViewReady" {
            lock.lock()
            let isFirst = !reportedFirstScreen
            reportedFirstScreen = true
            lock.unlock()
            if isFirst { PerfTrace.mark("reader.firstScreen", "ms=\(elapsed)") }
        }
    }
}
