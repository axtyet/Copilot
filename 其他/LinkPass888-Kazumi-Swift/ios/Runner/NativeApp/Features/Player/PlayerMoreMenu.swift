//
//  PlayerMoreMenu.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：顶栏「更多」菜单按钮与菜单项。
//  PlayerScreen 只传状态模型、几何数值和动作回调；菜单打开钉住
//  控制层（pinControlsWhileMenuOpen）、关菜单标记（closeMenu）、
//  开 sheet 与切超分仍由 PlayerScreen 处理，触发点不变。
//  菜单项、顺序、文案与行为一行未改。
//

import SwiftUI

/// 「更多」菜单（L2 常驻工具栏层级，§5 / §6）：
/// 统一收纳弹幕设置、弹幕检索、超分辨率、视频比例、投屏、一起看与播放信息
/// （播放信息放最下面，LP 2026-12-12）。
/// 视频比例全屏时在底栏倍速按钮右侧，菜单里不放；非全屏菜单里照原样保留
/// （LP 2026-12-12 纠正：移走的只是全屏那份）。
struct PlayerMoreMenu: View {
    var playback: PlayerPlaybackModel
    var isFullscreen: Bool
    var showsInlineSuperResolution: Bool
    /// 菜单里要不要放「弹幕设置」：底栏已有弹幕设置按钮时菜单里不再重复放
    /// （LP 2026-12-11，和原来一致）。判定与底栏按钮出现条件对齐，
    /// 由 PlayerControlLayer 按同一口径算好传入。
    var showsDanmakuSettings: Bool
    var toolbarHitSize: CGFloat
    var l2SymbolSize: CGFloat
    /// 由 PlayerScreen 传入它那一层的 colorScheme（画面区内强制深色，
    /// 子视图自己取只会拿到 .dark，图标缓存深浅键会变）。
    var colorScheme: ColorScheme
    var onPinControlsWhileMenuOpen: () -> Void
    var onCloseMenu: () -> Void
    var onOpenSheet: (PlayerSheet) -> Void
    var onApplySuperResolution: (SuperResolutionMode) -> Void

    @Environment(SettingsStore.self) private var settings

    var body: some View {
        PlayerIconButton(hitSize: toolbarHitSize) {
            SystemMenuButton(
                items: moreMenuItems,
                title: nil,
                symbol: "ellipsis",
                accessibilityLabel: String(localized: "更多选项"),
                tint: .white,
                symbolSize: l2SymbolSize,
                symbolWeight: .medium,
                symbolOptical: .detailed,
                hitSize: toolbarHitSize,
                onOpen: { onPinControlsWhileMenuOpen() }
            )
        }
    }

    private var moreMenuItems: [SystemMenuButton.Item] {
        var items: [SystemMenuButton.Item] = []

        // 横屏全屏底栏已有弹幕设置按钮，菜单里不再重复（LP 2026-12-11）；
        // 竖屏/非全屏底栏没有，靠菜单进。
        if showsDanmakuSettings {
            items.append(
                SystemMenuButton.Item(
                    title: String(localized: "弹幕设置"),
                    symbol: "captions.bubble",
                    symbolImage: PlayerDanmakuSettingsIcon.image(colorScheme: colorScheme)
                ) {
                    onCloseMenu()
                    onOpenSheet(.danmakuSettings)
                }
            )
        }

        items.append(
            SystemMenuButton.Item(title: String(localized: "弹幕检索"), symbol: "bubble.left.and.bubble.right") {
                // 打开弹幕检索不再自动暂停（LP 2026-12-11：会和手动暂停冲突，
                // 关面板自动恢复会把手动暂停也恢复掉）。播放状态只由用户手动控制。
                onCloseMenu()
                onOpenSheet(.danmakuSource)
            }
        )

        // 紧凑底栏不单摆超分键，窄窗口桌面端底栏收起超分时同样可从「更多」直达。
        if !showsInlineSuperResolution {
            items.append(
                SystemMenuButton.Item(
                    title: String(localized: "超分辨率"),
                    symbol: "wand.and.stars",
                    subtitle: settings.playbackSuperResolutionMode.title,
                    selection: .init(options: SuperResolutionMode.allCases.map { mode in
                        .init(
                            title: mode.title,
                            isSelected: settings.playbackSuperResolutionMode == mode
                        ) {
                            onApplySuperResolution(mode)
                        }
                    })
                ) {}
            )
        }

        // 非全屏视频比例照原样在菜单里；全屏已在底栏倍速右侧，菜单里不重复
        // （LP 2026-12-12）。
        if !isFullscreen {
            items.append(
                SystemMenuButton.Item(
                    title: String(localized: "视频比例"),
                    symbol: "aspectratio",
                    subtitle: playback.aspectRatioMode.label,
                    selection: .init(options: PlayerAspectRatioMode.allCases.map { mode in
                        .init(title: mode.label, isSelected: playback.aspectRatioMode == mode) {
                            playback.aspectRatioMode = mode
                        }
                    })
                ) {}
            )
        }

        items.append(contentsOf: [
            SystemMenuButton.Item(title: String(localized: "远程投屏"), symbol: "airplayvideo") {
                onCloseMenu()
                onOpenSheet(.airPlay)
            },
            SystemMenuButton.Item(
                title: SyncplayManager.shared.isConnected
                    ? String(localized: "一起看 · 已连接（\(SyncplayManager.shared.rttMs)ms）")
                    : String(localized: "一起看"),
                symbol: "person.2.wave.2"
            ) {
                onCloseMenu()
                onOpenSheet(.syncPlay)
            },
            // 播放信息放最下面（LP 2026-12-12），其余顺序不变。
            SystemMenuButton.Item(title: String(localized: "播放信息"), symbol: "info.circle") {
                onCloseMenu()
                onOpenSheet(.videoInfo)
            },
        ])
        return items
    }
}
