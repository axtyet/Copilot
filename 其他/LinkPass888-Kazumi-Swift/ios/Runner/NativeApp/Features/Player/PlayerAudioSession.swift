import AVFoundation
import UIKit

@MainActor
final class PlayerAudioSession {
    static let shared = PlayerAudioSession()

    weak var surface: PlayerSurfaceModel?

    var onLog: ((String) -> Void)?

    private var wasPlayingBeforeInterruption = false
    private var observers: [NSObjectProtocol] = []

    private init() {}

    // MARK: - 类别与激活

    private static var didDeclareRemoteControlEvents = false

    static func declareRemoteControlEventsIfNeeded() {
        guard NowPlayingCenter.shared.usesLegacyRemoteControls,
              !didDeclareRemoteControlEvents else { return }
        didDeclareRemoteControlEvents = true
        KazumiLogBuffer.player("声明远程控制事件：beginReceivingRemoteControlEvents（旧发布路径）")
        UIApplication.shared.beginReceivingRemoteControlEvents()
    }

    static func endRemoteControlEventsIfNeeded() {
        guard didDeclareRemoteControlEvents else { return }
        UIApplication.shared.endReceivingRemoteControlEvents()
        didDeclareRemoteControlEvents = false
    }

    func activate() {
        applyPlaybackCategory()
        installObservers()
        logSnapshot("打开播放器")
    }

    func applyPlaybackCategory() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playback,
                mode: .moviePlayback,
                options: []
            )
            try? session.setSupportsMultichannelContent(true)
            try session.setActive(true)
            Self.declareRemoteControlEventsIfNeeded()
        } catch {
            KazumiLogBuffer.player("音频会话配置失败：\(error.localizedDescription)")
        }
    }

    func logSnapshot(_ tag: String) {
        let session = AVAudioSession.sharedInstance()
        let options = session.categoryOptions
        var flags: [String] = []
        if options.contains(.mixWithOthers) { flags.append("mixWithOthers") }
        if options.contains(.duckOthers) { flags.append("duckOthers") }
        if options.contains(.interruptSpokenAudioAndMixWithOthers) { flags.append("mixSpoken") }
        if options.contains(.allowBluetoothHFP) { flags.append("hfp") }
        if options.contains(.allowBluetoothA2DP) { flags.append("a2dp") }
        if options.contains(.allowAirPlay) { flags.append("airplay") }
        KazumiLogBuffer.player(
            "[会话] \(tag) 类别=\(session.category.rawValue) 模式=\(session.mode.rawValue)"
            + " 选项=[\(flags.joined(separator: ","))]"
            + " " + NowPlayingCenter.shared.diagnosticSummary
        )
    }

    func reapplyIfNeeded() {
        let session = AVAudioSession.sharedInstance()
        guard isOverridden(session) else { return }
        let before = describe(session)
        applyPlaybackCategory()
        if isOverridden(session) {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            applyPlaybackCategory()
        }
        let after = describe(session)
        logSessionChange("音频会话被重设（含 mode 校准）：\(before) → \(after)", state: after)
    }

    private func isOverridden(_ session: AVAudioSession) -> Bool {
        session.categoryOptions.contains(.mixWithOthers)
            || session.category != .playback
            || session.mode != .moviePlayback
    }

    private func describe(_ session: AVAudioSession) -> String {
        let mixing = session.categoryOptions.contains(.mixWithOthers) ? "混音" : "独占"
        return "\(session.category.rawValue)/\(session.mode.rawValue)/\(mixing)"
    }

    private var lastLoggedSessionState: String?

    private func logSessionChange(_ message: String, state: String) {
        guard lastLoggedSessionState != state else { return }
        lastLoggedSessionState = state
        KazumiLogBuffer.player(message)
    }

    func restore() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
        }
        do {
            try session.setCategory(
                .playback,
                mode: .default,
                options: []
            )
        } catch {
            KazumiLogBuffer.player("退出播放器后回落会话类别失败：\(error.localizedDescription)")
        }
        removeObservers()
        wasPlayingBeforeInterruption = false
    }

    // MARK: - 系统事件

    private func installObservers() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        observers.append(
            center.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: session,
                queue: .main
            ) { [weak self] note in
                let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                MainActor.assumeIsolated {
                    self?.handleInterruption(rawType: rawType, rawOptions: rawOptions)
                }
            }
        )

        observers.append(
            center.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: session,
                queue: .main
            ) { [weak self] note in
                let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                MainActor.assumeIsolated {
                    self?.handleRouteChange(rawReason: rawReason)
                }
            }
        )
    }

    private func removeObservers() {
        let center = NotificationCenter.default
        observers.forEach(center.removeObserver)
        observers.removeAll()
    }

    private func handleInterruption(rawType: UInt?, rawOptions: UInt) {
        guard let rawType,
              let type = AVAudioSession.InterruptionType(rawValue: rawType)
        else { return }

        switch type {
        case .began:
            wasPlayingBeforeInterruption = surface?.isPlaying == true
            if wasPlayingBeforeInterruption {
                surface?.pause()
            }
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            let shouldResume = wasPlayingBeforeInterruption && options.contains(.shouldResume)
            wasPlayingBeforeInterruption = false
            if shouldResume {
                surface?.play()
            }
        @unknown default:
            break
        }
    }

    private func handleRouteChange(rawReason: UInt?) {
        guard let rawReason,
              let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason)
        else { return }
        if reason == .oldDeviceUnavailable, surface?.isPlaying == true {
            surface?.pause()
        }
    }
}
