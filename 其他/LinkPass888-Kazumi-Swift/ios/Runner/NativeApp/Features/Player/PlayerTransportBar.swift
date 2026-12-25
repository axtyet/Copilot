//
//  PlayerTransportBar.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：控制层底栏（紧凑/宽栏两形态）与
//  播放暂停、全屏、下一集、桌面音量、超分、倍速、选集按钮、
//  时间标签和进度条装配。弹幕输入框由调用方以插槽传入。
//  PlayerScreen 只传 controller、状态模型、几何/显隐数值和动作
//  回调；全屏切换、倍速/超分应用、选集抽屉开合、拖进度结算与
//  时间格式化仍由 PlayerScreen 处理。版面、断点与行为一行未改。
//

import SwiftUI

/// 底栏尺寸口径（PlayerScreen 的遮罩渐变与跳过胶囊避让共用同一组数）。
enum PlayerTransportMetrics {
    /// 非全屏紧凑底栏底沿额外留白（§2 B1/B2：由 6 改为 0，严格贴底）。
    static let portraitBottomInset: CGFloat = 0
    /// 紧凑底栏行高。
    static let portraitHeight: CGFloat = 52
    /// 宽栏底栏两层内容净高（36 进度时间行 + 44 按钮行 = 80，较旧三层节省 ≥ 28pt，§6 F2）。
    static let landscapeContentHeight: CGFloat = 80
}

/// 底栏（§1 / §2 / §6）：宽度断点严格读取左栏实际可用宽 `width`（而非外层窗口宽 `U`）。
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
    /// 由 PlayerScreen 传入它那一层的 colorScheme（画面区内强制深色，
    /// 子视图自己取只会拿到 .dark，弹幕设置图标缓存深浅键会变）。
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

    /// 紧凑底栏（手机竖屏与窄宽左栏）：全屏钮左侧使用统一的倍速符号按钮，非全屏底沿 `0` 额外留白。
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

    /// 宽栏底栏（§1 / §2 / §6 / §8）：
    /// - 「时间入轨」由 3 层减为 2 层（当前时间与总时长嵌入 `scrubber` 左右两端，省去 `28pt` 垂直高度）；
    /// - 主栏收敛为 7–8 项，`episodesButton` 严格仅在 `isFullscreen == true` 时渲染；
    /// - 非全屏底沿 `0` 额外留白，全屏避开左右与底部安全区及屏幕圆角。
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
            .padding(.leading, leadingPadding)
            .padding(.trailing, trailingPadding)
            .frame(height: 36)
            // 全屏进度行下移 8pt（LP 2026-12-12）：进度轨原居中于
            // 36 高行内，轨底离按钮行顶 16pt，下移后剩 8pt，
            // 离按钮图标顶仍约 19pt 不重叠。只 offset 进度行，
            // 按钮/输入框行位置与底栏总高口径（80）一律不动，
            // 遮罩渐变与跳过胶囊避让无需同步。拖动热区随行下移，
            // 与按钮行重叠的下 8pt 由后绘的按钮行优先命中。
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
                // 弹幕输入入口原地不动：点它弹键盘，输入在键盘
                // 上方附件栏里进行，底栏不抬升（LP 2026-12-11）。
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

    /// `当前 / 总长`，12 号白色、等宽数字（紧凑底栏在进度条右边）。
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

    /// 桌面端独立静音切换与悬浮展开音量滑块（§8）。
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
        // 悬浮离开 350ms 后收起滑块：计时挂在 PlayerScreen 的 .task(id:) 上。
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

    /// L1 传输主锚点（§5）：宽栏 `20pt .semibold`、紧凑栏 `18pt .semibold`，`.monochrome` 纯白高对比，
    /// `.symbolEffect(.replace)` 切换，固定 `44 × 44pt` 热区。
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

    /// 下一集（L2 常驻工具栏层级）。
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

    /// 超分辨率（纯白单色渲染，避免分层模式把星点染灰）。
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

    /// 倍速（纯白单色渲染，避免分层模式把表盘刻度染灰）。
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

    /// 视频比例（LP 2026-12-12：从更多菜单移到底栏倍速按钮右侧，
    /// 仅全屏显示；图标、选项与选中态与原菜单项一致）。
    /// 非全屏底栏不摆，更多菜单里入口不动。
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

    /// 进度条（§6）：支持在轨道上绘制已获取的 AniSkip 片头/片尾浅色高亮区间锚点，拖拽时即可预判位置。
    /// 拆为独立子 View，隔离 `surface.currentTime`/`surface.duration` 的 Observation 作用域，
    /// 控制栏隐藏时不再触发整个 `PlayerScreen.body` 的 4Hz 重算。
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
