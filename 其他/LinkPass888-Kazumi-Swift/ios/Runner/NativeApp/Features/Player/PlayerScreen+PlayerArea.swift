//
//  PlayerScreen+PlayerArea.swift
//  Kazumi
//
//  从 PlayerScreen.swift 机械搬移：播放区几何口径、播放器
//  区域、手势表面与拖动手势、弹幕样式与视频表面。drawable
//  尺寸与转场耦合处只搬移，时序数值条件一行未改。
//

import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

extension PlayerScreen {
    /// 全屏态在外层统一忽略四边容器安全区（防止自定义 `Layout` 无法向上穿透安全区导致顶部被残留内缩下推）；
    /// 非全屏一律保留系统安全区（含 Duo 右侧竖栏与底部 Home 指示区）。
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

    /// SF Symbols 尺度与热区基准：常驻工具栏统一保持原版 18pt .medium，主播放键宽栏 20pt。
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

    /// 顶栏首行顶部内边距：
    /// - 非全屏：保持 `playerTopInset = 6`（安全区由外层自动避让）；
    /// - 全屏：扣除顶栏 `44pt` 热区内 `18pt` 图标/标题上方的 `13pt` 透明内衬与底栏 `33pt` 弹幕框下方的 `5.5pt` 内衬差值（约 `7pt`），
    ///   使顶栏可见元素距屏幕上缘的视觉留白与底栏可见元素距屏幕下缘严格一致。
    var effectiveTopBarPadding: CGFloat {
        guard isFullscreen else { return Self.playerTopInset }
        return max(8, fullscreenBottomPadding - 7)
    }

    /// 控制层（顶栏、底栏、左右锁屏与截图键）左侧安全内边距：
    /// - 就地全屏（Duo / iPad）：系统状态栏与侧边竖栏均已隐藏，无需避让竖栏，仅留 `28pt` 避开屏幕圆角；
    /// - 手机横屏全屏：完整避开灵动岛安全区且距物理左缘不少于 `28pt`。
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

    /// 控制层右侧安全内边距：
    /// - 就地全屏（Duo / iPad）：全屏态右侧系统竖栏已隐藏，不再沿用非全屏竖栏内缩，统一留 `28pt` 避开屏幕圆角；
    /// - 手机横屏全屏：避开右侧灵动岛安全区且距物理右缘不少于 `28pt`。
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

    /// 全屏底栏距物理窗口下缘的安全内边距：避开底部 Home 指示条安全区且不少于 `16pt`。
    var fullscreenBottomPadding: CGFloat {
        max(16, max(containerInsets.bottom, sameOrientationSafeSnapshot.bottom))
    }

    /// 当前控制栏可见时顶栏占用的总高度（供弹幕顶距避让计算）。
    var activeTopBarOccupiedHeight: CGFloat {
        controlsShown ? (effectiveTopBarPadding + 44) : 0
    }

    /// 画面：16:9（或 4:3）画面本身，控制层压在它上面。
    /// 竖屏里这条就是页面最上面那一块；宽形态两栏时位于左栏顶部；全屏时铺满窗口。
    @ViewBuilder
    func playerArea(_ controller: PlayerController) -> some View {
        ZStack {
            interactiveSurface(controller)

            // 截图那一下的取景框（Colo 3667 的规格）：压在画面上、控制层之下。
            // 常驻不条件插入，进度靠视图的 Animatable 插值逐帧画；
            // 进度 0 时不透明度为 0 看不见。
            ScreenshotFlashView(progress: feedback.screenshotFlash)
                .allowsHitTesting(false)

            // 加载符号：一颗系统圈 + 下面一行网速（LP 4810）；播放/暂停气泡居中显示时暂隐免得重叠。
            // 拆到独立子视图里读 surface 的加载字段，网速每 250ms 更新不再重算整页 body。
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

            // 仅播放/暂停 HUD 置于画面正中央；其余手势/跳转/超分/倍速/状态提示保持在画面上 1/4 高度。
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

            // 片头片尾跳过胶囊（§7）：随控制栏显隐平滑避让底栏，收起时沉降回右下安全区。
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
        // 锁定控制层与 HUD 动态字号上限（§5），防止超大无障碍字号撑破固定画幅工具栏。
        .dynamicTypeSize(...DynamicTypeSize.large)
        // 画面、控制栏、HUD 这一层强制深色（LP 2026-11-06）：玻璃按深色渲染，不跟系统浅色走。
        .environment(\.colorScheme, .dark)
        .modifier(PlayerBoxModifier(fillsWindow: isFullscreen,
                                    aspectRatio: boxAspectRatio))
        .ignoresSafeArea(.container, edges: videoIgnoredSafeAreaEdges)
        .background(Color.black)
        // MPVolumeView 得在视图树里，才拿得到它内部的音量滑杆。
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
                    // 锁屏态即使还没拿到播放地址（解析中 / 解析失败）也要能点画面
                    // 唤出解锁钮：控制层里那层透明的点按拦截已经去掉，统一走 handleSurfaceTap。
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
            // 拖动被禁用时把起手距离设成不可达：手势类型不变，不会重建画面里的 mpv。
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
                        // 横滑调进度关时整段忽略，不猜成竖滑。
                        guard allowsHorizontalSeek else {
                            gesture.dragAxis = .ignored
                            gesture.dragOriginOffset = 0
                            return
                        }
                        // 全屏下贴系统左边缘起手预留给系统边缘手势；非全屏侧滑返回已避开播放器区域，画面内全宽可拖进度。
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
                        // 竖滑调音量/亮度关时整段忽略，不猜成横滑。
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
                        // 宽形态两栏时按左栏局部半宽划分亮度/音量，不拿右侧选集栏宽度掺算（§1）。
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
                        // 主方向不明确（斜着滑）：整段忽略，不猜用户想调什么。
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

    /// 弹幕观感打包：设置页那几项 + 播放器自己的弹幕开关与当前倍速。
    /// 改成结构体是因为弹幕层要的项越来越多，一项一个参数会把调用点撑散。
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

    /// 计算当前 `MPVHostView` 局部坐标系内的顶栏下缘位置（§7 G1）：
    /// - 控制栏显示时，传入 `max(0, activeTopBarOccupiedHeight - videoMinYInPlayerArea)`，
    ///   若 Duo 宽形态两栏中顶栏位于 `319` 画面上方黑底区（`activeTopBarOccupiedHeight <= videoMinY`），结果自然为 `0`；
    /// - 控制栏隐藏时，非全屏为 `0`，全屏仅让出实时硬件顶部安全区（无 `44pt` 常驻死区）。
    func effectiveDanmakuTopInset(videoMinYInPlayerArea: CGFloat) -> CGFloat {
        if controlsShown {
            return max(0, activeTopBarOccupiedHeight - videoMinYInPlayerArea)
        }
        return isFullscreen ? max(0, containerInsets.top - videoMinYInPlayerArea) : 0
    }

    /// 黑底 + 视频画面（或解析中的状态）。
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
            } else {
                PlayerStatusOverlay(controller: controller, surface: surface, isFullscreen: isFullscreen) {
                    SourceSheetCoordinator.shared.markFailedReturnToSources(bangumiID: bangumiID)
                    dismiss()
                }
            }
        }
    }

}
