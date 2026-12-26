import Foundation

/// Puts what the tunnel's memory is made of into the log each time it has moved.
final class MemoryLog {
    private static let step: UInt64 = 4 << 20
    private static let interval: TimeInterval = 30

    private var logged: UInt64 = 0
    private var time = -MemoryLog.interval

    func sample(_ footprint: UInt64) {
        let now = ProcessInfo.processInfo.systemUptime
        guard max(footprint, logged) - min(footprint, logged) >= Self.step, now - time >= Self.interval else { return }
        (logged, time) = (footprint, now)
        var report = [CChar](repeating: 0, count: 256)
        flc_memory_report(&report, report.count)
        flc_log("[Memory] " + String(cString: report))
    }
}
