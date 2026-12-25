//
//  PlayerControlLayer.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：控制层外壳——拼装顶栏（含「更多」
//  菜单）、底栏（含弹幕输入框）、左右锁屏/截图按钮与隐藏时的
//  点按唤出层，只负责拼装与显隐呈现。状态模型与动作回调仍由
//  PlayerScreen 持有并传入；controlsShown/pinsControls 判定、
//  自动隐藏计时、锁屏与截图动作仍在 PlayerScreen。
//  版面、显隐动画与锁屏 gating 一行未改。
//

import SwiftUI

/// 控制层：顶一行、底一行，都浮在画面上；非全屏由外层安全区逐边避让（含右侧竖栏与底部安全区），
/// 全屏忽略对应边并由 `effectiveTopBarPadding` 与底栏 `12pt` 统一控制边距（§2–§4）。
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
    var l2ComplexSymbolSize: CGFloat
    var leadingPadding: CGFloat
    var trailingPadding: CGFloat
    var topPadding: CGFloat
    var fullscreenBottomPadding: CGFloat
    /// 由 PlayerScreen 传入它那一层的 colorScheme（画面区内强制深色，
    /// 子视图自己取只会拿到 .dark，弹幕设置图标缓存深浅键会变）。
    var colorScheme: ColorScheme
    var danmakuFieldFocused: Binding<Bool>
    var onReturn: () -> Void
    var onOpenSheet: (PlayerSheet) -> Void
    var onHandleDanmakuButton: () -> Void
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
                        leadingPadding: leadingPadding,
                        trailingPadding: trailingPadding,
                        topPadding: topPadding,
                        onReturn: onReturn,
                        onOpenSyncPlay: { onOpenSheet(.syncPlay) },
                        onDanmakuButtonTap: {
                            onNoteInteraction()
                            onHandleDanmakuButton()
                        },
                        onApplyCollectType: onApplyCollectType,
                        onStartSleepTimer: onStartSleepTimer,
                        onCancelSleepTimer: onCancelSleepTimer,
                        onPinControlsWhileMenuOpen: onPinControlsWhileMenuOpen
                    ) {
                        PlayerMoreMenu(
                            playback: playback,
                            isFullscreen: isFullscreen,
                            showsInlineSuperResolution: showsInlineSuperResolution,
                            // 与底栏弹幕设置按钮同一口径：宽栏底栏
                            // （width >= 600 或非就地全屏）且全屏时底栏有按钮，
                            // 菜单里就不再放（LP 2026-12-11）。两边不会同时有、
                            // 也不会同时没有。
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

            // 控制层隐藏时的点按不再垫一层透明拦截：画面层的单击手势统一走
            // `handleSurfaceTap()`（锁屏态唤出解锁钮、未锁态切换控制层显隐），
            // 少一层盖住画面的透明手势层，横滑/双击也不必先被它拦住。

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

    /// 右边缘那颗：抓当前这一帧存进相册（L2 常驻工具栏层级）。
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
