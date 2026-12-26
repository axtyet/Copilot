import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

extension PlayerScreen {
    func persistProgress(_ controller: PlayerController) {
        persistWatchProgress(
            library: environment.library,
            privateMode: settings.privateMode,
            controller: controller,
            position: surface.currentTime,
            duration: surface.duration
        )
        guard !settings.privateMode else { return }
        environment.bangumiProgress.onPosition(
            subjectID: controller.bangumiID,
            episodeNumber: controller.currentEpisode,
            position: surface.currentTime,
            duration: surface.duration
        )
    }

    func resumeIfNeeded(library: LibraryStore, controller: PlayerController) {
        guard settings.playResume else { return }
        let pluginName = controller.effectivePluginName
        let record = pluginName.isEmpty
            ? library.record(for: controller.bangumiID)
            : library.record(for: controller.bangumiID, pluginName: pluginName)
        guard let record else { return }
        guard record.episodeNumber == controller.currentEpisode else { return }
        guard record.progressSeconds > 1 else { return }
        if record.durationSeconds > 0, record.progressSeconds >= record.durationSeconds - 5 {
            return
        }
        surface.pendingResumeTime = record.progressSeconds
    }

    // MARK: - 正在播放（控制中心 / 锁屏 / 灵动岛）

    func nowPlayingMeta(_ controller: PlayerController) -> (title: String, artwork: String) {
        let library = environment.library
        if let entry = library.entry(for: controller.bangumiID), !entry.displayName.isEmpty {
            return (entry.displayName, entry.imageURL)
        }
        if let record = library.record(for: controller.bangumiID), !record.bangumiName.isEmpty {
            return (record.bangumiName, record.imageURL)
        }
        if let name = controller.source?.itemName, !name.isEmpty {
            return (name, "")
        }
        return ("Kazumi", "")
    }

    func syncNowPlaying() {
        guard let controller else { return }
        PlayerAudioSession.shared.reapplyIfNeeded()
        guard surface.duration > 0 || surface.isPlaying else { return }
        let otherAudioPlaying = AVAudioSession.sharedInstance().isOtherAudioPlaying
        if lastOtherAudioPlaying != otherAudioPlaying {
            lastOtherAudioPlaying = otherAudioPlaying
            KazumiLogBuffer.player("音频会话：别的 App 占着=\(otherAudioPlaying ? "是" : "否")")
        }
        let meta = nowPlayingMeta(controller)
        NowPlayingCenter.shared.update(
            title: meta.title,
            episode: controller.currentEpisode,
            episodeTitle: nil,
            artworkURL: meta.artwork,
            duration: surface.duration,
            elapsed: surface.currentTime,
            isPlaying: surface.isPlaying,
            rate: surface.isStalled ? 0 : Double(surface.desiredRate),
            episodeCount: controller.episodes.count
        )
    }

    func configureNowPlayingCommands() {
        let center = NowPlayingCenter.shared
        let surface = self.surface
        center.onPlay = { [surface] in surface.play() }
        center.onPause = { [surface] in surface.pause() }
        center.onSeek = { [surface] position in
            surface.pendingResumeTime = nil
            surface.seek(to: position)
        }
        center.configureRemoteCommands()
    }

    func bindEpisodeRemoteCommands(_ controller: PlayerController) {
        let center = NowPlayingCenter.shared
        let surface = self.surface
        center.onNext = { [weak controller, surface] in
            guard let controller else {
                KazumiLogBuffer.player("遥控：下一集播放控制器已经没了")
                return
            }
            guard !controller.episodes.isEmpty else {
                KazumiLogBuffer.player("遥控：下一集集列表还是空的")
                return
            }
            guard controller.currentEpisode < controller.episodes.count else {
                KazumiLogBuffer.player("遥控：已经是最后一集（\(controller.currentEpisode)/\(controller.episodes.count)）")
                return
            }
            KazumiLogBuffer.player("遥控：切到第 \(controller.currentEpisode + 1) 集")
            surface.prepareForNewEpisode()
            let target = controller.currentEpisode + 1
            Task { await controller.selectEpisode(target) }
        }
        center.onPrevious = { [weak controller, surface] in
            guard let controller else {
                KazumiLogBuffer.player("遥控：上一集播放控制器已经没了")
                return
            }
            guard !controller.episodes.isEmpty else {
                KazumiLogBuffer.player("遥控：上一集集列表还是空的")
                return
            }
            guard controller.currentEpisode > 1 else {
                KazumiLogBuffer.player("遥控：已经是第一集")
                return
            }
            KazumiLogBuffer.player("遥控：切回第 \(controller.currentEpisode - 1) 集")
            surface.prepareForNewEpisode()
            let target = controller.currentEpisode - 1
            Task { await controller.selectEpisode(target) }
        }
    }

    // MARK: - 上一集 / 下一集

    func previousEpisode() {
        guard let controller else { return }
        guard !controller.episodes.isEmpty else { return }
        guard controller.currentEpisode > 1 else {
            surface.toastMessage = String(localized: "已经是第一集")
            return
        }
        persistProgress(controller)
        surface.prepareForNewEpisode()
        let target = controller.currentEpisode - 1
        Task { await controller.selectEpisode(target) }
    }

    func nextEpisode() {
        guard let controller else { return }
        guard !controller.episodes.isEmpty else { return }
        guard controller.currentEpisode < controller.episodes.count else {
            surface.toastMessage = "已经是最新一集"
            return
        }
        persistProgress(controller)
        surface.prepareForNewEpisode()
        let target = controller.currentEpisode + 1
        Task { await controller.selectEpisode(target) }
    }

    // MARK: - 提示

    func flashSeekHUD(_ seconds: Int) {
        withAnimation(.easeOut(duration: 0.2)) {
            gesture.gestureHUD = nil
            gesture.playPauseHUD = nil
            gesture.seekHUD = seconds
        }
        scheduleHUDHide(after: 1.2)
    }

    func flashPlayPauseHUD() {
        withAnimation(.easeOut(duration: 0.2)) {
            gesture.gestureHUD = nil
            gesture.seekHUD = nil
            gesture.playPauseHUD = surface.isPlaying ? "pause.fill" : "play.fill"
        }
        scheduleHUDHide()
    }

    func showVolumeHUD(_ value: Double) {
        let clamped = max(0, min(1, value))
        volume.lastShownVolume = clamped
        gesture.gestureHUD = GestureHUDValue(kind: .volume, value: clamped)
    }

    func observeSystemVolume() {
        volume.volumeObserver?.invalidate()
        volume.volumeObserver = nil
        volume.volumeSliderObserver?.invalidate()
        volume.volumeSliderObserver = nil
        volume.lastShownVolume = -1
        volume.isObservingVolume = true
        volume.volumeObserver = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { session, _ in
            let value = Double(session.outputVolume)
            Task { @MainActor in self.publishVolumeHUD(value) }
        }
        observeVolumeSlider()
    }

    func observeVolumeSlider(attempt: Int = 0) {
        guard volume.isObservingVolume else { return }
        if let slider = PlayerVolumeControl.shared.sliderForKeys() {
            volume.volumeSliderObserver?.invalidate()
            volume.volumeSliderObserver = slider.observe(\.value, options: [.new]) { _, change in
                guard let reported = change.newValue else { return }
                Task { @MainActor in self.publishVolumeHUD(Double(reported)) }
            }
            return
        }
        guard attempt < 8 else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, self.volume.isObservingVolume else { return }
            self.observeVolumeSlider(attempt: attempt + 1)
        }
    }

    func publishVolumeHUD(_ value: Double) {
        guard !PlayerVolumeControl.shared.isWriting else { return }
        guard gesture.dragAxis != .volume else { return }
        let clamped = max(0, min(1, value))
        guard abs(clamped - volume.lastShownVolume) > 0.0001 else { return }
        showVolumeHUD(clamped)
        scheduleHUDHide()
    }

    func scheduleHUDHide(after seconds: Double = 0.6) {
        gesture.hudHideDelay = seconds
        gesture.hudHideSerial &+= 1
    }

    // MARK: - 选集与评论

    func episodeRow(_ controller: PlayerController, index: Int) -> some View {
        let number = index + 1
        let isCurrent = number == controller.currentEpisode
        return HStack(spacing: 8) {
            Text(String(localized: "第 \(String(describing: number)) 集"))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
            Spacer(minLength: 8)
            if isCurrent {
                Image(systemName: "checkmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }

    func switchEpisode(to number: Int, controller: PlayerController) {
        guard number != controller.currentEpisode || surface.errorMessage != nil else { return }
        persistProgress(controller)
        if commentsModel.commentEpisode != nil { commentsModel.commentEpisode = number }
        surface.prepareForNewEpisode()
        Task { await controller.selectEpisode(number) }
    }

    // MARK: - 选源面板与桌面端键鼠交互（§6 / §8）

    func presentSourceSwitcherSheet(_ controller: PlayerController, fallbackTitle: String) {
        guard environment.router.pendingExternalLink == nil else { return }
        SheetTiming.begin()
        let infoController: InfoController
        if let existing = menu.playerSourceController, existing.item.id == bangumiID {
            infoController = existing
        } else if let shared = SourceSheetCoordinator.shared.cachedController(for: bangumiID) {
            menu.playerSourceController = shared
            infoController = shared
        } else {
            let entry = environment.library.entry(for: bangumiID)
            let item = BangumiSubjectCache.shared.item(for: bangumiID)
                ?? BangumiItem(
                    id: bangumiID,
                    name: entry?.name ?? fallbackTitle,
                    nameCn: entry?.nameCn ?? fallbackTitle
                )
            let created = InfoController(item: item, plugins: environment.plugins)
            if let cachedEpisodes = BangumiSubjectCache.shared.memoryEpisodes(for: bangumiID),
               created.episodes.isEmpty {
                created.replaceEpisodes(cachedEpisodes)
            }
            SourceSheetCoordinator.shared.cacheController(created)
            menu.playerSourceController = created
            infoController = created
        }

        SourceSheetCoordinator.shared.present(
            controller: infoController,
            onPlay: { pluginName, result in
                SourceSheetCoordinator.shared.dismiss()
                persistProgress(controller)
                episodes.downloadSelection.removeAll()
                surface.prepareForNewEpisode()
                let point = environment.library.resumePoint(for: bangumiID, pluginName: pluginName)
                let newSource = PlaybackSource(
                    pluginName: pluginName,
                    itemName: result.name,
                    detailURL: result.src,
                    directMediaURL: MediaUtility.isMediaURL(result.src) ? result.src : nil
                )
                Task {
                    await controller.switchSource(newSource, preferredRoad: point?.road)
                }
            },
            onOpenRuleShop: {
                menu.openRuleShopAfterSourceSheet = true
                SourceSheetCoordinator.shared.dismiss()
            }
        )
    }

    func handleSurfaceHover(_ phase: HoverPhase) {
        switch phase {
        case .active(let location):
            if !pointer.hasDetectedPointer {
                pointer.hasDetectedPointer = true
            }
            if let last = pointer.lastHoverLocation,
               hypot(location.x - last.x, location.y - last.y) < 1.0 {
                return
            }
            pointer.lastHoverLocation = location
            pointer.pointerCursorHidden = false
            if !feedback.isLocked {
                showControls()
            }
            pointer.pointerIdleHideArmed = true
            pointer.pointerIdleHideSerial &+= 1
        case .ended:
            pointer.lastHoverLocation = nil
            pointer.pointerCursorHidden = false
            pointer.pointerIdleHideArmed = false
            pointer.pointerIdleHideSerial &+= 1
        }
    }

    var currentEffectiveVolume: Double {
        #if targetEnvironment(macCatalyst)
        return surface.isMuted ? 0 : surface.volume
        #else
        if PlayerVolumeControl.shared.sliderForKeys() != nil {
            return surface.isMuted ? 0 : PlayerVolumeControl.shared.current
        }
        return surface.isMuted ? 0 : surface.volume
        #endif
    }

    func adjustPlayerVolume(to rawValue: Double) {
        let clamped = min(max(rawValue, 0), 1)
        #if targetEnvironment(macCatalyst)
        surface.setVolume(clamped)
        #else
        if PlayerVolumeControl.shared.sliderForKeys() != nil {
            if surface.isMuted, clamped > 0.001 {
                surface.setMuted(false)
            }
            PlayerVolumeControl.shared.set(clamped)
        } else {
            surface.setVolume(clamped)
        }
        #endif
        showVolumeHUD(clamped)
    }

    func stepPlayerVolume(by delta: Double) {
        let base = surface.isMuted ? 0 : currentEffectiveVolume
        let target = min(max(base + delta, 0), 1)
        adjustPlayerVolume(to: target)
        scheduleHUDHide()
        noteInteraction()
    }

    func togglePlayerMute() {
        surface.toggleMute()
        let display = surface.isMuted ? 0 : currentEffectiveVolume
        showVolumeHUD(display)
        scheduleHUDHide()
    }

    func handlePlayerKeyPress(_ press: KeyPress) -> KeyPress.Result {
        guard !danmakuFieldFocused,
              !controls.isEditingSkipSeconds,
              menu.activeSheet == nil,
              !SourceSheetCoordinator.shared.isPresented
        else {
            return .ignored
        }

        if press.key == .escape {
            if episodes.showsEpisodesPanel {
                closeEpisodesPanel()
                return .handled
            }
            if isFullscreen {
                exitFullscreen()
                return .handled
            }
            return .ignored
        }

        guard !feedback.isLocked else { return .ignored }

        switch press.key {
        case .space:
            surface.togglePlay()
            flashPlayPauseHUD()
            showControlsBriefly()
            return .handled
        case .leftArrow:
            guard controller?.playbackURL != nil else { return .ignored }
            surface.seek(to: max(0, surface.currentTime - 5))
            flashSeekHUD(-5)
            showControlsBriefly()
            return .handled
        case .rightArrow:
            guard controller?.playbackURL != nil else { return .ignored }
            surface.skipForward(seconds: 5)
            flashSeekHUD(5)
            showControlsBriefly()
            return .handled
        case .upArrow:
            stepPlayerVolume(by: 0.05)
            return .handled
        case .downArrow:
            stepPlayerVolume(by: -0.05)
            return .handled
        default:
            return .ignored
        }
    }
}
