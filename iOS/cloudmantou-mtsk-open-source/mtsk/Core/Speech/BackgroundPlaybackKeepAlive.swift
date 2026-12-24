//
//  BackgroundPlaybackKeepAlive.swift
//  mtsk
//
//  UIBackgroundModes=audio 只在持续出声时阻止挂起。听书换段、有声书换章会有几秒无声，
//  系统会在这段空隙挂起 App，后续合成和网络请求就再也跑不完。
//
//  这里只在「即将或已经无声」时申请后台任务，下一段真正出声或回到前台后立刻交还。
//  不能在长音频播放期间一直持有：系统给一次后台任务的额度大约几十秒，
//  提前耗尽的话，真正的间隙到来时就申请不到新任务了。
//

import UIKit

final class BackgroundPlaybackKeepAlive: @unchecked Sendable {
    /// 当前段还剩这么久就提前申请，盖住「播完回调 → 下一段起播」之间的挂起窗口。
    static let upcomingGapLeadTime: TimeInterval = 8

    /// 短段落不能全程占着后台任务，否则连续短段会在播放中途把额度耗尽。
    static func gapLeadTime(for duration: TimeInterval) -> TimeInterval {
        guard duration.isFinite, duration > 0 else { return 0 }
        guard duration > 1.5 else { return duration }
        return min(upcomingGapLeadTime, max(1.5, duration * 0.4))
    }

    static func shouldSustainDuringPlayback(
        currentTime: TimeInterval,
        duration: TimeInterval,
        playbackRate: Float = 1.0
    ) -> Bool {
        guard duration.isFinite, duration > 0, currentTime.isFinite else { return false }
        let rate = max(Double(playbackRate.isFinite ? playbackRate : 1.0), 0.1)
        let wallDuration = duration / rate
        let wallRemaining = max(duration - currentTime, 0) / rate
        let leadTime = gapLeadTime(for: wallDuration)
        return wallDuration <= 1.5 ? wallRemaining <= leadTime : wallRemaining < leadTime
    }

    private let lock = NSLock()
    private var taskID: UIBackgroundTaskIdentifier = .invalid
    /// beginBackgroundTask 返回前的占位。过期回调若在赋值前到达，end() 能认出并让 begin() 收尾。
    private let pendingID = UIBackgroundTaskIdentifier(rawValue: -1)
    private let isBackground: () -> Bool
    private let beginTask: (String, @escaping () -> Void) -> UIBackgroundTaskIdentifier
    private let endTask: (UIBackgroundTaskIdentifier) -> Void

    private var _beginCount = 0
    private var _endCount = 0

    var beginCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _beginCount
    }

    var endCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _endCount
    }

    var isHolding: Bool {
        lock.lock()
        defer { lock.unlock() }
        return taskID != .invalid
    }

    var isInBackground: Bool { isBackground() }

    init(
        isBackground: @escaping () -> Bool = { UIApplication.shared.applicationState == .background },
        beginTask: ((String, @escaping () -> Void) -> UIBackgroundTaskIdentifier)? = nil,
        endTask: ((UIBackgroundTaskIdentifier) -> Void)? = nil
    ) {
        self.isBackground = isBackground
        self.beginTask = beginTask ?? { name, handler in
            UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: handler)
        }
        self.endTask = endTask ?? { UIApplication.shared.endBackgroundTask($0) }
    }

    /// 仅在后台申请。已经持有时不叠加，避免把额度重复消耗掉。
    func beginIfNeeded(name: String) {
        guard isBackground() else { return }
        begin(name: name)
    }

    func begin(name: String) {
        lock.lock()
        if taskID != .invalid {
            lock.unlock()
            return
        }
        taskID = pendingID
        _beginCount += 1
        lock.unlock()

        let id = beginTask(name) { [weak self] in
            self?.end()
        }

        lock.lock()
        let alreadyEnded = taskID == .invalid
        if alreadyEnded || id == .invalid {
            taskID = .invalid
            lock.unlock()
            if id != .invalid {
                endTask(id)
            }
            return
        }
        taskID = id
        lock.unlock()
    }

    func end() {
        lock.lock()
        let finished = taskID
        guard finished != .invalid else {
            lock.unlock()
            return
        }
        taskID = .invalid
        _endCount += 1
        lock.unlock()
        // 占位期间过期：真实 id 还没拿到，由 begin() 负责 endBackgroundTask。
        guard finished != pendingID else { return }
        endTask(finished)
    }
}
