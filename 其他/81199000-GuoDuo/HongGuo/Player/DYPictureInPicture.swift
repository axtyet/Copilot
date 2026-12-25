import AVKit
import Combine
import UIKit

/// One controller for the current inline AVPlayer layer. Clean-screen mode
/// opts into the system's automatic PiP transition; ordinary playback keeps
/// the app's existing pause-on-exit policy.
@MainActor
final class DYPictureInPicture: NSObject, ObservableObject, @MainActor AVPictureInPictureControllerDelegate {
    @Published private(set) var active = false
    @Published private(set) var canStart = false
    let supported = AVPictureInPictureController.isPictureInPictureSupported()
    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var generation = UUID()
    private weak var layer: AVPlayerLayer?
    private var enabled = false
    private(set) var starting = false
    private var restoring = false
    private var fallbackTask: Task<Void, Never>?
    private var onBackgroundClose: (() -> Void)?
    private var onUnavailable: (() -> Void)?

    var keepsVideoLayer: Bool { (enabled && allowsAutomaticStart) || active || starting }
    var keepsPlaybackOnExit: Bool {
        active || starting || (enabled && allowsAutomaticStart && controller?.isPictureInPicturePossible == true && (layer?.player?.rate ?? 0) > 0)
    }

    /// 红果：只允许手动进入画中画。控制器照常建好（按钮要用），但切后台不自动进入。
    var allowsAutomaticStart = false

    func attach(to layer: AVPlayerLayer, enabled: Bool,
                onBackgroundClose: @escaping () -> Void,
                onUnavailable: @escaping () -> Void) {
        self.onBackgroundClose = onBackgroundClose
        self.onUnavailable = onUnavailable
        if self.layer !== layer {
            invalidate()
            self.layer = layer
        }
        if enabled, controller == nil, supported {
            controller = AVPictureInPictureController(playerLayer: layer)
            controller?.delegate = self
            let currentGeneration = generation
            possibleObservation = controller?.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, change in
                let possible = change.newValue ?? false
                Task { @MainActor [weak self] in
                    guard let self, self.generation == currentGeneration else { return }
                    self.canStart = possible
                }
            }
        }
        #if DEBUG
        if self.enabled != enabled {
            HGLog.log("DDPIP enabled=\(enabled) controller=\(controller != nil) supported=\(AVPictureInPictureController.isPictureInPictureSupported()) ready=\(layer.isReadyForDisplay) rate=\(layer.player?.rate ?? -1)")
        }
        #endif
        self.enabled = enabled
        controller?.canStartPictureInPictureAutomaticallyFromInline = enabled && allowsAutomaticStart
        if !enabled {
            fallbackTask?.cancel()
            if active || starting { controller?.stopPictureInPicture() }
        }
    }

    func didEnterBackground() {
        fallbackTask?.cancel()
        guard enabled else { return }
        // If iOS declines automatic PiP (for example, the system setting is
        // disabled), fall back to the normal pause policy instead of audio-only
        // playback. No delayed task may survive a return to the foreground.
        fallbackTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            guard let self, UIApplication.shared.applicationState == .background,
                  !self.active, !self.starting else { return }
            self.onUnavailable?()
        }
    }

    /// 红果：画中画只在点按钮时才建控制器；平时不存在控制器，系统就无从在退出 App 时自动进入。
    private weak var manualLayer: AVPlayerLayer?
    func prepareManual(layer: AVPlayerLayer) { manualLayer = layer }

    func start() {
        guard supported, !active, !starting, let layer = manualLayer ?? self.layer else { return }
        attach(to: layer, enabled: true, onBackgroundClose: onBackgroundClose ?? {}, onUnavailable: onUnavailable ?? {})
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        starting = true
        fallbackTask?.cancel()
        fallbackTask = Task { [weak self] in
            // 控制器刚建好时 isPictureInPicturePossible 还是 false，等它就绪（最多 2 秒）
            for _ in 0..<20 {
                guard let self, !Task.isCancelled else { return }
                if let c = self.controller, c.isPictureInPicturePossible { c.startPictureInPicture(); return }
                try? await Task.sleep(for: .milliseconds(100))
            }
            self?.starting = false
            self?.invalidate()
        }
    }

    func returnToInline() {
        fallbackTask?.cancel()
        if active || starting {
            restoring = true
            controller?.stopPictureInPicture()
        }
    }

    func invalidate() {
        fallbackTask?.cancel()
        possibleObservation?.invalidate()
        possibleObservation = nil
        generation = UUID()
        if canStart { canStart = false }
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        controller?.delegate = nil
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
        controller = nil
        layer = nil
        enabled = false
        starting = false
        restoring = false
        if active { active = false }
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        starting = true
        restoring = false
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        starting = false
        active = true
        fallbackTask?.cancel()
        // 小窗里播到集尾不自动暂停：暂停那一下系统小窗会亮出大播放键（抖多 B256 同款）。
        // 集尾由 HGPlaybackSession 决定接下一集还是收尾，会马上接着放 / 自己停
        controller.playerLayer.player?.actionAtItemEnd = .none
        #if DEBUG
        HGLog.log("DDPIP started")
        #endif
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        starting = false
        active = false
        if !allowsAutomaticStart { Task { @MainActor [weak self] in self?.invalidate() } }
        #if DEBUG
        HGLog.log("DDPIP failed \(error.localizedDescription)")
        #endif
        if UIApplication.shared.applicationState == .background { onUnavailable?() }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        starting = false
        active = false
        if controller.playerLayer.player?.actionAtItemEnd == AVPlayer.ActionAtItemEnd.none {
            controller.playerLayer.player?.actionAtItemEnd = .pause
        }
        defer { if !allowsAutomaticStart { Task { @MainActor [weak self] in self?.invalidate() } } }
        #if DEBUG
        HGLog.log("DDPIP stopped restoring=\(restoring)")
        #endif
        if !restoring, UIApplication.shared.applicationState == .background { onBackgroundClose?() }
        restoring = false
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        restoring = true
        // The same video page remains mounted in the same NavigationStack.
        completionHandler(true)
    }
}
