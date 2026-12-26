import SwiftUI

struct PlayerControlLayer: View {
    var controller: PlayerController
    var width: CGFloat
    var surface: PlayerSurfaceModel
    var menu: PlayerMenuModel
    var controls: PlayerControlModel
    var danmaku: PlayerDanmakuModel
    var playback: PlayerPlaybackModel
    var episodes: PlayerEpisodePanelModel
    var feedback: PlayerSurfaceFeedbackModel
    var pointer: PlayerPointerModel
    var gesture: PlayerGestureModel
    var isFullscreen: Bool
    var usesInlineFullscreen: Bool
    var controlsShown: Bool
    var showsDesktopVolume: Bool
    var showsInlineSuperResolution: Bool
    var title: String
    var currentCollectType: CollectType
    var collectSymbolName: String
    var currentEffectiveVolume: Double
    var controllerPhase: PlayerController.Phase
    var toolbarHitSize: CGFloat
    var l1SymbolSize: CGFloat
    var l2SymbolSize: CGFloat
    var pictureInPictureActive: Bool
    var pictureInPictureSupported: Bool
    var l2ComplexSymbolSize: CGFloat
    var leadingPadding: CGFloat
    var trailingPadding: CGFloat
    var topPadding: CGFloat
    var fullscreenBottomPadding: CGFloat
    var colorScheme: ColorScheme
    var danmakuFieldFocused: Binding<Bool>
    var onReturn: () -> Void
    var onOpenSheet: (PlayerSheet) -> Void
    var onHandleDanmakuButton: () -> Void
    var onTogglePictureInPicture: () -> Void
    var onApplyCollectType: (CollectType) -> Void
    var onStartSleepTimer: (Int) -> Void
    var onCancelSleepTimer: () -> Void
    var onPinControlsWhileMenuOpen: () -> Void
    var onCloseMenu: () -> Void
    var onApplySuperResolution: (SuperResolutionMode) -> Void
    var onNoteInteraction: () -> Void
    var onFlashPlayPauseHUD: () -> Void
    var onToggleFullscreen: () -> Void
    var onApplySpeed: (Float) -> Void
    var onOpenEpisodesPanel: () -> Void
    var onCloseEpisodesPanel: () -> Void
    var onTogglePlayerMute: () -> Void
    var onAdjustPlayerVolume: (Double) -> Void
    var onScrub: (Bool) -> Void
    var formatTime: (Double) -> String
    var onShowControls: () -> Void
    var onScheduleControlsHide: () -> Void
    var onShowControlsBriefly: () -> Void
    var onToggleSurfaceLock: () -> Void
    var onScreenshot: () -> Void

    var body: some View {
        ZStack {
            if !feedback.isLocked {
                VStack(spacing: 0) {
                    PlayerTopBar(
                        controller: controller,
                        danmaku: danmaku,
                        menu: menu,
                        controls: controls,
                        surface: surface,
                        isFullscreen: isFullscreen,
                        title: title,
                        currentCollectType: currentCollectType,
                        collectSymbolName: collectSymbolName,
                        toolbarHitSize: toolbarHitSize,
                        l2SymbolSize: l2SymbolSize,
                        pictureInPictureActive: pictureInPictureActive,
                        pictureInPictureSupported: pictureInPictureSupported,
                        leadingPadding: leadingPadding,
                        trailingPadding: trailingPadding,
                        topPadding: topPadding,
                        onReturn: onReturn,
                        onOpenSyncPlay: { onOpenSheet(.syncPlay) },
                        onDanmakuButtonTap: {
                            onNoteInteraction()
                            onHandleDanmakuButton()
                        },
                        onTogglePictureInPicture: onTogglePictureInPicture,
                        onApplyCollectType: onApplyCollectType,
                        onStartSleepTimer: onStartSleepTimer,
                        onCancelSleepTimer: onCancelSleepTimer,
                        onPinControlsWhileMenuOpen: onPinControlsWhileMenuOpen
                    ) {
                        PlayerMoreMenu(
                            playback: playback,
                            isFullscreen: isFullscreen,
                            showsInlineSuperResolution: showsInlineSuperResolution,
                            showsDanmakuSettings: !(isFullscreen
                                && (width >= 600 || !usesInlineFullscreen)),
                            toolbarHitSize: toolbarHitSize,
                            l2SymbolSize: l2SymbolSize,
                            colorScheme: colorScheme,
                            onPinControlsWhileMenuOpen: onPinControlsWhileMenuOpen,
                            onCloseMenu: onCloseMenu,
                            onOpenSheet: onOpenSheet,
                            onApplySuperResolution: onApplySuperResolution
                        )
                    }
                    Spacer(minLength: 0)
                    PlayerTransportBar(
                        controller: controller,
                        width: width,
                        surface: surface,
                        controls: controls,
                        playback: playback,
                        episodes: episodes,
                        danmaku: danmaku,
                        pointer: pointer,
                        gesture: gesture,
                        isFullscreen: isFullscreen,
                        usesInlineFullscreen: usesInlineFullscreen,
                        controlsShown: controlsShown,
                        showsDesktopVolume: showsDesktopVolume,
                        showsInlineSuperResolution: showsInlineSuperResolution,
                        currentEffectiveVolume: currentEffectiveVolume,
                        toolbarHitSize: toolbarHitSize,
                        l1SymbolSize: l1SymbolSize,
                        l2SymbolSize: l2SymbolSize,
                        l2ComplexSymbolSize: l2ComplexSymbolSize,
                        leadingPadding: leadingPadding,
                        trailingPadding: trailingPadding,
                        fullscreenBottomPadding: fullscreenBottomPadding,
                        colorScheme: colorScheme,
                        onNoteInteraction: onNoteInteraction,
                        onFlashPlayPauseHUD: onFlashPlayPauseHUD,
                        onToggleFullscreen: onToggleFullscreen,
                        onDanmakuButtonTap: {
                            onNoteInteraction()
                            onHandleDanmakuButton()
                        },
                        onDanmakuSettingsTap: {
                            onNoteInteraction()
                            onOpenSheet(.danmakuSettings)
                        },
                        onApplySuperResolution: onApplySuperResolution,
                        onApplySpeed: onApplySpeed,
                        onPinControlsWhileMenuOpen: onPinControlsWhileMenuOpen,
                        onOpenEpisodesPanel: onOpenEpisodesPanel,
                        onCloseEpisodesPanel: onCloseEpisodesPanel,
                        onTogglePlayerMute: onTogglePlayerMute,
                        onAdjustPlayerVolume: onAdjustPlayerVolume,
                        onScrub: onScrub,
                        formatTime: formatTime
                    ) {
                        PlayerDanmakuField(
                            danmaku: danmaku,
                            surface: surface,
                            controllerPhase: controllerPhase,
                            danmakuFieldFocused: danmakuFieldFocused,
                            onShowControls: onShowControls,
                            onScheduleControlsHide: onScheduleControlsHide,
                            onNoteInteraction: onNoteInteraction,
                            onShowControlsBriefly: onShowControlsBriefly
                        )
                    }
                }
                .allowsHitTesting(controlsShown)
            }

            if controlsShown {
                PlayerLockButton(feedback: feedback, hitSize: toolbarHitSize, symbolSize: l2SymbolSize, onToggle: onToggleSurfaceLock)
                    .padding(.leading, leadingPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .transition(.opacity)
                screenshotButton
                    .padding(.trailing, trailingPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .transition(.opacity)
            }


            if feedback.isLocked, feedback.unlockAffordanceShown {
                PlayerLockButton(feedback: feedback, hitSize: toolbarHitSize, symbolSize: l2SymbolSize, onToggle: onToggleSurfaceLock)
                    .padding(.leading, leadingPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .transition(.opacity)
            }
        }
        .opacity(controlsShown || (feedback.isLocked && feedback.unlockAffordanceShown) ? 1 : 0)
        .animation(.easeOut(duration: 0.2), value: controlsShown)
    }

    private var screenshotButton: some View {
        PlayerIconButton(hitSize: toolbarHitSize) {
            onScreenshot()
        } content: {
            Image(systemName: "camera")
                .playerIcon(pointSize: l2SymbolSize, weight: .medium)
                .foregroundStyle(.white)
        }
        .accessibilityLabel(String(localized: "截图"))
        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
    }
}
