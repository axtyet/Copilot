import CoreLocation
import Foundation
import Observation
import UIKit

enum DeviceSessionPhase: Equatable {
    case idle
    case openingTunnel
    case discovering
    case connecting
    case active(LocationTarget)
    case stopping
    case failed(String)
}

enum ActiveLocationUpdateResult: Equatable {
    case unavailable
    case updated
    case failed
}

/// WLOC MITM 位置会话：唯一的位置模拟路径。
///
/// 只负责三件事：
/// 1. 通过本机隧道 + Go 代理（CVE-2026-114015 畸形证书链）下发/更新目标坐标；
/// 2. 用 CoreLocation 判断模拟位置是否已被系统采用；
/// 3. 未生效或停止后真实定位未恢复时，在后台自动刷新（iOS 26+ 持续任务 / 画中画
///    续命期间持续 pulse 定位强制重查），全程无需用户操作；自动刷新失败才兜底
///    用实时活动引导手动关闭定位服务 10 秒。
@MainActor
@Observable
final class LocalDeviceSessionCoordinator {
    private(set) var phase: DeviceSessionPhase = .idle {
        didSet { onPhaseChange?(phase) }
    }
    var onPhaseChange: ((DeviceSessionPhase) -> Void)?

    /// 下发坐标时施加的随机扰动半径（米），0 表示关闭。
    var jitterRadiusMetres: Double = 0

    /// WLOC 会话是否正在运行。
    var isWlocSessionActive: Bool { wlocSessionActive }
    /// WLOC 模拟位置是否已被 CoreLocation 确认。
    private(set) var wlocLocationConfirmed = false
    /// 等待系统采用超时，需要引导刷新定位服务。
    private(set) var wlocNeedsLocationRefresh = false
    /// 停止模拟后正在等待真实定位恢复。
    private(set) var wlocRestoringRealLocation = false
    /// 停止模拟后系统仍缓存模拟位置，需要刷新定位服务。
    private(set) var wlocNeedsRestoreRefresh = false
    /// 真实定位刚恢复时的短暂提示。
    private(set) var wlocRealLocationRestoredNotice = false

    private var wlocSessionActive = false
    private var wlocCurrentTarget: WlocMitmTarget?
    private var wlocSelectedName = "目标位置"
    private var wlocLastSpoofedTarget: WlocMitmTarget?
    private var wlocLastSpoofedName = ""

    private enum WlocRefreshGuideMode { case lock, restore }
    private var wlocRefreshGuideMode: WlocRefreshGuideMode?
    private var wlocLocationRefreshGuideActive: Bool { wlocRefreshGuideMode == .lock }
    private var wlocRefreshSawDisabled = false
    private let wlocLocationMonitor = LiveCoreLocationMonitor()

    private var wlocWatchdogTask: Task<Void, Never>?
    private var wlocGuideArmExpiryTask: Task<Void, Never>?
    private var wlocRestoreWatchdogTask: Task<Void, Never>?
    private var wlocRestoreNoticeTask: Task<Void, Never>?
    private var wlocRefreshCountdownTask: Task<Void, Never>?
    private var wlocPostRefreshTask: Task<Void, Never>?

    private var cancellationRequested = false
    private var workerIsRunning = false

    /// 后台自动刷新定位是否正在进行（iOS 26+ 持续任务 / 画中画）。
    private(set) var autoRefreshRunning = false

    /// 普通后台任务，位置会话期间兜底维持约三十秒（主保活是 BackgroundKeepAlive）。
    private var legacyBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var holdsBackgroundKeepAlive = false

    var isBusy: Bool {
        switch phase {
        case .openingTunnel, .discovering, .connecting, .stopping:
            true
        case .idle, .active, .failed:
            false
        }
    }

    // MARK: - 会话入口

    func startVirtual(target: LocationTarget) {
        guard !workerIsRunning, !isBusy else { return }
        startWloc(target: target)
    }

    private func startWloc(target: LocationTarget) {
#if targetEnvironment(simulator)
        phase = .failed("启动位置模拟需要真机 iPhone。")
#else
        guard WlocCompatibility.isVulnerable else {
            phase = .failed(WlocCompatibility.unsupportedMessage)
            return
        }
        guard LocalTunnelController.isBundled else {
            phase = .failed("当前安装包不包含 WlocTunnel 扩展，无法启动 WLOC 本机代理。")
            return
        }
        cancelWlocRestoreMonitoringForNewSession()
        cancellationRequested = false
        wlocSessionActive = true
        wlocLocationConfirmed = false
        wlocNeedsLocationRefresh = false
        wlocRefreshGuideMode = nil
        wlocRefreshSawDisabled = false
        phase = .openingTunnel
        beginLegacyBackgroundTask()
        acquireBackgroundKeepAlive()

        let proxyTarget = wlocMitmTarget(for: target)
        wlocCurrentTarget = proxyTarget
        wlocSelectedName = target.name
        wlocLastSpoofedTarget = proxyTarget
        wlocLastSpoofedName = target.name

        Task { @MainActor [weak self] in
            let ok = await LocalTunnelController.shared.startWloc(target: proxyTarget)
            guard let self else { return }
            if self.cancellationRequested {
                LocalTunnelController.shared.stopIfStartedForSession()
                self.stopWlocMonitoring()
                self.wlocSessionActive = false
                self.workerIsRunning = false
                self.finishBackgroundTask()
                self.releaseBackgroundKeepAlive()
                if self.phase != .idle { self.phase = .idle }
                return
            }
            if ok {
                self.workerIsRunning = true
                self.phase = .active(target)
                self.beginWlocMonitoring()
            } else {
                LocalTunnelController.shared.stopIfStartedForSession()
                self.stopWlocMonitoring()
                self.wlocSessionActive = false
                self.finishBackgroundTask()
                self.releaseBackgroundKeepAlive()
                if case .failed(let reason) = LocalTunnelController.shared.status {
                    self.phase = .failed(reason)
                } else {
                    self.phase = .failed("无法启动 WLOC 本机隧道，请确认已授予 VPN/网络扩展权限。")
                }
            }
        }
#endif
    }

    private func wlocMitmTarget(for target: LocationTarget) -> WlocMitmTarget {
        let converted = CoordinateConverter.coordinateForDevice(
            latitude: target.latitude,
            longitude: target.longitude
        )
        let coordinate = LocationJitter.apply(
            to: CLLocationCoordinate2D(latitude: converted.latitude, longitude: converted.longitude),
            radiusMetres: jitterRadiusMetres
        )
        return WlocMitmTarget(
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
    }

    @discardableResult
    func updateLocation(_ target: LocationTarget) -> ActiveLocationUpdateResult {
        guard workerIsRunning, case .active = phase, wlocSessionActive else { return .unavailable }
        let mitmTarget = wlocMitmTarget(for: target)
        wlocCurrentTarget = mitmTarget
        wlocSelectedName = target.name
        wlocLastSpoofedTarget = mitmTarget
        wlocLastSpoofedName = target.name
        LocalTunnelController.shared.updateWlocTarget(mitmTarget)
        phase = .active(target)
        wlocLocationConfirmed = false
        wlocNeedsLocationRefresh = false
        scheduleWlocWatchdog()
        wlocLocationMonitor.pulseForAccessoryLock(requestSingleFix: true)
        if !wlocLocationRefreshGuideActive {
            LocationActivityController.shared.refresh(LiveActivityInput(
                placeName: target.name,
                latitude: target.latitude,
                longitude: target.longitude,
                movement: nil
            ))
        }
        return .updated
    }

    func stop() {
        if wlocSessionActive {
            let lastTarget = wlocCurrentTarget
            let lastName = wlocSelectedName
            cancellationRequested = true
            stopWlocMonitoring()
            wlocSessionActive = false
            workerIsRunning = false
            finishBackgroundTask()
            releaseBackgroundKeepAlive()
            LocalTunnelController.shared.stopIfStartedForSession()
            phase = .idle
            if let lastTarget {
                wlocLastSpoofedTarget = lastTarget
                wlocLastSpoofedName = lastName
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    guard let self, !self.wlocSessionActive, self.wlocLastSpoofedTarget != nil else { return }
                    self.beginWlocRestoreMonitoring()
                }
            }
            return
        }
        if case .failed = phase {
            LocalTunnelController.shared.stopIfStartedForSession()
            phase = .idle
        } else if phase != .idle {
            phase = .idle
        }
    }

    func reset() {
        stop()
        cancelWlocRestoreMonitoringForNewSession()
    }

    /// 用户点刷新按钮 / 灵动岛链接：按当前状态在后台自动刷新「模拟定位」或「真实定位」。
    func launchWlocLocationRefresh() {
        if wlocRestoringRealLocation || wlocNeedsRestoreRefresh {
            startAutoRefresh(mode: .restore)
        } else {
            startAutoRefresh(mode: .lock)
        }
    }

    // MARK: - 后台自动刷新定位

    /// 后台把刷新跑完：续命载体（iOS 26+ 持续任务，否则画中画）期间持续 pulse 定位，
    /// 强制系统重查 gs-loc。全程无需用户操作；跑完没生效才兜底手动引导。
    private func startAutoRefresh(mode: WlocRefreshGuideMode) {
        guard !autoRefreshRunning else { return }
        switch mode {
        case .lock:
            guard wlocSessionActive else { return }
        case .restore:
            guard wlocRestoringRealLocation || wlocNeedsRestoreRefresh || wlocLastSpoofedTarget != nil else { return }
        }
        autoRefreshRunning = true
        // 自动刷新接管：停掉看门狗与手动引导的残留状态。
        wlocWatchdogTask?.cancel(); wlocWatchdogTask = nil
        wlocRestoreWatchdogTask?.cancel(); wlocRestoreWatchdogTask = nil
        wlocGuideArmExpiryTask?.cancel(); wlocGuideArmExpiryTask = nil
        wlocRefreshGuideMode = nil

        if mode == .restore {
            wlocRestoringRealLocation = true
            wlocNeedsRestoreRefresh = false
            wlocRealLocationRestoredNotice = false
            startWlocRestoreMonitorIfNeeded()
        }

        let title = mode == .lock ? "正在刷新定位" : "正在恢复真实定位"
        let subtitle = mode == .lock ? wlocSelectedName : "切回本机真实定位"

        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await LocationRefreshRunner.shared.run(title: title, subtitle: subtitle) { report in
                await self.performAutoRefreshLoop(mode: mode, report: report)
            }
            self.autoRefreshRunning = false
            if ok {
                if mode == .lock {
                    self.wlocNeedsLocationRefresh = false
                } else {
                    self.wlocNeedsRestoreRefresh = false
                }
            } else if self.autoRefreshContextAlive(mode) {
                // 自动刷新没成、且会话仍在：兜底回到手动关闭定位服务的引导。
                self.launchWlocRefreshGuide(mode: mode)
            }
        }
    }

    /// 自动刷新主循环：持续 pulse 并等待确认，最长约 15 秒。
    private func performAutoRefreshLoop(
        mode: WlocRefreshGuideMode,
        report: @escaping (Double, String) -> Void
    ) async -> Bool {
        let totalSeconds = 15.0
        let tick = 1.2
        var elapsed = 0.0
        if !wlocLocationMonitor.isMonitoring {
            wlocLocationMonitor.requestAndStart()
        }
        while elapsed < totalSeconds {
            if isAutoRefreshConfirmed(mode) {
                report(1.0, mode == .lock ? "定位已生效" : "真实定位已恢复")
                return true
            }
            guard autoRefreshContextAlive(mode) else { return false }
            if mode == .lock, let target = wlocCurrentTarget {
                LocalTunnelController.shared.updateWlocTarget(target)
            }
            wlocLocationMonitor.pulseForAccessoryLock(requestSingleFix: true)
            report(min(0.92, elapsed / totalSeconds), "正在刷新定位…")
            try? await Task.sleep(nanoseconds: UInt64(tick * 1_000_000_000))
            elapsed += tick
        }
        let ok = isAutoRefreshConfirmed(mode)
        if ok { report(1.0, mode == .lock ? "定位已生效" : "真实定位已恢复") }
        return ok
    }

    private func isAutoRefreshConfirmed(_ mode: WlocRefreshGuideMode) -> Bool {
        switch mode {
        case .lock:
            return wlocLocationConfirmed
        case .restore:
            return wlocRealLocationRestoredNotice
                || (!wlocRestoringRealLocation && !wlocNeedsRestoreRefresh && wlocLastSpoofedTarget != nil)
        }
    }

    /// 自动刷新的上下文是否仍然有效（会话/恢复还在进行）。
    private func autoRefreshContextAlive(_ mode: WlocRefreshGuideMode) -> Bool {
        switch mode {
        case .lock:
            return wlocSessionActive
        case .restore:
            return wlocRestoringRealLocation
        }
    }

    // MARK: - 模拟定位生效判断

    private func beginWlocMonitoring() {
        wlocLocationMonitor.onTelemetry = { [weak self] telemetry in
            self?.evaluateWlocConfirmation(telemetry)
        }
        wlocLocationMonitor.onAuthorizationChange = { [weak self] status in
            self?.handleWlocAuthorizationChange(status)
        }
        wlocLocationMonitor.onFailure = { [weak self] code in
            if code == .denied {
                self?.handleWlocAuthorizationChange(.denied)
            }
        }
        wlocLocationConfirmed = false
        wlocNeedsLocationRefresh = false
        wlocRefreshGuideMode = nil
        wlocRefreshSawDisabled = false
        wlocLocationMonitor.requestAndStart()
        scheduleWlocWatchdog()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, self.wlocSessionActive, !self.wlocLocationConfirmed else { return }
            self.wlocLocationMonitor.pulseForAccessoryLock(requestSingleFix: true)
        }
    }

    private func stopWlocMonitoring() {
        wlocWatchdogTask?.cancel()
        wlocWatchdogTask = nil
        wlocGuideArmExpiryTask?.cancel()
        wlocGuideArmExpiryTask = nil
        wlocRefreshCountdownTask?.cancel()
        wlocRefreshCountdownTask = nil
        wlocPostRefreshTask?.cancel()
        wlocPostRefreshTask = nil
        wlocLocationMonitor.stop()
        wlocLocationMonitor.onTelemetry = nil
        wlocLocationMonitor.onAuthorizationChange = nil
        wlocLocationMonitor.onFailure = nil
        wlocLocationConfirmed = false
        wlocNeedsLocationRefresh = false
        wlocCurrentTarget = nil
        if wlocRefreshGuideMode == .lock {
            wlocRefreshGuideMode = nil
        }
    }

    private func evaluateWlocConfirmation(_ telemetry: LiveLocationTelemetry) {
        guard wlocSessionActive, let target = wlocCurrentTarget else { return }
        let expected = CLLocation(latitude: target.latitude, longitude: target.longitude)
        let actual = CLLocation(latitude: telemetry.latitude, longitude: telemetry.longitude)
        let confirmed = expected.distance(from: actual) <= 500
        guard confirmed != wlocLocationConfirmed else { return }
        wlocLocationConfirmed = confirmed
        guard confirmed else { return }
        wlocNeedsLocationRefresh = false
        wlocWatchdogTask?.cancel()
        wlocWatchdogTask = nil
        wlocPostRefreshTask?.cancel()
        wlocPostRefreshTask = nil
        if wlocLocationRefreshGuideActive {
            wlocGuideArmExpiryTask?.cancel()
            wlocGuideArmExpiryTask = nil
            wlocRefreshCountdownTask?.cancel()
            wlocRefreshCountdownTask = nil
            wlocRefreshGuideMode = nil
            LocationActivityController.shared.finishRefreshGuide(
                succeeded: true,
                message: "已锁定「\(wlocSelectedName)」，可返回任意 App 使用",
                headline: "WLOC 定位已生效",
                restore: wlocRestoreLiveActivityInput
            )
        } else if let input = wlocRestoreLiveActivityInput {
            LocationActivityController.shared.refresh(input)
        }
    }

    /// 等待系统采用 WLOC 响应；两轮点拨后仍未确认就提示用户刷新定位服务。
    private func scheduleWlocWatchdog() {
        wlocWatchdogTask?.cancel()
        wlocWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled, let self, self.wlocSessionActive else { return }
            if self.wlocLocationConfirmed { return }
            if let target = self.wlocCurrentTarget {
                LocalTunnelController.shared.updateWlocTarget(target)
            }
            self.wlocLocationMonitor.pulseForAccessoryLock(requestSingleFix: true)
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled, self.wlocSessionActive else { return }
            if self.wlocLocationConfirmed { return }
            if let target = self.wlocCurrentTarget {
                LocalTunnelController.shared.updateWlocTarget(target)
            }
            self.wlocLocationMonitor.pulseForAccessoryLock(requestSingleFix: true)
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, self.wlocSessionActive else { return }
            if !self.wlocLocationConfirmed {
                self.wlocNeedsLocationRefresh = true
                self.startAutoRefresh(mode: .lock)
            }
        }
    }

    private var wlocRestoreLiveActivityInput: LiveActivityInput? {
        guard let target = wlocCurrentTarget else { return nil }
        return LiveActivityInput(
            placeName: wlocSelectedName,
            latitude: target.latitude,
            longitude: target.longitude,
            movement: nil
        )
    }

    // MARK: - 灵动岛定位服务刷新引导

    private func launchWlocRefreshGuide(mode: WlocRefreshGuideMode) {
        switch mode {
        case .lock:
            guard wlocSessionActive else { return }
        case .restore:
            guard wlocRestoringRealLocation || wlocNeedsRestoreRefresh || wlocLastSpoofedTarget != nil else { return }
        }
        wlocWatchdogTask?.cancel()
        wlocWatchdogTask = nil
        wlocRestoreWatchdogTask?.cancel()
        wlocRestoreWatchdogTask = nil
        wlocPostRefreshTask?.cancel()
        wlocPostRefreshTask = nil
        armWlocRefreshGuide(mode: mode)
        if mode == .lock {
            wlocNeedsLocationRefresh = false
        } else {
            wlocNeedsRestoreRefresh = false
            wlocRestoringRealLocation = true
            startWlocRestoreMonitorIfNeeded()
        }
        LocationActivityController.shared.showRefreshGuide(
            step: 1,
            headline: "① 关闭「定位服务」",
            subtitle: "关闭后自动开始 10 秒倒计时，结束后再重新打开"
        )
        wlocLocationMonitor.pulseForAccessoryLock(requestSingleFix: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.wlocRefreshGuideMode == mode else { return }
            self.openWlocLocationServicesSettings()
        }
    }

    /// 进入「等待用户去设置关闭定位服务」状态；45 秒内没有操作则自动解除，
    /// 避免残留状态在用户以后正常开关定位服务时误触发倒计时。
    private func armWlocRefreshGuide(mode: WlocRefreshGuideMode) {
        wlocRefreshGuideMode = mode
        wlocRefreshSawDisabled = false
        wlocGuideArmExpiryTask?.cancel()
        wlocGuideArmExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.wlocRefreshGuideMode == mode {
                self.wlocRefreshGuideMode = nil
                self.wlocRefreshSawDisabled = false
            }
        }
    }

    private func handleWlocAuthorizationChange(_ status: CLAuthorizationStatus) {
        guard wlocSessionActive || wlocRestoringRealLocation || wlocNeedsRestoreRefresh else { return }
        switch status {
        case .denied, .restricted:
            if wlocSessionActive { wlocLocationConfirmed = false }
            if wlocRefreshGuideMode != nil && !wlocRefreshSawDisabled {
                wlocRefreshSawDisabled = true
                startWlocRefreshCountdown()
            }
        case .authorizedAlways, .authorizedWhenInUse:
            if let mode = wlocRefreshGuideMode, wlocRefreshSawDisabled {
                wlocRefreshCountdownTask?.cancel()
                wlocRefreshCountdownTask = nil
                LocationActivityController.shared.showRefreshGuide(
                    step: 3,
                    headline: "③ 已重新打开定位服务",
                    subtitle: mode == .lock ? "正在确认 WLOC 定位，请稍候…" : "正在确认真实定位是否恢复，请稍候…"
                )
                wlocLocationMonitor.pulseForAccessoryLock(requestSingleFix: true)
                scheduleWlocPostRefreshVerification(mode: mode)
            }
        default:
            break
        }
    }

    private func startWlocRefreshCountdown() {
        wlocGuideArmExpiryTask?.cancel()
        wlocGuideArmExpiryTask = nil
        wlocRefreshCountdownTask?.cancel()
        wlocRefreshCountdownTask = Task { @MainActor [weak self] in
            for remaining in stride(from: 10, through: 1, by: -1) {
                guard !Task.isCancelled, let self, self.wlocRefreshGuideMode != nil else { return }
                LocationActivityController.shared.showRefreshGuide(
                    step: 2,
                    headline: "② 正在清空系统定位缓存",
                    subtitle: "请保持「定位服务」关闭，倒计时结束后再打开",
                    countdown: remaining
                )
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard !Task.isCancelled, let self, let mode = self.wlocRefreshGuideMode else { return }
            LocationActivityController.shared.showRefreshGuide(
                step: 3,
                headline: "③ 请重新打开「定位服务」",
                subtitle: mode == .lock
                    ? "打开后会自动确认 WLOC 定位是否生效"
                    : "打开后会自动确认真实定位是否恢复"
            )
        }
    }

    private func scheduleWlocPostRefreshVerification(mode: WlocRefreshGuideMode) {
        wlocPostRefreshTask?.cancel()
        wlocPostRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, let self else { return }
            switch mode {
            case .lock:
                guard self.wlocSessionActive else { return }
                if self.wlocLocationConfirmed { return }
                self.wlocNeedsLocationRefresh = true
                self.armWlocRefreshGuide(mode: .lock)
                LocationActivityController.shared.finishRefreshGuide(
                    succeeded: false,
                    message: "仍未确认模拟位置生效，请再试一次或重启手机。",
                    headline: "WLOC 定位尚未生效",
                    restore: self.wlocRestoreLiveActivityInput
                )
            case .restore:
                guard self.wlocRestoringRealLocation else { return }
                self.finishWlocRestore(success: false)
            }
        }
    }

    // MARK: - 停止模拟后的真实定位恢复检测

    private func startWlocRestoreMonitorIfNeeded() {
        guard wlocLastSpoofedTarget != nil else { return }
        wlocLocationMonitor.onTelemetry = { [weak self] telemetry in
            self?.evaluateWlocRestore(telemetry)
        }
        wlocLocationMonitor.onAuthorizationChange = { [weak self] status in
            self?.handleWlocAuthorizationChange(status)
        }
        wlocLocationMonitor.onFailure = { [weak self] code in
            if code == .denied {
                self?.handleWlocAuthorizationChange(.denied)
            }
        }
        if !wlocLocationMonitor.isMonitoring {
            wlocLocationMonitor.requestAndStart()
        }
    }

    private func beginWlocRestoreMonitoring() {
        guard let target = wlocLastSpoofedTarget else { return }
        wlocRestoringRealLocation = true
        wlocNeedsRestoreRefresh = false
        wlocRealLocationRestoredNotice = false
        wlocRestoreNoticeTask?.cancel()
        wlocRestoreNoticeTask = nil
        wlocLocationMonitor.stop()
        startWlocRestoreMonitorIfNeeded()
        wlocLocationMonitor.pulseForAccessoryLock(requestSingleFix: true)
        scheduleWlocRestoreWatchdog(target: target)
    }

    private func scheduleWlocRestoreWatchdog(target: WlocMitmTarget) {
        wlocRestoreWatchdogTask?.cancel()
        wlocRestoreWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self, self.wlocRestoringRealLocation else { return }
            self.wlocLocationMonitor.pulseForAccessoryLock(requestSingleFix: true)
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, self.wlocRestoringRealLocation else { return }
            self.wlocLocationMonitor.pulseForAccessoryLock(requestSingleFix: true)
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, self.wlocRestoringRealLocation else { return }
            self.startAutoRefresh(mode: .restore)
        }
    }

    private func evaluateWlocRestore(_ telemetry: LiveLocationTelemetry) {
        guard wlocRestoringRealLocation, let spoofed = wlocLastSpoofedTarget else { return }
        // 只认新回报的定位，避免拿停止前的缓存值误判。
        guard abs(telemetry.timestamp.timeIntervalSinceNow) < 15 else { return }
        let spoofedLocation = CLLocation(latitude: spoofed.latitude, longitude: spoofed.longitude)
        let actual = CLLocation(latitude: telemetry.latitude, longitude: telemetry.longitude)
        if spoofedLocation.distance(from: actual) > 500 {
            finishWlocRestore(success: true)
        }
    }

    private func finishWlocRestore(success: Bool) {
        let wasGuide = wlocRefreshGuideMode == .restore
        wlocRestoringRealLocation = false
        wlocNeedsRestoreRefresh = !success
        wlocRestoreWatchdogTask?.cancel()
        wlocRestoreWatchdogTask = nil
        wlocPostRefreshTask?.cancel()
        wlocPostRefreshTask = nil
        if success {
            wlocRealLocationRestoredNotice = true
            wlocRestoreNoticeTask?.cancel()
            wlocRestoreNoticeTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled else { return }
                self?.wlocRealLocationRestoredNotice = false
            }
            stopWlocRestoreMonitorOnly()
            if wasGuide {
                wlocGuideArmExpiryTask?.cancel()
                wlocGuideArmExpiryTask = nil
                wlocRefreshGuideMode = nil
                wlocRefreshCountdownTask?.cancel()
                wlocRefreshCountdownTask = nil
                LocationActivityController.shared.finishRefreshGuide(
                    succeeded: true,
                    message: "已切回本机真实定位，可返回任意 App 使用",
                    headline: "真实定位已恢复",
                    restore: nil
                )
            }
        } else if wasGuide {
            // 失败后保持监控与引导就绪，用户可直接从灵动岛「重试刷新」或面板按钮再次尝试。
            wlocRestoringRealLocation = true
            wlocNeedsRestoreRefresh = true
            armWlocRefreshGuide(mode: .restore)
            wlocRefreshCountdownTask?.cancel()
            wlocRefreshCountdownTask = nil
            LocationActivityController.shared.finishRefreshGuide(
                succeeded: false,
                message: "仍未确认真实定位恢复，请再试一次或重启手机。",
                headline: "真实定位尚未恢复",
                restore: nil
            )
        }
    }

    private func stopWlocRestoreMonitorOnly() {
        wlocLocationMonitor.stop()
        wlocLocationMonitor.onTelemetry = nil
        wlocLocationMonitor.onAuthorizationChange = nil
        wlocLocationMonitor.onFailure = nil
    }

    private func cancelWlocRestoreMonitoringForNewSession() {
        wlocGuideArmExpiryTask?.cancel()
        wlocGuideArmExpiryTask = nil
        wlocRestoreWatchdogTask?.cancel()
        wlocRestoreWatchdogTask = nil
        wlocRestoreNoticeTask?.cancel()
        wlocRestoreNoticeTask = nil
        wlocRefreshCountdownTask?.cancel()
        wlocRefreshCountdownTask = nil
        wlocPostRefreshTask?.cancel()
        wlocPostRefreshTask = nil
        wlocRestoringRealLocation = false
        wlocNeedsRestoreRefresh = false
        wlocRealLocationRestoredNotice = false
        if wlocRefreshGuideMode == .restore {
            wlocRefreshGuideMode = nil
        }
        stopWlocRestoreMonitorOnly()
    }

    // MARK: - 后台任务与保活

    private func beginLegacyBackgroundTask() {
        endLegacyBackgroundTask()
        legacyBackgroundTaskID = UIApplication.shared.beginBackgroundTask(
            withName: "wloc.location"
        ) { [weak self] in
            Task { @MainActor in
                self?.endLegacyBackgroundTask()
            }
        }
    }

    private func endLegacyBackgroundTask() {
        guard legacyBackgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(legacyBackgroundTaskID)
        legacyBackgroundTaskID = .invalid
    }

    private func finishBackgroundTask() {
        endLegacyBackgroundTask()
    }

    private func acquireBackgroundKeepAlive() {
        guard !holdsBackgroundKeepAlive else { return }
        holdsBackgroundKeepAlive = true
        BackgroundKeepAlive.shared.acquire()
    }

    private func releaseBackgroundKeepAlive() {
        guard holdsBackgroundKeepAlive else { return }
        holdsBackgroundKeepAlive = false
        BackgroundKeepAlive.shared.release()
    }

    private func openWlocLocationServicesSettings() {
        let candidates = [
            "prefs:root=Privacy&path=LOCATION",
            "App-Prefs:Privacy&path=LOCATION",
            UIApplication.openSettingsURLString,
        ]
        openFirstSupportedWlocURL(candidates)
    }

    private func openFirstSupportedWlocURL(_ strings: [String], index: Int = 0) {
        guard index < strings.count, let url = URL(string: strings[index]) else { return }
        UIApplication.shared.open(url, options: [:]) { [weak self] success in
            if !success {
                Task { @MainActor in
                    self?.openFirstSupportedWlocURL(strings, index: index + 1)
                }
            }
        }
    }
}
