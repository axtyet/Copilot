import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// 主线程卡顿监测：后台每 0.5 秒向主线程投一个心跳，超过 2 秒没回应就记一条日志，
/// 恢复时再记下卡了多久。只写诊断日志，不改变任何行为；用来定位"转圈不动、日志全停"这类问题。
/// 卡住 2、5、9 秒时各抓一次主线程调用栈（`MainThreadStackSampler`），iOS 15 真机连不上 Instruments，靠它定位。
final class MainThreadStallMonitor: @unchecked Sendable {
    static let shared = MainThreadStallMonitor()

    /// 和界面同级：原来是 utility，SE 搜索时 32 路 userInitiated 任务占满两个核，监测队列自己排不上，
    /// 主线程明明 0 秒就回应了（mainLatency=0.00s）也被记成卡了 5–8 秒。它每 0.5 秒只做一次很轻的检查。
    private let queue = DispatchQueue(label: "com.mantou.mtsk.main-stall-monitor", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var lastPong = DispatchTime.now()
    private var stallStartedAt: Date?
    private weak var logger: AppLogger?
    private let threshold: Double = 2.0
    private var pingOutstanding = false
    private var pingSentAt = DispatchTime.now()
    private var suspended = false
    private var observers: [NSObjectProtocol] = []
    private let sampler = MainThreadStackSampler()
    /// 本次卡顿里还没抓的时间点（秒）。
    private var pendingSampleMarks: [Double] = []
    private static let sampleMarks: [Double] = [2, 5, 9]

    /// 在主线程上调用（App 启动时），抓栈要记下主线程。
    func start(logger: AppLogger) {
        if Thread.isMainThread { sampler.registerCurrentThreadAsMain() }
        queue.async { [self] in
            guard timer == nil else { return }
            self.logger = logger
            lastPong = .now()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 1, repeating: 0.5)
            timer.setEventHandler { [weak self] in self?.tick() }
            self.timer = timer
            timer.resume()
            observeLifecycle()
        }
    }

    /// 进入后台时系统会挂起进程，回前台那刻 elapsed 会很大但并不是主线程卡顿：后台期间暂停检测，回前台重置基线。
    private func observeLifecycle() {
        #if canImport(UIKit)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.suspended = true }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async {
                guard let self else { return }
                self.lastPong = .now()
                self.stallStartedAt = nil
                self.suspended = false
            }
        })
        #endif
    }

    private func tick() {
        guard !suspended else { return }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - lastPong.uptimeNanoseconds) / 1_000_000_000
        if elapsed >= threshold, stallStartedAt == nil {
            let started = Date().addingTimeInterval(-elapsed)
            stallStartedAt = started
            pendingSampleMarks = Self.sampleMarks
            logger?.logRuntime("main thread stalled ≥\(String(format: "%.1f", elapsed))s (since \(Self.stamp(started)))",
                               category: "diagnostic", level: .warning)
        }
        if stallStartedAt != nil, let mark = pendingSampleMarks.first, elapsed >= mark {
            pendingSampleMarks.removeAll { $0 <= elapsed }
            logStack(at: elapsed)
        }
        // 主线程卡住时不再堆积心跳：同一时间只保留一个未完成的。
        guard !pingOutstanding else { return }
        pingOutstanding = true
        pingSentAt = .now()
        DispatchQueue.main.async { [weak self] in
            // 回应时刻在主线程上记下：监测队列是 utility，CPU 被高优先级任务占满时，
            // 它处理这条回执可能晚好几秒，那段时间并不是主线程卡住。
            let answeredAt = DispatchTime.now()
            guard let self else { return }
            self.queue.async {
                self.pingOutstanding = false
                self.lastPong = answeredAt
                let mainLatency = Double(answeredAt.uptimeNanoseconds - self.pingSentAt.uptimeNanoseconds) / 1_000_000_000
                if let started = self.stallStartedAt {
                    self.stallStartedAt = nil
                    let duration = Date().timeIntervalSince(started)
                    // mainLatency：心跳投出到主线程真正处理它的时间。远小于 duration 说明主线程一直在响应，
                    // 是监测队列自己排不上 CPU（例如 2 核被搜索并发占满）。
                    let verdict = mainLatency >= self.threshold ? "main" : "monitorDelayed"
                    self.logger?.logRuntime(
                        "main thread stall ended duration=\(String(format: "%.1f", duration))s mainLatency=\(String(format: "%.2f", mainLatency))s verdict=\(verdict)",
                        category: "diagnostic", level: .warning)
                }
            }
        }
    }

    /// 每行 6 帧（单条日志 300 字符上限），前面带同一个编号，方便拼回去。
    private func logStack(at elapsed: Double) {
        let frames = sampler.sample()
        guard !frames.isEmpty else { return }
        let id = String(UUID().uuidString.prefix(4))
        let header = "main thread stack \(id) at \(String(format: "%.1f", elapsed))s frames=\(frames.count)"
        logger?.logRuntime(header, category: "diagnostic", level: .warning)
        let parts = frames.prefix(36).map(MainThreadStackSampler.format)
        for (index, start) in stride(from: 0, to: parts.count, by: 6).enumerated() {
            let line = parts[start..<min(start + 6, parts.count)].joined(separator: " | ")
            logger?.logRuntime("stack \(id).\(index) \(line)", category: "diagnostic", level: .warning)
        }
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        return formatter.string(from: date)
    }
}
