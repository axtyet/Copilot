//
//  PlayerTopBar.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：控制层顶栏，以及只被顶栏/底栏共用的
//  弹幕开关、弹幕设置按钮（连同设置图标渲染）与顶栏快进按钮。
//  PlayerScreen 只传 controller、状态模型、几何数值和动作回调；
//  返回、收藏状态改写、定时关闭的启停、弹幕开关判定与「更多」菜单
//  本体仍由 PlayerScreen 处理，顶栏通过回调/插槽接入。
//  版面、文案、菜单项与动画一行未改。
//

import SwiftUI
import UIKit

/// 顶栏（控制层上行）：返回/标题在左，弹幕开关、一起看、快进、
/// 追番状态、定时关闭与「更多」在右；「更多」由调用方以插槽传入。
struct PlayerTopBar<MoreMenuContent: View>: View {
    var controller: PlayerController
    var danmaku: PlayerDanmakuModel
    var menu: PlayerMenuModel
    var controls: PlayerControlModel
    var surface: PlayerSurfaceModel
    var isFullscreen: Bool
    var title: String
    var currentCollectType: CollectType
    var collectSymbolName: String
    var toolbarHitSize: CGFloat
    var l2SymbolSize: CGFloat
    var leadingPadding: CGFloat
    var trailingPadding: CGFloat
    var topPadding: CGFloat
    var onReturn: () -> Void
    var onOpenSyncPlay: () -> Void
    var onDanmakuButtonTap: () -> Void
    var onApplyCollectType: (CollectType) -> Void
    var onStartSleepTimer: (Int) -> Void
    var onCancelSleepTimer: () -> Void
    var onPinControlsWhileMenuOpen: () -> Void
    @ViewBuilder var moreMenu: () -> MoreMenuContent

    /// 顶栏：
    /// - 非全屏：返回、弹幕开关、片头跳过、定时关闭、更多；
    /// - 全屏：返回 ＋ 番剧标题·集数，右侧片头跳过、追番状态、定时关闭、更多。
    var body: some View {
        HStack(spacing: 6) {
            PlayerIconButton(hitSize: 44) {
                onReturn()
            } content: {
                Image(systemName: "chevron.left")
                    .playerIcon(pointSize: l2SymbolSize, weight: .semibold)
                    .foregroundStyle(.white)
            }
            .accessibilityLabel(String(localized: "返回"))

            if isFullscreen {
                let episodeNumber = max(1, controller.currentEpisode)
                // 标题先截断，集数固定保留：长标题不能把「· 01」挤没。
                HStack(spacing: 4) {
                    Text(title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(0)
                    Text("· \(String(format: "%02d", episodeNumber))")
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer(minLength: 0)
            }

            if !isFullscreen {
                PlayerDanmakuButton(danmaku: danmaku, toolbarHitSize: toolbarHitSize, l2SymbolSize: l2SymbolSize, onTap: onDanmakuButtonTap)
            }

            HStack(spacing: 4) {
                if SyncplayManager.shared.isConnected {
                    Button {
                        onOpenSyncPlay()
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 6, height: 6)
                            Image(systemName: "person.2.fill")
                                .font(.system(size: 11, weight: .semibold))
                            if SyncplayManager.shared.rttMs > 0 {
                                Text("\(SyncplayManager.shared.rttMs)ms")
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                            }
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "一起看状态"))
                }
                PlayerSkipForwardButton(surface: surface, controls: controls, toolbarHitSize: toolbarHitSize)
                if isFullscreen {
                    collectButton
                }
                sleepTimerButton
                moreMenu()
            }
            .fixedSize()
        }
        .padding(.leading, leadingPadding)
        .padding(.trailing, trailingPadding)
        .padding(.top, topPadding)
        .overlay(alignment: .top) {
            if isFullscreen {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(context.date, format: .dateTime.hour().minute())
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(.top, 6)
                .allowsHitTesting(false)
            }
        }
    }

    /// 顶栏的定时关闭（横竖屏都在顶栏直达，正在倒数的档位实时显示 mm:ss）。
    /// `timer` 符号采用 `17.4pt`（`scale: .medium`），取此前偏大与偏小两档的视觉中间值。
    private var sleepTimerButton: some View {
        let isRunning = sleepTimerRemaining != nil
        return PlayerIconButton(hitSize: toolbarHitSize) {
            SystemMenuButton(
                selection: .init(options: [SystemMenuButton.Selection.Option(
                    title: String(localized: "不开启"),
                    isSelected: sleepTimerMinutes == nil
                ) {
                    onCancelSleepTimer()
                }] + [15, 30, 60, 90].map { minutes in
                    SystemMenuButton.Selection.Option(
                        title: sleepTimerItemTitle(minutes),
                        isSelected: sleepTimerMinutes == minutes
                    ) {
                        onStartSleepTimer(minutes)
                    }
                }),
                title: nil,
                symbol: isRunning ? "moon.zzz.fill" : "timer",
                accessibilityLabel: String(localized: "定时关闭，到点暂停并退出播放页"),
                tint: .white,
                symbolSize: isRunning ? l2SymbolSize : 17.4,
                symbolWeight: .medium,
                symbolOptical: isRunning ? .solid : .standard,
                hitSize: toolbarHitSize,
                onOpen: { onPinControlsWhileMenuOpen() }
            )
        }
    }

    /// 用户选的那一档（选中的勾看它，不跟着倒数变）。
    private var sleepTimerRemaining: Int? {
        guard let sleepTimerEnd = menu.sleepTimerEnd else { return nil }
        let diff = Int(sleepTimerEnd.timeIntervalSinceNow)
        return max(0, diff)
    }

    private var sleepTimerMinutes: Int? {
        menu.sleepTimerChosenMinutes
    }

    /// 档位保持固定；正在倒数的那一项标题实时显示 mm:ss。
    private func sleepTimerItemTitle(_ minutes: Int) -> String {
        if menu.sleepTimerChosenMinutes == minutes,
           let remaining = sleepTimerRemaining {
            return String(format: "%02d:%02d", remaining / 60, remaining % 60)
        }
        return String(localized: "\(String(describing: minutes)) 分钟")
    }

    /// 收藏钮（L2 常驻工具栏层级）。
    private var collectButton: some View {
        PlayerIconButton(hitSize: toolbarHitSize) {
            SystemMenuButton(
                items: collectMenuItems,
                title: nil,
                symbol: collectSymbolName,
                accessibilityLabel: String(localized: "追番状态"),
                tint: .white,
                symbolSize: l2SymbolSize,
                symbolWeight: .medium,
                symbolOptical: collectSymbolOptical,
                hitSize: toolbarHitSize,
                onOpen: { onPinControlsWhileMenuOpen() }
            )
        }
    }

    private var collectMenuItems: [SystemMenuButton.Item] {
        var items = CollectType.enabledCases.map { type in
            SystemMenuButton.Item(
                title: type.buttonTitle,
                symbol: type.statusSymbol,
                isChecked: currentCollectType == type
            ) {
                onApplyCollectType(type)
            }
        }
        if currentCollectType != .none {
            items.append(
                SystemMenuButton.Item(
                    title: String(localized: "取消追番"),
                    symbol: "trash",
                    isDestructive: true
                ) {
                    onApplyCollectType(.none)
                }
            )
        }
        return items
    }

    /// 实心状态符号视觉偏大，按光学补偿缩一档。
    private var collectSymbolOptical: PlayerIconOptical {
        switch currentCollectType {
        case .watching, .wish, .dropped: .solid
        default: .standard
        }
    }
}

/// 弹幕开关（顶栏非全屏与宽栏底栏共用，L2 常驻工具栏层级）。
struct PlayerDanmakuButton: View {
    var danmaku: PlayerDanmakuModel
    var toolbarHitSize: CGFloat
    var l2SymbolSize: CGFloat
    var onTap: () -> Void

    var body: some View {
        PlayerIconButton(hitSize: toolbarHitSize) {
            onTap()
        } content: {
            Image(systemName: danmaku.danmakuEnabled ? "text.bubble.fill" : "text.bubble")
                .playerIcon(
                    pointSize: l2SymbolSize,
                    weight: .medium,
                    optical: danmaku.danmakuEnabled ? .solid : .standard
                )
                .foregroundStyle(.white)
        }
        .accessibilityLabel(danmaku.danmakuEnabled ? String(localized: "关闭弹幕") : String(localized: "打开弹幕"))
    }
}

/// 弹幕设置按钮（宽栏底栏全屏时位于弹幕开关右侧）。
struct PlayerDanmakuSettingsButton: View {
    var toolbarHitSize: CGFloat
    var l2SymbolSize: CGFloat
    /// 由 PlayerScreen 传入它那一层的 colorScheme：画面区内强制深色，
    /// 子视图自己取只会拿到 .dark，与拆分前图标缓存的深浅键不一致。
    var colorScheme: ColorScheme
    var onTap: () -> Void

    var body: some View {
        PlayerIconButton(hitSize: toolbarHitSize) {
            onTap()
        } content: {
            Image(uiImage: PlayerDanmakuSettingsIcon.image(colorScheme: colorScheme))
                .renderingMode(.template)
                .playerIcon(pointSize: l2SymbolSize, weight: .medium)
                .foregroundStyle(.white)
        }
        .accessibilityLabel(String(localized: "弹幕设置"))
    }
}

/// 顶部快进按钮：单击快进，长按 1 秒修改秒数（对应原版 player_item_panel 的快进按钮）。
struct PlayerSkipForwardButton: View {
    var surface: PlayerSurfaceModel
    var controls: PlayerControlModel
    var toolbarHitSize: CGFloat

    @Environment(SettingsStore.self) private var settings

    var body: some View {
        skipButton(seconds: settings.buttonSkipTime, isForward: true)
            .gesture(
                LongPressGesture(minimumDuration: 1.0)
                    .onEnded { _ in controls.presentSkipSecondsDialog(currentSeconds: settings.buttonSkipTime) }
                    .exclusively(
                        before: TapGesture().onEnded {
                            surface.skipForward(seconds: Double(settings.buttonSkipTime))
                        }
                    )
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "快进"))
            .accessibilityHint(String(localized: "快进\(String(describing: settings.buttonSkipTime))秒，长按修改时间"))
            .accessibilityAddTraits(.isButton)
    }

    /// 顶栏跳过片头按钮图标：外圈 17pt .medium 圆弧箭头，内部整数秒数统一 8pt .regular。
    private func skipButton(seconds: Int, isForward: Bool) -> some View {
        PlayerIconButton(hitSize: toolbarHitSize) {
            ZStack {
                Image(systemName: isForward ? "goforward" : "gobackward")
                    .playerIcon(pointSize: 17, weight: .medium, optical: .detailed)
                    .foregroundStyle(.white)
                Text("\(seconds)")
                    .font(.system(size: 8, weight: .regular).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(.white)
                    .offset(y: 1.0)
            }
        }
        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
    }
}

/// 弹幕设置图标渲染与缓存（底栏设置按钮与「更多」菜单共用同一张图）。
enum PlayerDanmakuSettingsIcon {
    /// 弹幕设置图标只在主线程读写（`image(colorScheme:)` 由底栏设置按钮与「更多」菜单调用）：
    /// 显式标 @MainActor，不再绕开编译器检查。
    @MainActor private static var cachedIcons: [String: UIImage] = [:]

    @MainActor static func image(colorScheme: ColorScheme) -> UIImage {
        let key = colorScheme == .dark ? "dark" : "light"
        if let cached = Self.cachedIcons[key] { return cached }
        let rendered = Self.renderIcon(scheme: colorScheme)
        Self.cachedIcons[key] = rendered
        return rendered
    }

    /// `ImageRenderer` 是 @MainActor：与缓存和入口 `image(colorScheme:)` 同隔离，
    /// 拆分前在 PlayerScreen 的 @MainActor 上下文里没暴露，搬出来后必须显式标。
    @MainActor private static func renderIcon(scheme: ColorScheme) -> UIImage {
        let dark = scheme == .dark
        let renderer = ImageRenderer(
            content: DanmakuSettingsGlyph(color: dark ? .white : .black)
                .environment(\.colorScheme, scheme)
        )
        renderer.scale = 3
        return (renderer.uiImage ?? UIImage()).withRenderingMode(.alwaysTemplate)
    }
}
