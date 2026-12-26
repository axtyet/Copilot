import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

extension PlayerScreen {
    var controllerPhase: PlayerController.Phase {
        controller?.phase ?? .idle
    }

    var isPlaybackFailed: Bool {
        if case .failed = controller?.phase { return true }
        if surface.errorMessage != nil { return true }
        return false
    }

    var controlsShown: Bool {
        guard !feedback.isLocked else { return false }
        return controls.controlsVisible || pinsControls
    }

    var pinsControls: Bool {
        switch controllerPhase {
        case .failed:
            return true
        case .idle, .searchingSource, .resolvingChapters, .parsingMedia:
            return true
        case .ready:
            return false
        }
    }

    static let playerTopInset: CGFloat = 6
    static let portraitBottomShadowContent: CGFloat = 36
    static let landscapeBottomShadowContent: CGFloat = 76

    static let maskTopOvershoot: CGFloat = 16

    static let bottomSystemStrip: CGFloat = 24

    static let gestureEdgeGuard: CGFloat = 40

    static let directionLockThreshold: CGFloat = 24

    static func maskFadeLengths(
        videoHeight: CGFloat,
        topBarHeight: CGFloat,
        isFullscreen: Bool,
        usesWideTransport: Bool
    ) -> (top: CGFloat, bottom: CGFloat) {
        guard videoHeight > 0 else { return (0, 0) }
        let bottomBar: CGFloat = (usesWideTransport ? PlayerTransportMetrics.landscapeContentHeight : PlayerTransportMetrics.portraitHeight)
            + (isFullscreen ? 12 : 0)
        if !isFullscreen && !usesWideTransport {
            let fade = max(
                0,
                min(72, min(max(64, videoHeight * 0.33), videoHeight * 0.45))
                    - Self.playerTopInset
            )
            return (max(0, fade - 10), min(fade, Self.portraitBottomShadowContent + 6))
        }
        var top = max(0, min(96, videoHeight * 0.25) - Self.playerTopInset)
        var bottom = min(
            min(180, videoHeight * 0.42),
            Self.landscapeBottomShadowContent + (isFullscreen ? 18 : 6)
        )
        let available = videoHeight - topBarHeight - bottomBar
        if available > 0, top + bottom > available {
            let scale = available / (top + bottom)
            top *= scale
            bottom *= scale
        }
        return (max(0, top - 10), bottom)
    }

    func toggleSurfaceLock() {
        if feedback.isLocked {
            feedback.isLocked = false
            feedback.cancelUnlockAffordance()
            showControlsBriefly()
        } else {
            feedback.isLocked = true
            menu.hideGeneration &+= 1
            withAnimation(.easeOut(duration: 0.2)) { controls.controlsVisible = false }
            feedback.showUnlockAffordance()
        }
    }

    var screenshotKeywords: [String] {
        let rawTitle = danmakuInitialKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = rawTitle.isEmpty ? "Bangumi \(bangumiID)" : rawTitle
        let episodeNumber = controller?.currentEpisode ?? episode
        return [title, "第\(episodeNumber)集", timeText(surface.currentTime)]
    }

    func takeScreenshot() {
        noteInteraction()
        showControlsBriefly()
        feedback.flashScreenshot()
        let keywords = settings.screenshotKeywordsEnabled ? screenshotKeywords : []
        environment.router.externalNavigationDeferralCount += 1
        Task { @MainActor in
            defer { environment.router.externalNavigationDeferralCount -= 1 }
            let captured = await surface.captureFrame()
            guard let url = captured.url else {
                surface.toastMessage = captured.note.isEmpty ? "截图失败：没抓到画面" : captured.note
                return
            }
            let failure = await PlayerScreenshot.save(pngAt: url, keywords: keywords)
            try? FileManager.default.removeItem(at: url)
            if let failure {
                surface.toastMessage = failure
            } else {
                surface.hudToastMessage = String(localized: "已保存到相册")
            }
        }
    }

    func handleSurfaceDoubleTap(at x: CGFloat, width: CGFloat) {
        guard !feedback.isLocked else { return }
        let seconds = settings.doubleTapSkipTime
        let ratio = width > 0 ? x / width : 0.5
        if settings.doubleTapSkipGestureEnabled, ratio < 0.3 {
            surface.seek(to: max(0, surface.currentTime - Double(seconds)))
            flashSeekHUD(-seconds)
        } else if settings.doubleTapSkipGestureEnabled, ratio > 0.7 {
            surface.skipForward(seconds: Double(seconds))
            flashSeekHUD(seconds)
        } else {
            guard settings.doubleTapPlayPauseGestureEnabled else { return }
            surface.togglePlay()
            flashPlayPauseHUD()
        }
        showControlsBriefly()
    }

    func showControlsBriefly() {
        guard surface.isPlaying else {
            showControls()
            return
        }
        showControls()
        menu.hideGeneration &+= 1
        let generation = menu.hideGeneration
        Task {
            try? await Task.sleep(for: .seconds(Self.briefControlsDuration))
            guard !Task.isCancelled, surface.isPlaying else { return }
            guard generation == menu.hideGeneration, canHideControls else { return }
            withAnimation(.easeOut(duration: 0.2)) { controls.controlsVisible = false }
        }
    }

    func handleSurfaceTap() {
        if feedback.isLocked {
            feedback.showUnlockAffordance()
            return
        }
        if let longPressAt = gesture.lastLongPressAt, Date().timeIntervalSince(longPressAt) < 0.4 {
            gesture.lastLongPressAt = nil
            return
        }
        if danmakuFieldFocused {
            danmakuFieldFocused = false
            return
        }
        if controls.controlsVisible {
            withAnimation(.easeOut(duration: 0.2)) {
                controls.controlsVisible = false
            }
        } else {
            showControls()
        }
    }

    func applySuperResolution(_ mode: SuperResolutionMode) {
        settings.playbackSuperResolutionMode = mode
        noteInteraction()
        let text = mode == .off ? String(localized: "超分辨率 · 关闭") : String(localized: "超分辨率 · \(String(describing: mode.title))")
        feedback.flashSuperResolution(text)
    }

    func beginTemporarySpeed() {
        guard settings.longPressSpeedGestureEnabled, !playback.isTemporarySpeed else { return }
        playback.isTemporarySpeed = true
        playback.rateBeforeTemporarySpeed = playback.playbackRate
        PlayerHaptics.bump()
        surface.setPlaybackRate(Float(settings.longPressSpeed))
    }

    func endTemporarySpeed() {
        guard playback.isTemporarySpeed else { return }
        playback.isTemporarySpeed = false
        surface.setPlaybackRate(playback.rateBeforeTemporarySpeed)
    }

    // MARK: - 控制栏自动隐藏

    var canHideControls: Bool {
        controls.controlsVisible && controllerPhase == .ready && !controls.isScrubbing && !controls.isEditingSkipSeconds
            && !danmakuFieldFocused && menu.activeSheet == nil && !menu.menuOpen
    }

    func dismissKeyboard() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }

    func openSheet(_ sheet: PlayerSheet) {
        showControls()
        sheetPresentedInFullscreen = isFullscreen
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            sheetClosing = false
            menu.activeSheet = sheet
        }
    }

    func closeSheet() {
        guard !sheetClosing else { return }
        dismissKeyboard()
        guard sheetPresentedInFullscreen, let sheet = menu.activeSheet else {
            menu.activeSheet = nil
            return
        }
        sheetClosing = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            if menu.activeSheet == sheet {
                menu.activeSheet = nil
            }
            sheetClosing = false
        }
    }

    func applyAudioSessionPolicy() {
        PlayerAudioSession.shared.surface = surface
        PlayerAudioSession.shared.activate()
    }

    func restoreAudioSessionAfterPlayer() {
        PlayerAudioSession.shared.surface = nil
        PlayerAudioSession.shared.restore()
    }

    func sceneMatchesPlayer(_ scene: UIScene?) -> Bool {
        guard let scene else { return false }
        if let playerScene = surface.engine?.playerScene {
            return scene === playerScene
        }
        return true
    }

    var isForegroundActive: Bool {
        if let scene = surface.engine?.playerScene {
            return scene.activationState == .foregroundActive
        }
        return sceneIsActive && UIApplication.shared.applicationState != .background
    }

    func updateIdleTimer() {
        let active = isForegroundActive
        let keepAwake = surface.isPlaying && active
        if UIApplication.shared.isIdleTimerDisabled != keepAwake {
            UIApplication.shared.isIdleTimerDisabled = keepAwake
            KazumiLogBuffer.player("屏幕常亮: keepAwake=\(keepAwake) (isPlaying=\(surface.isPlaying), active=\(active))")
        }
    }

    func scheduleControlsHide() {
        menu.hideGeneration &+= 1
    }

    func showControls() {
        if !controls.controlsVisible {
            withAnimation(.easeOut(duration: 0.2)) {
                controls.controlsVisible = true
            }
        }
        scheduleControlsHide()
    }

    func toggleManualPictureInPicture() {
        noteInteraction()
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            surface.hudToastMessage = String(localized: "这台设备不支持画中画")
            return
        }
        guard settings.hardwareDecodeMode == .videotoolboxCopy else { return }
        if let pictureInPicture, pictureInPicture.isActive {
            _ = pictureInPicture.toggleManualPictureInPicture(engine: surface.engine, surface: surface)
            return
        }
        guard surface.engine != nil else {
            surface.hudToastMessage = String(localized: "画中画暂时无法开启")
            return
        }
        makePictureInPictureController(settingsStore: settings)
        guard pictureInPicture?.toggleManualPictureInPicture(engine: surface.engine, surface: surface) == true else {
            surface.hudToastMessage = String(localized: "画中画暂时无法开启")
            return
        }
    }

    func noteInteraction() {
        showControls()
    }

}
