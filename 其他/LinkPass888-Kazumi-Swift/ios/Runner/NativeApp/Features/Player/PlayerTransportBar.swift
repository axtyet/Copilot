import SwiftUI

enum PlayerTransportMetrics {
    static let portraitBottomInset: CGFloat = 0
    static let portraitHeight: CGFloat = 52
    static let landscapeContentHeight: CGFloat = 80
}

struct PlayerTransportBar<DanmakuFieldContent: View>: View {
    var controller: PlayerController
    var width: CGFloat
    var surface: PlayerSurfaceModel
    var controls: PlayerControlModel
    var playback: PlayerPlaybackModel
    var episodes: PlayerEpisodePanelModel
    var danmaku: PlayerDanmakuModel
    var pointer: PlayerPointerModel
    var gesture: PlayerGestureModel
    var isFullscreen: Bool
    var usesInlineFullscreen: Bool
    var controlsShown: Bool
    var showsDesktopVolume: Bool
    var showsInlineSuperResolution: Bool
    var currentEffectiveVolume: Double
    var toolbarHitSize: CGFloat
    var l1SymbolSize: CGFloat
    var l2SymbolSize: CGFloat
    var l2ComplexSymbolSize: CGFloat
    var leadingPadding: CGFloat
    var trailingPadding: CGFloat
    var fullscreenBottomPadding: CGFloat
    var colorScheme: ColorScheme
    var onNoteInteraction: () -> Void
    var onFlashPlayPauseHUD: () -> Void
    var onToggleFullscreen: () -> Void
    var onDanmakuButtonTap: () -> Void
    var onDanmakuSettingsTap: () -> Void
    var onApplySuperResolution: (SuperResolutionMode) -> Void
    var onApplySpeed: (Float) -> Void
    var onPinControlsWhileMenuOpen: () -> Void
    var onOpenEpisodesPanel: () -> Void
    var onCloseEpisodesPanel: () -> Void
    var onTogglePlayerMute: () -> Void
    var onAdjustPlayerVolume: (Double) -> Void
    var onScrub: (Bool) -> Void
    var formatTime: (Double) -> String
    @ViewBuilder var danmakuField: () -> DanmakuFieldContent

    @Environment(SettingsStore.self) private var settings

    var body: some View {
        Group {
            if width >= 600 || (isFullscreen && !usesInlineFullscreen) {
                landscapeTransport(controller)
            } else {
                portraitTransport(controller)
            }
        }
    }

    private func portraitTransport(_ controller: PlayerController) -> some View {
        let activeSegments = settings.aniSkipLookup ? controller.skipSegments : .empty
        return HStack(spacing: 4) {
            playPauseButton
            scrubber(height: 40, skipSegments: activeSegments)
            timeLabel
            speedButton
            if isFullscreen {
                aspectRatioButton
            }
            fullscreenButton
        }
        .padding(.leading, leadingPadding)
        .padding(.trailing, trailingPadding)
        .frame(height: PlayerTransportMetrics.portraitHeight)
        .padding(.bottom, isFullscreen ? fullscreenBottomPadding : PlayerTransportMetrics.portraitBottomInset)
    }

    private func landscapeTransport(_ controller: PlayerController) -> some View {
        let activeSegments = settings.aniSkipLookup ? controller.skipSegments : .empty

        return VStack(spacing: 0) {
            PlayerLandscapeProgressRowView(
                surface: surface,
                isVisible: controlsShown,
                externalSeekTarget: gesture.seekDragTarget,
                skipSegments: activeSegments,
                markerColor: KazumiPalette.accent(for: .dark, theme: settings.themeColor).opacity(0.75),
                isScrubbing: Binding(get: { controls.isScrubbing }, set: { controls.isScrubbing = $0 }),
                scrubValue: Binding(get: { controls.scrubValue }, set: { controls.scrubValue = $0 }),
                scrubFingerX: Binding(get: { controls.scrubFingerX }, set: { controls.scrubFingerX = $0 }),
                onScrub: onScrub,
                formatTime: formatTime
            )
            .padding(.leading, leadingPadding + (isFullscreen ? PlayerFullscreenMetrics.leadingGlyphInset : 0))
            .padding(.trailing, trailingPadding + (isFullscreen ? PlayerFullscreenMetrics.trailingGlyphInset(toolbarHitSize: toolbarHitSize, symbolSize: l2SymbolSize) : 0))
            .frame(height: 36)
            .offset(y: isFullscreen ? 8 : 0)

            HStack(spacing: 4) {
                playPauseButton
                nextEpisodeButton(controller)
                if showsDesktopVolume {
                    desktopVolumeControl
                }
                PlayerDanmakuButton(danmaku: danmaku, toolbarHitSize: toolbarHitSize, l2SymbolSize: l2SymbolSize, onTap: onDanmakuButtonTap)
                if isFullscreen {
                    PlayerDanmakuSettingsButton(toolbarHitSize: toolbarHitSize, l2SymbolSize: l2SymbolSize, colorScheme: colorScheme, onTap: onDanmakuSettingsTap)
                }
                danmakuField()
                    .frame(maxWidth: .infinity)
                if showsInlineSuperResolution {
                    superResolutionButton
                }
                speedButton
                if isFullscreen {
                    aspectRatioButton
                    episodesButton
                }
                fullscreenButton
            }
            .padding(.leading, leadingPadding)
            .padding(.trailing, trailingPadding)
            .frame(height: 44)
        }
        .padding(.bottom, isFullscreen ? fullscreenBottomPadding : 0)
    }

    private var timeLabel: some View {
        PlayerCompactTimeLabelView(
            surface: surface,
            isVisible: controlsShown,
            externalSeekTarget: gesture.seekDragTarget,
            isScrubbing: controls.isScrubbing,
            scrubValue: controls.scrubValue,
            formatTime: formatTime
        )
    }

    private var desktopVolumeControl: some View {
        let level = surface.isMuted ? 0 : currentEffectiveVolume
        let symbol: String = if level <= 0.001 {
            "speaker.slash.fill"
        } else if level <= 0.4 {
            "speaker.wave.1.fill"
        } else {
            "speaker.wave.2.fill"
        }

        return HStack(spacing: 4) {
            PlayerIconButton(hitSize: toolbarHitSize) {
                onTogglePlayerMute()
                onNoteInteraction()
            } content: {
                Image(systemName: symbol)
                    .playerIcon(pointSize: l2SymbolSize, weight: .medium, optical: .solid)
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
            }
            .accessibilityLabel(level <= 0.001 ? String(localized: "取消静音") : String(localized: "静音"))

            if pointer.isHoveringVolumeControl {
                GeometryReader { proxy in
                    let trackWidth = max(1, proxy.size.width)
                    ZStack(alignment: .leading) {
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(.white.opacity(0.3))
                                .frame(height: 4)
                            Rectangle()
                                .fill(.white)
                                .frame(width: trackWidth * level, height: 4)
                        }
                        .frame(width: trackWidth, height: 4, alignment: .leading)
                        .clipShape(Capsule())

                        Circle()
                            .fill(.white)
                            .frame(width: 10, height: 10)
                            .offset(x: min(max(trackWidth * level - 5, 0), max(trackWidth - 10, 0)))
                        Color.clear
                            .contentShape(Rectangle())
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { drag in
                                let ratio = min(max(drag.location.x / trackWidth, 0), 1)
                                onAdjustPlayerVolume(Double(ratio))
                                onNoteInteraction()
                            }
                    )
                }
                .frame(width: 68, height: 36)
                .padding(.trailing, 4)
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .leading)))
                .accessibilityLabel(String(localized: "音量"))
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active:
                pointer.volumeHoverDismissArmed = false
                pointer.volumeHoverDismissSerial &+= 1
                if !pointer.isHoveringVolumeControl {
                    withAnimation(.easeOut(duration: 0.16)) {
                        pointer.isHoveringVolumeControl = true
                    }
                }
            case .ended:
                pointer.volumeHoverDismissArmed = true
                pointer.volumeHoverDismissSerial &+= 1
            }
        }
    }

    private var playPauseButton: some View {
        PlayerIconButton(hitSize: 44) {
            surface.togglePlay()
            onFlashPlayPauseHUD()
            onNoteInteraction()
        } content: {
            Image(systemName: surface.isPlaying ? "pause.fill" : "play.fill")
                .playerIcon(
                    pointSize: l1SymbolSize,
                    weight: .semibold,
                    optical: .standard,
                    renderingMode: .monochrome
                )
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
        }
        .accessibilityLabel(surface.isPlaying ? String(localized: "暂停") : String(localized: "播放"))
    }

    private var fullscreenButton: some View {
        PlayerIconButton(hitSize: toolbarHitSize) {
            onToggleFullscreen()
        } content: {
            Image(systemName: isFullscreen
                ? "arrow.down.right.and.arrow.up.left"
                : "arrow.up.left.and.arrow.down.right")
                .playerIcon(pointSize: l2SymbolSize, weight: .medium, optical: .detailed)
                .foregroundStyle(.white)
        }
        .accessibilityLabel(isFullscreen ? String(localized: "退出全屏") : String(localized: "全屏"))
    }

    private func nextEpisodeButton(_ controller: PlayerController) -> some View {
        let hasNext = controller.currentEpisode < controller.episodes.count
        return PlayerIconButton(hitSize: toolbarHitSize) {
            guard hasNext else { return }
            onNoteInteraction()
            Task { await controller.selectEpisode(controller.currentEpisode + 1) }
        } content: {
            Image(systemName: "forward.end.fill")
                .playerIcon(pointSize: l2SymbolSize, weight: .medium, optical: .solid)
                .foregroundStyle(.white.opacity(hasNext ? 1 : 0.35))
        }
        .disabled(!hasNext)
        .accessibilityLabel(String(localized: "下一集"))
    }

    private var superResolutionButton: some View {
        PlayerIconButton(hitSize: toolbarHitSize) {
            SystemMenuButton(
                selection: .init(options: SuperResolutionMode.allCases.map { mode in
                    .init(title: mode.title, isSelected: settings.playbackSuperResolutionMode == mode) {
                        onApplySuperResolution(mode)
                    }
                }),
                title: nil,
                symbol: "wand.and.stars",
                accessibilityLabel: String(localized: "超分辨率 \(String(describing: settings.playbackSuperResolutionMode.title))"),
                symbolSize: l2ComplexSymbolSize,
                symbolWeight: .medium,
                symbolOptical: .detailed,
                hitSize: toolbarHitSize,
                onOpen: { onPinControlsWhileMenuOpen() }
            )
        }
    }

    private var speedButton: some View {
        PlayerIconButton(hitSize: toolbarHitSize) {
            SystemMenuButton(
                selection: .init(options: PlaybackSpeed.all.map { rate in
                    .init(
                        title: speedText(rate),
                        isSelected: abs(playback.playbackRate - Float(rate)) < 0.01
                    ) {
                        onApplySpeed(Float(rate))
                        onNoteInteraction()
                    }
                }),
                title: nil,
                symbol: "speedometer",
                accessibilityLabel: String(localized: "倍速 \(String(describing: speedText(Double(playback.playbackRate))))"),
                symbolSize: l2ComplexSymbolSize,
                symbolWeight: .medium,
                symbolOptical: .standard,
                hitSize: toolbarHitSize,
                onOpen: { onPinControlsWhileMenuOpen() }
            )
        }
    }

    private var aspectRatioButton: some View {
        PlayerIconButton(hitSize: toolbarHitSize) {
            SystemMenuButton(
                selection: .init(options: PlayerAspectRatioMode.allCases.map { mode in
                    .init(title: mode.label, isSelected: playback.aspectRatioMode == mode) {
                        playback.aspectRatioMode = mode
                        onNoteInteraction()
                    }
                }),
                title: nil,
                symbol: "aspectratio",
                accessibilityLabel: String(localized: "视频比例 \(String(describing: playback.aspectRatioMode.label))"),
                symbolSize: l2SymbolSize,
                symbolWeight: .medium,
                symbolOptical: .detailed,
                hitSize: toolbarHitSize,
                onOpen: { onPinControlsWhileMenuOpen() }
            )
        }
    }

    private var episodesButton: some View {
        PlayerIconButton(hitSize: toolbarHitSize) {
            if episodes.showsEpisodesPanel {
                onCloseEpisodesPanel()
            } else {
                onOpenEpisodesPanel()
            }
        } content: {
            Image(systemName: "list.bullet")
                .playerIcon(pointSize: l2SymbolSize, weight: .medium)
                .foregroundStyle(.white)
        }
        .accessibilityLabel(String(localized: "选集"))
    }

    private func scrubber(
        height: CGFloat = 44,
        skipSegments: SkipSegments = .empty
    ) -> some View {
        PlayerScrubberView(
            surface: surface,
            isVisible: controlsShown,
            externalSeekTarget: gesture.seekDragTarget,
            height: height,
            skipSegments: skipSegments,
            markerColor: KazumiPalette.accent(for: .dark, theme: settings.themeColor).opacity(0.75),
            isScrubbing: Binding(get: { controls.isScrubbing }, set: { controls.isScrubbing = $0 }),
            scrubValue: Binding(get: { controls.scrubValue }, set: { controls.scrubValue = $0 }),
            scrubFingerX: Binding(get: { controls.scrubFingerX }, set: { controls.scrubFingerX = $0 }),
            onScrub: onScrub,
            formatTime: formatTime
        )
    }

    private func speedText(_ value: Double) -> String { PlaybackSpeed.label(value) }
}
