import Foundation
import Observation

@MainActor
@Observable
final class PlayerSurfaceModel {
    var currentTime: Double = 0
    var duration: Double = 0
    var bufferedTime: Double = 0
    var isPlaying = false
    private(set) var wantsPlaying = false
    private(set) var corePaused = false
    var isPaused: Bool { corePaused || !isPlaying }
    private(set) var coreIdle = false
    private static let stallDebounceSnapshots = 3
    @ObservationIgnored private var consecutiveIdleSnapshots = 0
    private(set) var debouncedCoreIdle = false
    var isStalled: Bool { wantsPlaying && !corePaused && debouncedCoreIdle }
    var isReady = false
    var hasFirstFrame = false
    @ObservationIgnored var onPlaybackStarted: (() -> Void)?
    private var didReportPlaybackStarted = false
    private(set) var hasStartedPlayback = false
    private(set) var downloadSpeed: Double = 0
    private static let seekDebounceSnapshots = 2
    @ObservationIgnored private var consecutiveSeekingSnapshots = 0
    private(set) var isSeeking = false
    private var lastCorePaused = false
    private var lastCoreIdle = false
    private var bufferedRefreshTick = 0
    private(set) var loadPhase: MPVLoadPhase = .idle

    var isLoadingFirstFrame: Bool {
        switch loadPhase {
        case .opening, .awaitingFirstFrame:
            if hasFirstFrame, corePaused { return false }
            return true
        case .idle, .playing:
            return false
        }
    }
    var errorMessage: String?
    var videoSize: CGSize = .zero

    @ObservationIgnored weak var engine: MPVEngine?

    func attach(engine newEngine: MPVEngine?) {
        guard engine !== newEngine else { return }
        activeLoadID = 0
        engine = newEngine
        if let newEngine {
            newEngine.setVolume(volume)
            newEngine.setMuted(isMuted)
        }
    }

    func detach(engine oldEngine: MPVEngine?) {
        guard let oldEngine, engine === oldEngine else { return }
        activeLoadID = 0
        engine = nil
    }

    #if os(iOS)
    @ObservationIgnored weak var danmakuOverlay: DanmakuOverlayView?
    #endif

    var desiredRate: Float = 1.0
    var volume: Double = 1.0
    var isMuted: Bool = false
    private var volumeBeforeMute: Double = 1.0

    var pendingResumeTime: Double?

    @ObservationIgnored var onFinish: (@MainActor (PlayerSurfaceModel) -> Void)?
    @ObservationIgnored var onRecoverFromStall: (@MainActor (Double) -> Bool)?
    @ObservationIgnored var onBeginPinnedTransition: (@MainActor (CGSize) -> Void)?
    @ObservationIgnored var onCancelFullscreenTransition: (@MainActor () -> Void)?
    @ObservationIgnored private var lastRealProgressAt: TimeInterval = 0
    @ObservationIgnored private var lastRealProgressTime = 0.0
    @ObservationIgnored private var lastRecoveryRequestAt: TimeInterval = 0
    @ObservationIgnored private var recoveryRequestCount = 0
    @ObservationIgnored private var recoveryLatchArmed = false
    @ObservationIgnored private var recoveryBaselineTime = 0.0
    @ObservationIgnored private var ignoreProgressAfterSeek = false
    @ObservationIgnored private var activeLoadID: UInt64 = 0
    private static let stallRecoveryDelay: TimeInterval = 8
    private static let stallRecoveryCooldown: TimeInterval = 20
    private static let stallRecoveryLimit = 3
    @ObservationIgnored
    var nowProvider: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    private var autoPlayPending = false

    private var finishReported = false

    var toastMessage: String?

    var hudToastMessage: String?

    @ObservationIgnored var onPlayStateBroadcast: ((_ isPaused: Bool, _ position: Double, _ isSeek: Bool) -> Void)?

    func play() {
        autoPlayPending = false
        wantsPlaying = true
        engine?.play()
        isPlaying = true
        applyDesiredRate()
        onPlayStateBroadcast?(false, currentTime, false)
    }

    func pause() {
        autoPlayPending = false
        wantsPlaying = false
        engine?.pause()
        isPlaying = false
        onPlayStateBroadcast?(true, currentTime, false)
    }

    func setRenderingLocked(_ locked: Bool) {
        engine?.setRenderingLocked(locked)
    }

    func captureFrame() async -> (url: URL?, note: String) {
        guard let engine else { return (nil, "截图失败：播放器还没准备好") }
        return await engine.captureFrameToFile()
    }

    func togglePlay() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func seek(to time: Double) {
        guard time.isFinite, time >= 0 else { return }
        noteSeekDiscontinuity(to: time)
        onPlaybackDiscontinuity?(time, corePaused)
        engine?.seek(to: time)
        currentTime = time
        onPlayStateBroadcast?(corePaused, time, true)
    }

    private func noteSeekDiscontinuity(to time: Double) {
        lastRealProgressAt = nowProvider()
        lastRealProgressTime = time
        recoveryBaselineTime = time
        ignoreProgressAfterSeek = true
    }

    func setPlaybackRate(_ rate: Float) {
        guard rate.isFinite, rate > 0 else { return }
        desiredRate = rate
        engine?.setSpeed(rate)
    }

    func setVolume(_ value: Double) {
        guard value.isFinite else { return }
        let clamped = min(max(value, 0), 1)
        volume = clamped
        if clamped > 0.001 {
            volumeBeforeMute = clamped
            if isMuted {
                isMuted = false
                engine?.setMuted(false)
            }
        }
        engine?.setVolume(clamped)
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        engine?.setMuted(muted)
    }

    func toggleMute() {
        if isMuted || volume <= 0.001 {
            isMuted = false
            if volume <= 0.001 {
                volume = max(0.1, volumeBeforeMute)
                engine?.setVolume(volume)
            }
            engine?.setMuted(false)
        } else {
            volumeBeforeMute = volume
            isMuted = true
            engine?.setMuted(true)
        }
    }

    private func applyDesiredRate() {
        guard isPlaying else { return }
        engine?.setSpeed(desiredRate)
    }

    func skipForward(seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        let target = duration > 0
            ? min(duration, currentTime + seconds)
            : currentTime + seconds
        seek(to: target)
    }

    func refreshBufferedTime() {
        guard let engine else { return }
        if engine.isLocalFile {
            if duration > 0 { bufferedTime = duration }
            return
        }
        let value = engine.playableTime
        guard value.isFinite, value > 0 else { return }
        bufferedTime = value
    }

    func playbackInfo() -> PlaybackInfo? {
        engine?.playbackInfo()
    }

    func appliedShaderCount() -> Int {
        engine?.appliedShaderCount() ?? 0
    }

    func stop() {
        engine?.stop()
        engine = nil
        isPlaying = false
        wantsPlaying = false
    }

    func markWantsPlaying() {
        wantsPlaying = true
    }

    @ObservationIgnored var onPlaybackDiscontinuity: (@MainActor (Double, Bool) -> Void)?

    @inline(__always)
    private func setIfChanged<Value: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<PlayerSurfaceModel, Value>,
        to newValue: Value
    ) {
        if self[keyPath: keyPath] != newValue {
            self[keyPath: keyPath] = newValue
        }
    }

    func handle(snapshot: MPVSnapshot) {
        if snapshot.loadID != activeLoadID {
            activeLoadID = snapshot.loadID
            bufferedRefreshTick = 0
            consecutiveIdleSnapshots = 0
            setIfChanged(\.debouncedCoreIdle, to: false)
            consecutiveSeekingSnapshots = 0
            setIfChanged(\.isSeeking, to: false)
            setIfChanged(\.hasFirstFrame, to: false)
            setIfChanged(\.hasStartedPlayback, to: false)
            didReportPlaybackStarted = false
            setIfChanged(\.isReady, to: false)
            setIfChanged(\.loadPhase, to: .opening)
            autoPlayPending = wantsPlaying
        }
        let clampedTime = max(0, snapshot.time)
        if abs(currentTime - clampedTime) >= 0.05 || (clampedTime == 0 && currentTime != 0) {
            currentTime = clampedTime
        }
        if snapshot.duration.isFinite, snapshot.duration > 0,
           abs(duration - snapshot.duration) >= 0.1 {
            duration = snapshot.duration
        }
        setIfChanged(\.corePaused, to: snapshot.isPaused)
        if snapshot.isSeeking {
            consecutiveSeekingSnapshots &+= 1
        } else {
            consecutiveSeekingSnapshots = 0
        }
        setIfChanged(\.isSeeking, to: consecutiveSeekingSnapshots >= Self.seekDebounceSnapshots)
        if snapshot.isPaused != lastCorePaused || snapshot.isIdle != lastCoreIdle {
            KazumiLogBuffer.player(
                "内核：暂停=\(snapshot.isPaused ? "是" : "否") 空闲=\(snapshot.isIdle ? "是" : "否") t=\(snapshot.time)"
            )
            lastCorePaused = snapshot.isPaused
            lastCoreIdle = snapshot.isIdle
        }
        if snapshot.loadPhase != loadPhase {
            KazumiLogBuffer.player("相位 \(loadPhase) → \(snapshot.loadPhase) t=\(snapshot.time)")
            if snapshot.loadPhase == .opening {
                setIfChanged(\.hasFirstFrame, to: false)
                setIfChanged(\.hasStartedPlayback, to: false)
                didReportPlaybackStarted = false
            }
            loadPhase = snapshot.loadPhase
        }
        if !hasFirstFrame, snapshot.loadPhase == .playing, snapshot.freshVideoParams {
            hasFirstFrame = true
        }
        let nextDownloadSpeed: Double
        if snapshot.downloadSpeed > 0 {
            nextDownloadSpeed = downloadSpeed > 0
                ? downloadSpeed * 0.6 + snapshot.downloadSpeed * 0.4
                : snapshot.downloadSpeed
        } else {
            nextDownloadSpeed = 0
        }
        if abs(downloadSpeed - nextDownloadSpeed) >= 1 || (nextDownloadSpeed == 0 && downloadSpeed != 0) {
            downloadSpeed = nextDownloadSpeed
        }
        if hasFirstFrame, snapshot.time > 0.15 {
            setIfChanged(\.hasStartedPlayback, to: true)
            if !didReportPlaybackStarted {
                didReportPlaybackStarted = true
                KazumiLogBuffer.player(
                    "起播稳定 t=\(snapshot.time) 回调=\(onPlaybackStarted == nil ? "没有" : "在")"
                )
                onPlaybackStarted?()
            }
        }
        let coreRunning = !snapshot.isPaused && !snapshot.isIdle
        let nextIsPlaying: Bool
        if coreRunning {
            nextIsPlaying = true
        } else if snapshot.isPaused {
            nextIsPlaying = false
        } else {
            nextIsPlaying = wantsPlaying
        }
        setIfChanged(\.isPlaying, to: nextIsPlaying)
        setIfChanged(\.coreIdle, to: snapshot.isIdle)
        if snapshot.isIdle, wantsPlaying, !snapshot.isPaused, !snapshot.isSeeking {
            consecutiveIdleSnapshots &+= 1
        } else {
            consecutiveIdleSnapshots = 0
        }
        setIfChanged(\.debouncedCoreIdle, to: consecutiveIdleSnapshots >= Self.stallDebounceSnapshots)
        evaluateStallRecovery(snapshot: snapshot)
        if snapshot.videoWidth > 0, snapshot.videoHeight > 0 {
            let size = CGSize(width: snapshot.videoWidth, height: snapshot.videoHeight)
            if videoSize != size { videoSize = size }
        }
        bufferedRefreshTick &+= 1
        if bufferedRefreshTick % 4 == 0 {
            refreshBufferedTime()
        }
        if snapshot.freshVideoParams {
            if !isReady, autoPlayPending {
                autoPlayPending = false
                if wantsPlaying {
                    engine?.play()
                    setIfChanged(\.isPlaying, to: true)
                }
            }
            setIfChanged(\.isReady, to: true)
            setIfChanged(\.errorMessage, to: nil)
        } else if let loadError = snapshot.loadError {
            setIfChanged(\.errorMessage, to: loadError)
        }
        if isReady {
            applyPendingResume()
        }
        if snapshot.ended {
            handleFinish(errorMessage: nil)
        } else if finishReported {
            if duration <= 0 || snapshot.time < duration - 3 {
                finishReported = false
            }
        }
    }

    private func evaluateStallRecovery(snapshot: MPVSnapshot) {
        let now = nowProvider()

        guard wantsPlaying, hasFirstFrame, loadPhase == .playing,
              !snapshot.isPaused, !snapshot.isSeeking, snapshot.time.isFinite,
              snapshot.duration.isFinite,
              snapshot.duration <= 0 || snapshot.time < snapshot.duration - 3
        else {
            disarmStallRecovery(at: snapshot.time, now: now)
            return
        }

        if lastRealProgressAt == 0 || ignoreProgressAfterSeek
            || abs(snapshot.time - lastRealProgressTime) > 8 {
            lastRealProgressAt = now
            lastRealProgressTime = snapshot.time
            recoveryBaselineTime = snapshot.time
            ignoreProgressAfterSeek = false
            return
        }

        if snapshot.time >= lastRealProgressTime + 0.75 {
            lastRealProgressAt = now
            lastRealProgressTime = snapshot.time
            if recoveryLatchArmed, snapshot.time >= recoveryBaselineTime + 2 {
                recoveryLatchArmed = false
            }
            return
        }

        if snapshot.time < lastRealProgressTime - 1 {
            lastRealProgressAt = now
            lastRealProgressTime = snapshot.time
            recoveryBaselineTime = snapshot.time
            return
        }

        if !snapshot.isIdle || snapshot.downloadSpeed >= 1_024 {
            lastRealProgressAt = now
            return
        }

        guard !recoveryLatchArmed,
              snapshot.isIdle,
              now - lastRealProgressAt >= Self.stallRecoveryDelay,
              (recoveryRequestCount == 0
               || now - lastRecoveryRequestAt >= Self.stallRecoveryCooldown),
              recoveryRequestCount < Self.stallRecoveryLimit
        else { return }

        let submitted = onRecoverFromStall?(max(0, snapshot.time)) ?? false
        guard submitted else {
            lastRecoveryRequestAt = now
            recoveryBaselineTime = snapshot.time
            KazumiLogBuffer.player("HLS 进度停住，但引擎未接受重连 t=\(snapshot.time)")
            return
        }
        lastRecoveryRequestAt = now
        recoveryRequestCount += 1
        recoveryLatchArmed = true
        recoveryBaselineTime = snapshot.time
        lastRealProgressAt = now
        KazumiLogBuffer.player("HLS 进度停住，请求原地重连 t=\(snapshot.time)")
    }

    private func disarmStallRecovery(at time: Double, now: TimeInterval) {
        lastRealProgressAt = now
        lastRealProgressTime = time
        recoveryBaselineTime = time
        recoveryLatchArmed = false
        ignoreProgressAfterSeek = false
    }

    func handleFinish(errorMessage: String?) {
        if let errorMessage {
            isPlaying = false
            wantsPlaying = false
            isReady = false
            self.errorMessage = errorMessage
            return
        }
        guard duration > 0, currentTime >= duration - 3 else { return }
        guard !finishReported else { return }
        finishReported = true
        isPlaying = false
        wantsPlaying = false
        isReady = false
        onFinish?(self)
    }

    func prepareForNewEpisode() {
        finishReported = false
        autoPlayPending = true
        wantsPlaying = true
        currentTime = 0
        duration = 0
        bufferedTime = 0
        bufferedRefreshTick = 0
        consecutiveIdleSnapshots = 0
        debouncedCoreIdle = false
        consecutiveSeekingSnapshots = 0
        isReady = false
        hasFirstFrame = false
        hasStartedPlayback = false
        isSeeking = false
        downloadSpeed = 0
        pendingResumeTime = nil
        errorMessage = nil
        lastRealProgressAt = 0
        lastRealProgressTime = 0
        lastRecoveryRequestAt = 0
        recoveryRequestCount = 0
        recoveryLatchArmed = false
        recoveryBaselineTime = 0
        ignoreProgressAfterSeek = false
        videoSize = .zero
    }

    func prepareForPlaybackRestart() {
        guard wantsPlaying else { return }
        autoPlayPending = true
        hasFirstFrame = false
        hasStartedPlayback = false
        didReportPlaybackStarted = false
        isReady = false
        loadPhase = .opening
        consecutiveIdleSnapshots = 0
        debouncedCoreIdle = false
        consecutiveSeekingSnapshots = 0
        isSeeking = false
        downloadSpeed = 0
        onPlaybackDiscontinuity?(currentTime, corePaused)
        lastRealProgressAt = nowProvider()
        lastRealProgressTime = currentTime
        ignoreProgressAfterSeek = false
    }

    func updateTime(current: Double, total: Double) {
        currentTime = max(0, current)
        if total.isFinite, total > 0 {
            duration = total
        }
    }

    private func applyPendingResume() {
        guard let resume = pendingResumeTime else { return }
        guard duration > 0 else { return }
        pendingResumeTime = nil
        guard resume > 1, resume < duration - 5 else { return }
        seek(to: resume)
    }
}

extension PlayerSurfaceModel: PlayerClockProvider {
    var currentPlaybackTime: Double { currentTime }
    var isPlayingNow: Bool { isPlaying }
    var isStalledNow: Bool { wantsPlaying && !corePaused && coreIdle }
}
