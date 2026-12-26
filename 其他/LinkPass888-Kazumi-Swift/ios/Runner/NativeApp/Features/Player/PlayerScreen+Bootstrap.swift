import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

extension PlayerScreen {
    @ViewBuilder
    var sheetPanelLayer: some View {
        if let sheet = menu.activeSheet {
            if sheetPresentedInFullscreen {
                PlayerSheetDrawer(
                    surfaceWidth: surfaceWidth,
                    fullscreenBottomPadding: fullscreenBottomPadding,
                    controlTrailingPadding: controlTrailingPadding,
                    isClosing: sheetClosing,
                    onClose: { closeSheet() }
                ) {
                    sheetContent(sheet, isFullscreenDrawer: true)
                }
            } else {
                PlayerCenteredPanel(
                    screenWidth: windowSize.width > 0 ? windowSize.width : containerSize.width,
                    initialContentHeight: centeredPanelInitialHeight(sheet),
                    onClose: { closeSheet() }
                ) {
                    sheetContent(sheet, isFullscreenDrawer: false)
                }
            }
        }
    }

    func centeredPanelInitialHeight(_ sheet: PlayerSheet) -> CGFloat {
        switch sheet {
        case .danmakuSettings:
            600
        case .danmakuSource:
            200
        case .airPlay:
            440
        case .syncPlay:
            SyncplayManager.shared.isConnected ? 360 : 540
        case .videoInfo:
            528
        }
    }

    @ViewBuilder
    func sheetContent(_ sheet: PlayerSheet, isFullscreenDrawer: Bool) -> some View {
        switch sheet {
        case .danmakuSettings:
            VStack(spacing: 0) {
                if isFullscreenDrawer {
                    PlayerDrawerHeader(
                        title: String(localized: "弹幕设置"),
                        onClose: { closeSheet() }
                    )
                } else {
                    PlayerCenteredPanelHeader(
                        title: String(localized: "弹幕设置"),
                        onClose: { closeSheet() }
                    )
                }
                DanmakuSettingsScreen(
                    isSlim: isFullscreenDrawer,
                    inPlayerPanel: true
                )
            }
            .environment(settings)
            .environment(environment.router)
            .playerPanelContentHeight(10_000)
        case .danmakuSource:
            DanmakuSourceSheet(
                initialKeyword: danmakuInitialKeyword,
                currentEpisode: controller?.currentEpisode ?? episode,
                onGlass: isFullscreenDrawer,
                onSelectEpisode: applyManualDanmaku,
                onClose: { closeSheet() }
            )
        case .airPlay:
            PlayerCastSheetView(surface: surface, mediaURL: controllerURLString, onGlass: isFullscreenDrawer, onClose: { closeSheet() })
        case .syncPlay:
            SyncPlaySheet(
                settings: settings,
                isPresented: Binding(
                    get: { menu.activeSheet == .syncPlay },
                    set: { if !$0 { closeSheet() } }
                ),
                surface: surface,
                onGlass: isFullscreenDrawer
            )
        case .videoInfo:
            PlayerVideoInfoSheet(
                surface: surface,
                menu: menu,
                mediaURL: controllerURLString,
                superResolutionTitle: settings.playbackSuperResolutionMode.title,
                onGlass: isFullscreenDrawer,
                onClose: { closeSheet() }
            )
        }
    }

    func bootstrapPlaybackIfNeeded() async {
        guard controller == nil else { return }
        SourceSheetCoordinator.shared.shouldReopenSourcesOnReturn = false
        let settingsStore = settings
        let library = environment.library
        danmaku.danmakuEnabled = settingsStore.danmakuEnabled
        applyAudioSessionPolicy()
        playback.playbackRate = Float(settingsStore.playSpeed)
        playback.aspectRatioMode = settingsStore.defaultAspectRatio
        let created = PlayerController(
            bangumiID: bangumiID,
            episode: episode,
            source: source,
            plugins: environment.plugins,
            library: library,
            resumeRoad: resumeRoad,
            resumeFromHistory: resumeFromHistory,
            resumeRule: resumeRule,
            localFile: { number in
                return environment.downloads.localURL(
                    bangumiID: bangumiID,
                    pluginName: source?.pluginName ?? resumeRule ?? "",
                    number: number
                )
            },
            downloadedNumbers: {
                environment.downloads.downloadedNumbers(
                    bangumiID: bangumiID,
                    pluginName: source?.pluginName ?? resumeRule ?? ""
                )
            },
            episodeIncomplete: { number in
                environment.downloads.isEpisodeIncomplete(
                    bangumiID: bangumiID,
                    pluginName: source?.pluginName ?? resumeRule ?? "",
                    number: number
                )
            }
        )
        controller = created
        bindEpisodeRemoteCommands(created)
        let startSpeed = Float(settingsStore.playSpeed)
        surface.setPlaybackRate(startSpeed)
        surface.onPlaybackStarted = { [weak created] in
            created?.releaseSourceWebView()
            PlayerAudioSession.shared.reapplyIfNeeded()
            updateIdleTimer()
            if let ep = created?.currentEpisode, surface.duration > 0 {
                SyncplayManager.shared.onLocalEpisode(title: "EP\(ep)", duration: surface.duration)
            }
            if settingsStore.backgroundAutoPiP,
               pictureInPicture?.hasOngoingPictureInPicture != true,
               isForegroundActive {
                makePictureInPictureController(settingsStore: settingsStore)
            }
        }
        surface.onFinish = { [weak created] surface in
            guard let created else { return }
            persistWatchProgress(
                library: library,
                privateMode: settingsStore.privateMode,
                controller: created,
                position: surface.currentTime,
                duration: surface.duration
            )
            guard settingsStore.autoPlayNext else { return }
            guard created.currentEpisode < created.episodes.count else {
                surface.toastMessage = String(localized: "已经是最新一集")
                return
            }
            let next = created.currentEpisode + 1
            surface.prepareForNewEpisode()
            Task { await created.selectEpisode(next) }
        }
        resumeIfNeeded(library: library, controller: created)
        if settingsStore.backgroundAutoPiP {
            makePictureInPictureController(settingsStore: settingsStore)
        }
        setupSyncplayBindings()
        await created.start()
    }

    func setupSyncplayBindings() {
        let playerSurface = surface
        surface.onPlayStateBroadcast = { isPaused, pos, isSeek in
            if isSeek {
                SyncplayManager.shared.onLocalSeek(to: pos, paused: isPaused)
            } else if isPaused {
                SyncplayManager.shared.onLocalPause(position: pos)
            } else {
                SyncplayManager.shared.onLocalPlay(position: pos)
            }
        }

        SyncplayManager.shared.onRemotePlay = { [weak playerSurface] user, pos in
            guard let playerSurface else { return }
            if playerSurface.isPaused {
                playerSurface.play()
            }
            if abs(playerSurface.currentTime - pos) > 2.0 && pos > 0 {
                playerSurface.seek(to: pos)
            }
            playerSurface.toastMessage = String(localized: "\(user) 开始了播放")
        }

        SyncplayManager.shared.onRemotePause = { [weak playerSurface] user, pos in
            guard let playerSurface else { return }
            if !playerSurface.isPaused {
                playerSurface.pause()
            }
            if abs(playerSurface.currentTime - pos) > 2.0 && pos > 0 {
                playerSurface.seek(to: pos)
            }
            playerSurface.toastMessage = String(localized: "\(user) 暂停了播放")
        }

        SyncplayManager.shared.onRemoteSeek = { [weak playerSurface] user, pos in
            guard let playerSurface else { return }
            playerSurface.seek(to: pos)
            let s = Int(pos.rounded())
            let mm = s / 60
            let ss = s % 60
            let clockStr = String(format: "%02d:%02d", mm, ss)
            playerSurface.toastMessage = String(localized: "\(user) 跳转到了 \(clockStr)")
        }
    }

    func makePictureInPictureController(settingsStore: SettingsStore) {
        if let pictureInPicture {
            pictureInPicture.setAutomaticStartAllowed(settingsStore.backgroundAutoPiP)
            pictureInPicture.setPlaying(surface.isPlaying)
            pictureInPicture.prepare(engine: surface.engine, surface: surface)
            return
        }
        let pip = PictureInPictureController()
        let backgroundPaused = $pausedByBackground
        let playerSceneActive = $sceneIsActive
        pip.onSettlement = { [weak surface] settlement in
            guard let surface else { return }
            switch settlement {
            case .active:
                surface.setRenderingLocked(true)
                if backgroundPaused.wrappedValue {
                    backgroundPaused.wrappedValue = false
                    if !surface.isPlaying { surface.play() }
                }
            case .backgroundFallback(let reason):
                KazumiLogBuffer.player("画中画: 后台策略收口（\(reason)）")
                applyBackgroundPlaybackPolicy(
                    surface: surface,
                    settingsStore: settingsStore,
                    backgroundPaused: backgroundPaused
                )
            case .stoppedInBackground:
                KazumiLogBuffer.player("画中画: 后台关闭小窗，按后台播放设置收口")
                applyBackgroundPlaybackPolicy(
                    surface: surface,
                    settingsStore: settingsStore,
                    backgroundPaused: backgroundPaused
                )
            case .foreground:
                surface.setRenderingLocked(false)
                let shouldResume = settingsStore.resumeOnForeground && backgroundPaused.wrappedValue
                if shouldResume {
                    backgroundPaused.wrappedValue = false
                    if !surface.isPlaying { surface.play() }
                }
                let active = isForegroundActive
                playerSceneActive.wrappedValue = active
                updateIdleTimer()
            }
        }
        let pipActive = $pictureInPictureActive
        pip.onActiveChanged = { [weak surface] active in
            surface?.setRenderingLocked(active)
            pipActive.wrappedValue = active
        }
        pip.onManualStartUnavailable = { [weak surface] in
            surface?.hudToastMessage = String(localized: "画中画暂时无法开启")
        }
        pictureInPicture = pip
        pip.setAutomaticStartAllowed(settingsStore.backgroundAutoPiP)
        pip.setPlaying(surface.isPlaying)
        pip.prepare(engine: surface.engine, surface: surface)
    }

    func applyBackgroundPlaybackPolicy(
        surface: PlayerSurfaceModel,
        settingsStore: SettingsStore,
        backgroundPaused: Binding<Bool>
    ) {
        surface.setRenderingLocked(true)
        if !settingsStore.backgroundPlayback, surface.isPlaying {
            backgroundPaused.wrappedValue = true
            KazumiLogBuffer.player("画中画: 静默暂停来源：后台兜底")
            surface.pause()
        }
    }

    func handleBackground() {
        if pictureInPicture?.hasOngoingPictureInPicture == true {
            KazumiLogBuffer.player("画中画: 后台沿用当前小窗周期，不重新准备")
            pictureInPicture?.handleBackground(engine: surface.engine, surface: surface)
        } else if settings.backgroundAutoPiP {
            makePictureInPictureController(settingsStore: settings)
            pictureInPicture?.handleBackground(engine: surface.engine, surface: surface)
        } else if let pictureInPicture {
            pictureInPicture.handleBackground(engine: surface.engine, surface: surface)
        } else {
            applyBackgroundPlaybackPolicy(
                surface: surface,
                settingsStore: settings,
                backgroundPaused: $pausedByBackground
            )
        }
        if let controller { persistProgress(controller) }
    }

    func refreshProxy() {
        let next = settings.playerProxyURL
        guard next != proxyURL else { return }
        proxyURL = next
        KazumiLogBuffer.player(MPVDiagnostics.sanitize(
            next == nil ? String(localized: "代理：不走代理，直连") : String(localized: "代理：走 \(String(describing: next!))")
        ))
    }

    func handleForeground() {
        if let pictureInPicture {
            pictureInPicture.handleForeground()
        } else {
            surface.setRenderingLocked(false)
            let shouldResume = settings.resumeOnForeground && pausedByBackground
            if shouldResume {
                pausedByBackground = false
                if !surface.isPlaying { surface.play() }
            }
            logLifecycleSnapshot("handleForeground.completed")
        }
    }

    // MARK: - 播放区

}
