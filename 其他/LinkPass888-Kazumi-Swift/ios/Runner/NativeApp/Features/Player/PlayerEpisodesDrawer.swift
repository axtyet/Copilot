//
//  PlayerEpisodesDrawer.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：全屏右侧选集抽屉的外壳。
//  抽屉开合、切集、落进度与返回选源仍由 PlayerScreen 负责；
//  宽度、玻璃背景、圆角、阴影与边距一行未改。内容与五弹窗
//  抽屉一样全部强制深色（LP 2026-12-11 定案），不跟 App
//  外观走；只钉抽屉这一层，非全屏选集区共用同一份 Pane，
//  不受影响、跟 App 外观走。
//

import SwiftUI

struct PlayerEpisodesDrawer: View {
    var controller: PlayerController
    var episodes: PlayerEpisodePanelModel
    var surfaceWidth: CGFloat
    var isFullscreen: Bool
    var fullscreenBottomPadding: CGFloat
    var controlTrailingPadding: CGFloat
    var onSwitchEpisode: (Int) -> Void
    var onPersistProgress: () -> Void
    var onPrepareForNewEpisode: () -> Void
    var onDownloadsQueued: (Int) -> Void
    var onReturnToSources: () -> Void

    /// 全屏右侧选集抽屉（§7 G3）：
    /// 避开上下与右侧安全区，四角连续圆角 `RoundedRectangle(cornerRadius: 28, style: .continuous)` 液态玻璃悬浮面板。
    var body: some View {
        let available = max(surfaceWidth, 360)
        let panelWidth = min(available * 0.9, min(max(available / 3, 320), 420))
        let panelShape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        return PlayerEpisodesPane(
            controller: controller,
            episodes: episodes,
            isFullscreen: isFullscreen,
            centersCurrentEpisode: true,
            onSwitchEpisode: onSwitchEpisode,
            onPersistProgress: onPersistProgress,
            onPrepareForNewEpisode: onPrepareForNewEpisode,
            onDownloadsQueued: onDownloadsQueued,
            onReturnToSources: onReturnToSources
        )
            // 与五弹窗抽屉（PlayerSheetDrawer）同做法：内容强制
            // 深色，语义色恒深色档，主题色恒浅主题色填充 +
            // 深主题色字（onAccent 组合），App 浅色与深色开
            // 抽屉完全一致；tint 一并钉深色档主题色，免得播放页
            // 整页 tint(.primary) 把抽屉内 tint 驱动的控件压成
            // 黑白。
            .tint(KazumiPalette.accent(for: .dark))
            .environment(\.colorScheme, .dark)
            .preferredColorScheme(.dark)
            .frame(width: panelWidth)
            .frame(maxHeight: .infinity)
            .background {
                GlassBackdrop()
                    .clipShape(panelShape)
            }
            .clipShape(panelShape)
            .shadow(color: .black.opacity(0.32), radius: 18, y: 6)
            .padding(.top, isFullscreen ? fullscreenBottomPadding : 16)
            .padding(.bottom, isFullscreen ? fullscreenBottomPadding : 16)
            .padding(.trailing, isFullscreen ? controlTrailingPadding : 16)
    }
}
