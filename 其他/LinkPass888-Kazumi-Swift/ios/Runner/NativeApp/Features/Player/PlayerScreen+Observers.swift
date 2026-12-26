import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

extension PlayerScreen {
    var timedFeedbackObservers: some View {
        timedPointerObservers
        .task(id: feedback.unlockAffordanceSerial) {
            guard feedback.unlockAffordanceShown else { return }
            try? await Task.sleep(for: .seconds(Self.briefControlsDuration))
            guard !Task.isCancelled, feedback.unlockAffordanceShown else { return }
            withAnimation(.easeOut(duration: 0.2)) { feedback.unlockAffordanceShown = false }
        }
        .task(id: feedback.screenshotFlashSerial) {
            guard feedback.screenshotFlashSerial > 0 else { return }
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled else { return }
            feedback.screenshotFlash = 0
        }
        .task(id: feedback.superResolutionHUDSerial) {
            guard feedback.superResolutionHUD != nil else { return }
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled, feedback.superResolutionHUD != nil else { return }
            withAnimation(.easeOut(duration: 0.2)) { feedback.superResolutionHUD = nil }
        }
        .task(id: gesture.hudHideSerial) {
            guard gesture.hudHideSerial > 0 else { return }
            try? await Task.sleep(for: .seconds(gesture.hudHideDelay))
            guard !Task.isCancelled else { return }
            let keepsPausedIndicator = gesture.playPauseHUD != nil && !surface.isPlaying
            withAnimation(.easeOut(duration: 0.2)) {
                gesture.gestureHUD = nil
                gesture.seekHUD = nil
                if !keepsPausedIndicator { gesture.playPauseHUD = nil }
            }
        }
        .task(id: gesture.surfacePressSerial) {
            guard gesture.surfacePressArmed else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, gesture.surfacePressArmed else { return }
            gesture.lastLongPressAt = Date()
            beginTemporarySpeed()
        }
    }

    var timedPointerObservers: some View {
        desktopInputObservers
        .task(id: pointer.pointerIdleHideSerial) {
            guard pointer.pointerIdleHideArmed else { return }
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled, pointer.pointerIdleHideArmed, canHideControls else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                controls.controlsVisible = false
            }
            #if targetEnvironment(macCatalyst)
            pointer.pointerCursorHidden = true
            #endif
        }
        .task(id: pointer.volumeHoverDismissSerial) {
            guard pointer.volumeHoverDismissArmed else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, pointer.volumeHoverDismissArmed else { return }
            pointer.volumeHoverDismissArmed = false
            withAnimation(.easeOut(duration: 0.16)) {
                pointer.isHoveringVolumeControl = false
            }
        }
        .task(id: landscapeExitSerial) {
            guard landscapeExitArmed else { return }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, landscapeExitArmed, isFullscreen, sawLandscape == false,
                  containerSize.width <= containerSize.height
            else { return }
            landscapeExitArmed = false
            exitFullscreen()
        }
    }

    var desktopInputObservers: some View {
        screenLifecycleObservers
            .focusable(!danmakuFieldFocused && !controls.isEditingSkipSeconds && menu.activeSheet == nil)
            .focusEffectDisabled()
            .onKeyPress(phases: .down) { press in
                handlePlayerKeyPress(press)
            }
            .onChange(of: SourceSheetCoordinator.shared.isPresented) { _, presented in
                if !presented, menu.openRuleShopAfterSourceSheet {
                    menu.openRuleShopAfterSourceSheet = false
                    environment.router.push(.pluginShop)
                }
            }
    }

    var contentObservers: some View {
        scaffoldChrome

        .animation(.easeOut(duration: 0.2), value: surface.toastMessage)
        .animation(.easeOut(duration: 0.2), value: surface.hudToastMessage)
        .onChange(of: environment.bangumiProgress.markedNotice) { _, notice in
            guard let notice else { return }
            gesture.hudToastSerial &+= 1
            surface.hudToastMessage = notice.message
            environment.bangumiProgress.clearMarkedNotice()
        }
        .onChange(of: environment.bangumiProgress.failureNotice) { _, notice in
            guard let notice else { return }
            gesture.hudToastSerial &+= 1
            surface.hudToastMessage = notice.message
            environment.bangumiProgress.clearFailureNotice()
        }
        .onChange(of: environment.downloads.failureNotice) { _, message in
            guard let message, !message.isEmpty else { return }
            surface.hudToastMessage = message
            environment.downloads.failureNotice = nil
        }
        .onChange(of: controller?.currentEpisode) { _, _ in
            gesture.playPauseHUD = nil
            if let controller {
                environment.downloads.clearFailures(recordKey: PlayerEpisodesPane.downloadRecordKey(controller))
            }
        }
        .onChange(of: controller?.danmakuMessage) { _, message in
            if let message, !message.isEmpty {
                surface.hudToastMessage = message
            }
        }
        .onChange(of: SyncplayManager.shared.lastToast) { _, toast in
            if let toast, !toast.isEmpty {
                surface.hudToastMessage = toast
            }
        }
        .onChange(of: menu.activeSheet) { previousSheet, sheet in
            if previousSheet != nil, sheet == nil {
                scheduleControlsHide()
            }
        }
        .onChange(of: controller?.danmakuStatus) { _, status in
            switch status {
            case .unavailable, .failed:
                danmaku.danmakuEnabled = false
            case .idle, .loading, .ready, .empty, nil:
                break
            }
        }
        .onChange(of: isFullscreen) { _, fullscreen in
            if !fullscreen, episodes.showsEpisodesPanel {
                closeEpisodesPanel()
            }
        }
        .onChange(of: controller?.phase) { _, phase in
            if phase == .ready {
                scheduleControlsHide()
                SourceSheetCoordinator.shared.clearFailedReturnToSources()
            } else if case .failed = phase {
                SourceSheetCoordinator.shared.markFailedReturnToSources(bangumiID: bangumiID)
            }
        }
        .onChange(of: surface.errorMessage) { _, error in
            if error != nil {
                SourceSheetCoordinator.shared.markFailedReturnToSources(bangumiID: bangumiID)
            }
        }
        .onChange(of: surface.isPlaying) { _, playing in
            updateIdleTimer()
            if controls.controlsVisible {
                scheduleControlsHide()
            }
            pictureInPicture?.setPlaying(playing)
            if playing {
                if isForegroundActive { pausedByBackground = false }
                syncNowPlaying()
            }
        }
        .onChange(of: controls.isScrubbing) { _, scrubbing in
            if scrubbing {
                showControls()
            } else {
                scheduleControlsHide()
            }
        }
    }

    var playbackObservers: some View {
        contentObservers
        .task {
            configureNowPlayingCommands()
            refreshProxy()
            var nowPlayingTick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                if let controller {
                    controller.maybeLoadSkipSegments(
                        duration: surface.duration,
                        enabled: settings.aniSkipLookup
                    )
                    skipPill.segments = settings.aniSkipLookup ? controller.skipSegments : .empty
                }
                skipPill.isPlaybackReady = surface.hasStartedPlayback
                skipPill.position = surface.currentTime
                skipPill.duration = surface.duration
                skipPill.isScrubbing = controls.isScrubbing
                skipPill.update()
                nowPlayingTick += 1
                if nowPlayingTick % 8 == 0 {
                    syncNowPlaying()
                }
                if nowPlayingTick % 4 == 0 {
                    updateIdleTimer()
                }
                if let target = skipPill.consumeSeekTarget() {
                    surface.seek(to: target)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didEnterBackgroundNotification)) { notification in
            guard sceneMatchesPlayer(notification.object as? UIScene) else { return }
            sceneIsActive = false
            logLifecycleSnapshot("UIScene.didEnterBackgroundNotification.received", scene: notification.object as? UIScene)
            updateIdleTimer()
            PlayerAudioSession.shared.logSnapshot(String(localized: "切到后台"))
            handleBackground()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { notification in
            guard sceneMatchesPlayer(notification.object as? UIScene) else { return }
            sceneIsActive = true
            logLifecycleSnapshot("UIScene.didActivateNotification.received", scene: notification.object as? UIScene)
            updateIdleTimer()
            handleForeground()
            refreshProxy()
        }
        .onChange(of: settings.proxyEnabled) { _, _ in
            refreshProxy()
        }
        .onChange(of: settings.proxyUrl) { _, _ in
            refreshProxy()
        }
        .onChange(of: settings.backgroundAutoPiP) { _, enabled in
            if enabled {
                makePictureInPictureController(settingsStore: settings)
            } else {
                pictureInPicture?.setAutomaticStartAllowed(false)
            }
        }
        .onChange(of: controls.isEditingSkipSeconds) { _, editing in
            if editing {
                showControls()
            } else {
                scheduleControlsHide()
            }
        }
    }

    var screenLifecycleObservers: some View {
        playbackObservers
        .task(id: menu.menuOpen) {
            guard menu.menuOpen else { return }
            while !Task.isCancelled && menu.menuOpen {
                try? await Task.sleep(for: .milliseconds(300))
                if SystemMenuProbe.isPresented {
                    menu.probeSawMenu = true
                    menu.probeLastSeen = Date()
                } else if menu.probeSawMenu, Date().timeIntervalSince(menu.probeLastSeen) > 1.2 {
                    menu.menuOpen = false
                    menu.probeSawMenu = false
                    scheduleControlsHide()
                } else if !menu.probeSawMenu, Date().timeIntervalSince(menu.menuOpenedAt) > 45 {
                    menu.menuOpen = false
                    scheduleControlsHide()
                }
            }
        }
        .task(id: menu.hideGeneration) {
            guard canHideControls else { return }
            let seconds = Double(settings.playerControllerLayerDisappearTime) / 1000
            var remaining = seconds
            var sawMenu = false
            while true {
                try? await Task.sleep(for: .seconds(remaining))
                guard !Task.isCancelled, canHideControls else { return }
                if SystemMenuProbe.isPresented {
                    sawMenu = true
                    remaining = 0.4
                    continue
                }
                if sawMenu {
                    sawMenu = false
                    remaining = seconds
                    continue
                }
                withAnimation(.easeOut(duration: 0.2)) {
                    controls.controlsVisible = false
                }
                return
            }
        }
        .task {
            await bootstrapPlaybackIfNeeded()
        }
        .task(id: bangumiID) {
            await bangumiInfo.load(id: bangumiID)
        }
        .task {
            observeSystemVolume()
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(12))
                guard !Task.isCancelled else { return }
                guard let controller else { continue }
                persistProgress(controller)
            }
        }
        .onAppear {
            menu.isPlayerScreenOnScreen = true
            PlayerSleepTimerStore.shared.register(owner: menu) {
                await handleSleepTimerExpired()
            }
        }
        .onDisappear {
            menu.isPlayerScreenOnScreen = false
            PlayerSleepTimerStore.shared.unregister(owner: menu)
            menu.activeSheet = nil
            sheetClosing = false
            if isPlaybackFailed {
                SourceSheetCoordinator.shared.markFailedReturnToSources(bangumiID: bangumiID)
            }
            logLifecycleSnapshot("onDisappear.beforeCardClear")
            NowPlayingCenter.shared.clear()
            restoreAudioSessionAfterPlayer()
            volume.volumeObserver?.invalidate()
            volume.volumeObserver = nil
            volume.volumeSliderObserver?.invalidate()
            volume.volumeSliderObserver = nil
            volume.isObservingVolume = false
            pointer.pointerCursorHidden = false
            UIApplication.shared.isIdleTimerDisabled = false
            surface.onFinish = nil
            surface.onPlaybackStarted = nil
            surface.onPlayStateBroadcast = nil
            SyncplayManager.shared.onRemotePlay = nil
            SyncplayManager.shared.onRemotePause = nil
            SyncplayManager.shared.onRemoteSeek = nil
            SyncplayManager.shared.disconnect()
            endTemporarySpeed()
            isFullscreen = false
            sawLandscape = false
            if !usesInlineFullscreen, isWindowLandscape, needsPortraitOnExit {
                requestOrientation(.portrait, releaseAfterSuccess: true)
            } else {
                releaseOrientation()
            }
            if let controller { persistProgress(controller) }
            pictureInPicture?.teardown()
            pictureInPicture = nil
            surface.stop()
            controller?.stop()
        }
    }

    func logLifecycleSnapshot(_ event: String, scene: UIScene? = nil, details: String = "") {
        let state = "player=\(diagnosticPlayerID) controllerPresent=\(controller != nil)"
            + " sceneIsActive=\(sceneIsActive) isPlaying=\(surface.isPlaying)"
            + " corePaused=\(surface.corePaused) coreIdle=\(surface.coreIdle)"
            + " isReady=\(surface.isReady) position=\(surface.currentTime) duration=\(surface.duration)"
            + " pausedByBackground=\(pausedByBackground) fullscreen=\(isFullscreen)"
        PlaybackLifecycleDiagnostics.log("PlayerScreen.\(event)", scene: scene,
                                         details: details.isEmpty ? state : "\(state) \(details)")
    }

}
