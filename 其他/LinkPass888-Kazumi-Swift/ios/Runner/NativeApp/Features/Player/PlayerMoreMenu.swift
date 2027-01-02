import SwiftUI

struct PlayerMoreMenu: View {
    var playback: PlayerPlaybackModel
    var isFullscreen: Bool
    var showsInlineSuperResolution: Bool
    var showsDanmakuSettings: Bool
    var toolbarHitSize: CGFloat
    var l2SymbolSize: CGFloat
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

        if showsDanmakuSettings {
            items.append(
                SystemMenuButton.Item(
                    title: String(localized: "弹幕设置"),
                    symbol: "",
                    symbolImage: DanmakuGlyph.image(.settings, size: DanmakuGlyph.Size.menu)
                ) {
                    onCloseMenu()
                    onOpenSheet(.danmakuSettings)
                }
            )
        }

        items.append(
            SystemMenuButton.Item(
                title: String(localized: "弹幕检索"),
                symbol: "",
                symbolImage: DanmakuGlyph.image(.search, size: DanmakuGlyph.Size.menu)
            ) {
                onCloseMenu()
                onOpenSheet(.danmakuSource)
            }
        )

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
            SystemMenuButton.Item(title: String(localized: "播放信息"), symbol: "info.circle") {
                onCloseMenu()
                onOpenSheet(.videoInfo)
            },
        ])
        return items
    }
}
