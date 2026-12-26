import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

extension PlayerScreen {
    var ignoresWindowEdges: Bool {
        isFullscreen
    }

    var boxAspectRatio: CGFloat {
        if isFullscreen {
            let window = hostWindowSize(fallback: containerSize)
            if window.width > 0, window.height > 0 {
                return window.width / window.height
            }
            if containerSize.width > 0, containerSize.height > 0 {
                return containerSize.width / containerSize.height
            }
            return 16.0 / 9.0
        }
        if isWideSplitLayout {
            let totalWidth = max(1, containerSize.width)
            let totalHeight = max(1, containerSize.height)
            let leftWidth = max(1, totalWidth - Self.wideSidebarWidth(for: totalWidth))
            let idealHeight = (leftWidth / max(playback.aspectRatioMode.frameAspectRatio, 0.1)).rounded()
            let maxPlayerHeight = max(180, totalHeight - Self.minWideInfoHeight)
            let playerHeight = max(1, min(idealHeight, maxPlayerHeight))
            return leftWidth / playerHeight
        }
        return playback.aspectRatioMode.frameAspectRatio
    }

    var isWideToolbar: Bool {
        isFullscreen || surfaceWidth >= 600
    }

    var toolbarHitSize: CGFloat {
        isWideToolbar ? 44 : 40
    }

    var l1SymbolSize: CGFloat {
        isWideToolbar ? 20 : 18
    }

    var l2SymbolSize: CGFloat { 18 }

    var l2ComplexSymbolSize: CGFloat { 18 }

    var sameOrientationSafeSnapshot: EdgeInsets {
        containerSize.width > containerSize.height
            ? landscapeSafeInsetsSnapshot
            : portraitSafeInsetsSnapshot
    }

    var effectiveTopBarPadding: CGFloat {
        guard isFullscreen else { return Self.playerTopInset }
        return max(8, fullscreenBottomPadding - 7)
    }

    var controlLeadingPadding: CGFloat {
        guard isFullscreen else { return 16 }
        if usesInlineFullscreen { return 28 }
        let safeLeading = max(
            containerInsets.leading,
            sameOrientationSafeSnapshot.leading,
            hostWindowSafeInsets.leading
        )
        return max(28, safeLeading + 16)
    }

    var controlTrailingPadding: CGFloat {
        guard isFullscreen else { return 16 }
        if usesInlineFullscreen { return 28 }
        let safeTrailing = max(
            containerInsets.trailing,
            sameOrientationSafeSnapshot.trailing,
            hostWindowSafeInsets.trailing
        )
        return max(28, safeTrailing + 16)
    }

    var fullscreenBottomPadding: CGFloat {
        max(16, max(containerInsets.bottom, sameOrientationSafeSnapshot.bottom))
    }

    var activeTopBarOccupiedHeight: CGFloat {
        controlsShown ? (effectiveTopBarPadding + 44) : 0
    }

    @ViewBuilder
    func playerArea(_ controller: PlayerController) -> some View {
        ZStack {
            interactiveSurface(controller)

            ScreenshotFlashView(progress: feedback.screenshotFlash)
                .allowsHitTesting(false)

            PlayerLoadingHUDOverlay(
                surface: surface,
                isPlayPauseHUDVisible: gesture.playPauseHUD != nil,
                hasPlaybackURL: controller.playbackURL != nil
            )

            if let error = surface.errorMessage {
                PlayerErrorOverlay(message: error, controller: controller, surface: surface) {
                    SourceSheetCoordinator.shared.markFailedReturnToSources(bangumiID: bangumiID)
                    dismiss()
                }
            }

            GeometryReader { proxy in
                let maskFades = Self.maskFadeLengths(
                    videoHeight: proxy.size.height,
                    topBarHeight: effectiveTopBarPadding + 44,
                    isFullscreen: isFullscreen,
                    usesWideTransport: proxy.size.width >= 600 || (isFullscreen && !usesInlineFullscreen)
                )
                let maskWidth: CGFloat? = isFullscreen
                    ? proxy.size.width + Self.maskTopOvershoot * 2
                    : nil
                PlayerControlLayer(
                    controller: controller,
                    width: proxy.size.width,
                    surface: surface,
                    menu: menu,
                    controls: controls,
                    danmaku: danmaku,
                    playback: playback,
                    episodes: episodes,
                    feedback: feedback,
                    pointer: pointer,
                    gesture: gesture,
                    isFullscreen: isFullscreen,
                    usesInlineFullscreen: usesInlineFullscreen,
                    controlsShown: controlsShown,
                    showsDesktopVolume: showsDesktopVolume,
                    showsInlineSuperResolution: showsInlineSuperResolution,
                    title: nowPlayingMeta(controller).title,
                    currentCollectType: currentCollectType,
                    collectSymbolName: collectSymbolName,
                    currentEffectiveVolume: currentEffectiveVolume,
                    controllerPhase: controllerPhase,
                    toolbarHitSize: toolbarHitSize,
                    l1SymbolSize: l1SymbolSize,
                    l2SymbolSize: l2SymbolSize,
                    pictureInPictureActive: pictureInPictureActive,
                    pictureInPictureSupported: AVPictureInPictureController.isPictureInPictureSupported()
                        && settings.hardwareDecodeMode == .videotoolboxCopy,
                    l2ComplexSymbolSize: l2ComplexSymbolSize,
                    leadingPadding: controlLeadingPadding,
                    trailingPadding: controlTrailingPadding,
                    topPadding: effectiveTopBarPadding,
                    fullscreenBottomPadding: fullscreenBottomPadding,
                    colorScheme: colorScheme,
                    danmakuFieldFocused: $danmakuFieldFocused,
                    onReturn: {
                        logLifecycleSnapshot("returnButton.tapped")
                        if isPlaybackFailed {
                            SourceSheetCoordinator.shared.markFailedReturnToSources(bangumiID: bangumiID)
                        }
                        dismiss()
                    },
                    onOpenSheet: openSheet,
                    onHandleDanmakuButton: handleDanmakuButton,
                    onTogglePictureInPicture: toggleManualPictureInPicture,
                    onApplyCollectType: applyCollectType,
                    onStartSleepTimer: { startSleepTimer(minutes: $0) },
                    onCancelSleepTimer: cancelSleepTimer,
                    onPinControlsWhileMenuOpen: pinControlsWhileMenuOpen,
                    onCloseMenu: closeMenu,
                    onApplySuperResolution: applySuperResolution,
                    onNoteInteraction: noteInteraction,
                    onFlashPlayPauseHUD: flashPlayPauseHUD,
                    onToggleFullscreen: toggleFullscreen,
                    onApplySpeed: applySpeed,
                    onOpenEpisodesPanel: openEpisodesPanel,
                    onCloseEpisodesPanel: closeEpisodesPanel,
                    onTogglePlayerMute: togglePlayerMute,
                    onAdjustPlayerVolume: { adjustPlayerVolume(to: $0) },
                    onScrub: onScrub,
                    formatTime: timeText,
                    onShowControls: showControls,
                    onScheduleControlsHide: scheduleControlsHide,
                    onShowControlsBriefly: showControlsBriefly,
                    onToggleSurfaceLock: toggleSurfaceLock,
                    onScreenshot: takeScreenshot
                )
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .background(alignment: .top) {
                        PlayerTopControlMask(fadeHeight: maskFades.top)
                            .frame(width: maskWidth)
                            .offset(y: -Self.maskTopOvershoot)
                            .opacity(controlsShown ? 1 : 0)
                            .animation(.easeOut(duration: 0.2), value: controlsShown)
                    }
                    .background(alignment: .bottom) {
                        PlayerBottomControlMask(fadeHeight: maskFades.bottom)
                            .frame(width: maskWidth)
                            .opacity(controlsShown ? 1 : 0)
                            .animation(.easeOut(duration: 0.2), value: controlsShown)
                    }
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
            .ignoresSafeArea(.container, edges: videoIgnoredSafeAreaEdges)

            if let gestureHUD = gesture.gestureHUD {
                PlayerHUDQuarterContainer { PlayerGestureHUDView(hud: gestureHUD) }
            } else if let seekHUD = gesture.seekHUD {
                PlayerHUDQuarterContainer { PlayerSeekHUDView(seconds: seekHUD, targetText: gesture.seekDragTarget.map { timeText($0) }) }
            }
            if let superResolutionHUD = feedback.superResolutionHUD {
                PlayerHUDQuarterContainer {
                    Text(superResolutionHUD)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 32)
                        .playerGlass(in: Capsule(style: .continuous))
                        .shadow(color: .black.opacity(0.28), radius: 8, y: 2)
                }
                .transition(.opacity)
            }
            if let playPauseHUD = gesture.playPauseHUD, gesture.gestureHUD == nil, gesture.seekHUD == nil {
                PlayerHUDCenterContainer { PlayerPlayPauseBubble(symbol: playPauseHUD) }
                    .transition(.opacity)
            }

            if skipPill.isVisible {
                SkipSegmentPillView(model: skipPill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, skipPillTrailingInset)
                    .padding(.bottom, skipPillBottomInset)
                    .animation(.easeOut(duration: 0.2), value: controlsShown)
            }

            if playback.isTemporarySpeed {
                PlayerHUDQuarterContainer { PlayerTemporarySpeedCapsule(rate: surface.desiredRate) }
                    .transition(.opacity)
            }
            if let message = surface.hudToastMessage {
                PlayerHUDQuarterContainer {
                    PlayerHUDToastBubble(message: message)
                        .task(id: "\(gesture.hudToastSerial)|\(message)") {
                            await surface.hideToast(message, slot: .hud)
                        }
                }
                .transition(.opacity)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.large)
        .environment(\.colorScheme, .dark)
        .modifier(PlayerBoxModifier(fillsWindow: isFullscreen,
                                    aspectRatio: boxAspectRatio))
        .ignoresSafeArea(.container, edges: videoIgnoredSafeAreaEdges)
        .background(Color.black)
        .background(
            SystemVolumeHost()
                .frame(width: 1, height: 1)
                .opacity(0.01)
        )
        .background {
            KazumiWindowRectReader { rect in
                playerAreaWindowFrame = rect
            }
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            surfaceWidth = size.width
        }
    }

    func interactiveSurface(_ controller: PlayerController) -> some View {
        GeometryReader { proxy in
            let videoBoxSize = proxy.size
            let gestureWidth = max(1, proxy.size.width)
            let gestureHeight = max(1, proxy.size.height)
            let allowsSurfaceDrag = (settings.brightnessVolumeGesture
                || settings.horizontalSeekGestureEnabled) && !feedback.isLocked

            ZStack {
                Color.black
                videoSurface(controller, videoMinYInPlayerArea: 0)
                    .frame(width: videoBoxSize.width, height: videoBoxSize.height)
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                handleSurfaceHover(phase)
            }
            .modifier(
                SurfaceTouchGesturesModifier(
                    isEnabled: controller.playbackURL != nil || feedback.isLocked,
                    isSurfaceLocked: feedback.isLocked,
                    width: gestureWidth,
                    onDoubleTap: { x in handleSurfaceDoubleTap(at: x, width: gestureWidth) },
                    onSingleTap: { handleSurfaceTap() },
                    dragGesture: surfaceDragGesture(
                        width: gestureWidth,
                        height: gestureHeight,
                        allowsDrag: allowsSurfaceDrag,
                        allowsHorizontalSeek: settings.horizontalSeekGestureEnabled,
                        allowsVerticalAdjust: settings.brightnessVolumeGesture
                    ),
                    isLongPressEnabled: settings.longPressSpeedGestureEnabled,
                    onLongPressTriggered: { gesture.lastLongPressAt = Date() },
                    onPressingChanged: { pressing in
                        gesture.surfacePressArmed = pressing && !feedback.isLocked
                        gesture.surfacePressSerial &+= 1
                        if !gesture.surfacePressArmed {
                            endTemporarySpeed()
                        }
                    }
                )
            )
        }
    }

    func surfaceDragGesture(
        width: CGFloat,
        height: CGFloat,
        allowsDrag: Bool,
        allowsHorizontalSeek: Bool,
        allowsVerticalAdjust: Bool
    ) -> some Gesture {
        DragGesture(
            minimumDistance: allowsDrag ? Self.directionLockThreshold : .greatestFiniteMagnitude,
            coordinateSpace: .global
        )
            .onChanged { value in
                let window = hostWindowSize(fallback: CGSize(width: width, height: height))
                if playback.isTemporarySpeed {
                    gesture.dragAxis = .ignored
                    gesture.dragOriginOffset = 0
                    return
                }
                if gesture.dragAxis == nil {
                    guard value.startLocation.y > Self.gestureEdgeGuard,
                          value.startLocation.y < window.height - Self.gestureEdgeGuard else {
                        gesture.dragAxis = .ignored
                        gesture.dragOriginOffset = 0
                        return
                    }
                    let absW = abs(value.translation.width)
                    let absH = abs(value.translation.height)
                    if absW > absH * 1.35 {
                        guard allowsHorizontalSeek else {
                            gesture.dragAxis = .ignored
                            gesture.dragOriginOffset = 0
                            return
                        }
                        if isFullscreen, value.startLocation.x < 16, value.translation.width > 0 {
                            gesture.dragAxis = .ignored
                            gesture.dragOriginOffset = 0
                            return
                        }
                        gesture.dragAxis = .seek
                        gesture.dragOriginOffset = value.translation.width
                        gesture.seekDragStart = surface.currentTime
                        gesture.seekDragTarget = surface.currentTime
                    } else if absH > absW * 1.35 {
                        guard allowsVerticalAdjust else {
                            gesture.dragAxis = .ignored
                            gesture.dragOriginOffset = 0
                            return
                        }
                        if isFullscreen, value.startLocation.y > window.height - Self.bottomSystemStrip {
                            gesture.dragAxis = .ignored
                            gesture.dragOriginOffset = 0
                            return
                        }
                        let splitMidX = isWideSplitLayout
                            ? (containerInsets.leading + width / 2)
                            : (window.width / 2)
                        if value.startLocation.x < splitMidX {
                            gesture.dragAxis = .brightness
                            gesture.dragValueStart = Double(Self.hostScreen?.brightness ?? 0)
                        } else {
                            gesture.dragAxis = .volume
                            gesture.dragValueStart = currentEffectiveVolume
                        }
                        gesture.dragOriginOffset = value.translation.height
                    } else {
                        gesture.dragAxis = .ignored
                        gesture.dragOriginOffset = 0
                        return
                    }
                }
                if gesture.dragAxis != nil, gesture.dragAxis != .ignored {
                    if gesture.surfacePressArmed {
                        gesture.surfacePressArmed = false
                        gesture.surfacePressSerial &+= 1
                    }
                    if abs(value.translation.height) > 24 || abs(value.translation.width) > 24 {
                        endTemporarySpeed()
                    }
                }
                switch gesture.dragAxis {
                case .seek:
                    guard let start = gesture.seekDragStart else { return }
                    let moved = value.translation.width - gesture.dragOriginOffset
                    let seconds = Double(moved) / Double(max(1, width)) * 180
                    let limit = max(0, surface.duration - 0.5)
                    let target = min(max(0, start + seconds), limit)
                    gesture.seekDragTarget = target
                    gesture.seekHUD = Int((target - start).rounded())
                    if controls.controlsVisible {
                        noteInteraction()
                    }
                case .brightness, .volume:
                    guard let start = gesture.dragValueStart else { return }
                    let windowHeight = Double(max(1, window.height))
                    let level = gesture.dragAxis == .brightness ? windowHeight * 2 : windowHeight * 3
                    let moved = value.translation.height - gesture.dragOriginOffset
                    let delta = Double(-moved) / level
                    let target = min(1, max(0, start + delta))
                    if gesture.dragAxis == .brightness {
                        Self.hostScreen?.brightness = CGFloat(target)
                        gesture.gestureHUD = GestureHUDValue(kind: .brightness, value: target)
                    } else {
                        adjustPlayerVolume(to: target)
                    }
                case .ignored, .none:
                    break
                }
            }
            .onEnded { _ in
                let wasSeeking = gesture.dragAxis == .seek
                if wasSeeking,
                   let start = gesture.seekDragStart,
                   let target = gesture.seekDragTarget,
                   abs(target - start) >= 1 {
                    surface.seek(to: target)
                }
                gesture.dragAxis = nil
                gesture.dragValueStart = nil
                gesture.seekDragStart = nil
                gesture.seekDragTarget = nil
                gesture.dragOriginOffset = 0
                scheduleHUDHide(after: wasSeeking ? 1.2 : 0.6)
            }
    }

    var danmakuStyle: DanmakuOverlayView.Style {
        var style = DanmakuOverlayView.Style()
        style.enabled = danmaku.danmakuEnabled
        style.opacity = settings.danmakuOpacity
        style.fontSize = settings.danmakuFontSize
        style.area = settings.danmakuArea
        style.duration = settings.danmakuDuration
        style.lineHeight = settings.danmakuLineHeight
        style.followSpeed = settings.danmakuFollowSpeed
        style.showTop = settings.danmakuTop
        style.showBottom = settings.danmakuBottom
        style.showScroll = settings.danmakuScroll
        style.massive = settings.danmakuMassive
        style.deduplication = settings.danmakuDeduplication
        style.showBiliBili = settings.danmakuBiliBiliSource
        style.showGamer = settings.danmakuGamerSource
        style.showDanDan = settings.danmakuDanDanSource
        style.border = settings.danmakuBorder
        style.borderSize = settings.danmakuBorderSize
        style.useColor = settings.danmakuColor
        style.fontWeight = settings.danmakuFontWeight
        style.filterRules = settings.danmakuFilterRules
        return style
    }

    func effectiveDanmakuTopInset(videoMinYInPlayerArea: CGFloat) -> CGFloat {
        if controlsShown {
            return max(0, activeTopBarOccupiedHeight - videoMinYInPlayerArea)
        }
        return isFullscreen ? max(0, containerInsets.top - videoMinYInPlayerArea) : 0
    }

    @ViewBuilder
    func videoSurface(
        _ controller: PlayerController,
        videoMinYInPlayerArea: CGFloat = 0
    ) -> some View {
        ZStack {
            Color.black

            if let text = controller.playbackURL, let url = URL(string: text) {
                MPVPlayerContainer(
                    url: url,
                    referer: controller.referer,
                    userAgent: controller.userAgent,
                    cookie: controller.playbackCookieHeader(for: text),
                    proxyURL: proxyURL,
                    shaderPaths: settings.playbackSuperResolutionMode.shaderPaths,
                    fillMode: playback.aspectRatioMode.fillMode,
                    videoAspectOverride: playback.aspectRatioMode.videoAspectOverride,
                    danmaku: controller.danmakuComments,
                    danmakuStyle: danmakuStyle,
                    danmakuPlaybackRate: playback.isTemporarySpeed ? settings.longPressSpeed : Double(playback.playbackRate),
                    danmakuTopInset: effectiveDanmakuTopInset(videoMinYInPlayerArea: videoMinYInPlayerArea),
                    hidesPointer: pointer.pointerCursorHidden && !controlsShown,
                    lowMemoryMode: settings.lowMemoryMode,
                    hardwareDecodeEnabled: settings.hardwareDecodeEnabled,
                    hardwareDecodeMode: settings.hardwareDecodeMode,
                    backgroundAutoPiP: settings.backgroundAutoPiP,
                    surface: surface
                )
                .id("mpv-player")
            } else {
                PlayerStatusOverlay(controller: controller, surface: surface, isFullscreen: isFullscreen) {
                    SourceSheetCoordinator.shared.markFailedReturnToSources(bangumiID: bangumiID)
                    dismiss()
                }
            }
        }
    }

}
