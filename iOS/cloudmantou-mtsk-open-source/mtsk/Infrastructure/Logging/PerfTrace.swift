import Darwin
import Foundation

/// 性能基线埋点（P0）：冷启动、书架、搜索、换源、目录、阅读首屏各打一行 `[perf]`，
/// 带距进程启动的毫秒数、当前内存和进程内存高水位（phys_footprint 及其峰值，系统按它判断是否杀进程）。
/// 只记事件名和计数，不记书名、地址或内容。`tools/perf_report.py` 把诊断日志汇成对照表，
/// 改动前后、SE / iPhone / Pro Max 之间按同一口径比较。
enum PerfTrace {
    private static let lock = NSLock()
    private static var sink: (@Sendable (String) -> Void)?
    /// 内核记的高水位读不到时（老系统字段为 0），退回事件时刻采样的最大值，并标 `peakSource=sampled`。
    private static var sampledMaxFootprint: UInt64 = 0
    private static var onceKeys: Set<String> = []

    /// 容器初始化时接到诊断日志；同时写一行设备信息，作为这次运行的表头。
    static func install(sink newSink: @escaping @Sendable (String) -> Void) {
        lock.lock()
        sink = newSink
        lock.unlock()
        mark("device", deviceFields())
    }

    /// 记一个事件。`fields` 只放计数和耗时，例如 `ms=812 count=6`。
    static func mark(_ event: String, _ fields: String = "") {
        let memory = memorySample()
        lock.lock()
        if let memory { sampledMaxFootprint = max(sampledMaxFootprint, memory.footprint) }
        let sampledMax = sampledMaxFootprint
        let current = sink
        lock.unlock()
        guard let current else { return }
        var line = "[perf] event=\(event) t=\(sinceLaunchMs().map(String.init) ?? "?")ms"
        if let memory {
            // 优先用内核记的进程高水位：两个事件之间分配又释放的内存也算在内。
            if memory.peak > 0 {
                line += " mem=\(megabytes(memory.footprint))MB peak=\(megabytes(memory.peak))MB"
            } else {
                line += " mem=\(megabytes(memory.footprint))MB peak=\(megabytes(sampledMax))MB peakSource=sampled"
            }
        }
        if !fields.isEmpty { line += " " + fields }
        current(line)
    }

    /// 同一个事件在一次运行里只记第一次（冷启动各阶段）。
    static func markOnce(_ event: String, _ fields: String = "") {
        lock.lock()
        let inserted = onceKeys.insert(event).inserted
        lock.unlock()
        if inserted { mark(event, fields) }
    }

    /// 距进程创建的毫秒数：包含 dyld 加载和 `main` 之前的时间，冷启动要从这里算。
    static func sinceLaunchMs(now: Date = Date()) -> Int? {
        guard let start = processStartDate else { return nil }
        return Int(now.timeIntervalSince(start) * 1000)
    }

    static func elapsedMs(since start: TimeInterval) -> Int {
        Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
    }

    static let processStartDate: Date? = {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }()

    static func currentFootprint() -> UInt64? {
        memorySample()?.footprint
    }

    /// 当前 phys_footprint 与内核记的进程高水位（`ledger_phys_footprint_peak`，读不到时为 0）。
    static func memorySample() -> (footprint: UInt64, peak: UInt64)? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return (info.phys_footprint, UInt64(max(info.ledger_phys_footprint_peak, 0)))
    }

    static func deviceFields() -> String {
        var system = utsname()
        uname(&system)
        let machine = withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) { String(cString: $0) }
        }
        let info = ProcessInfo.processInfo
        let version = info.operatingSystemVersion
        let memoryGB = Double(info.physicalMemory) / 1_073_741_824
        return "model=\(machine) cores=\(info.activeProcessorCount)"
            + " memGB=\(String(format: "%.1f", memoryGB))"
            + " os=\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
            + " thermal=\(info.thermalState.rawValue) lowPower=\(info.isLowPowerModeEnabled)"
    }

    private static func megabytes(_ bytes: UInt64) -> String {
        String(format: "%.1f", Double(bytes) / 1_048_576)
    }
}
