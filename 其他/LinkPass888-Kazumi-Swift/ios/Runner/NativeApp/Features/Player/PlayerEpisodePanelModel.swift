//
//  PlayerEpisodePanelModel.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：选集面板那一组状态。
//
//  归属：
//  * 画面下面那片选中的页（选集 / 评论）；
//  * 100 集以上时按块翻页（每 100 集一块）；
//  * 下载选择态（点一下是勾选而不是切集）；
//  * 横屏选集：从右侧滑进来的玻璃窗口。
//

import Foundation

/// 播放页选集面板状态（`PlayerScreen` 里 `@State` 持有）。
@Observable
final class PlayerEpisodePanelModel {
    /// 画面下面那片选中的页。
    var detailTab: PlayerDetailTab = .episodes
    /// 100 集以上时，快速跳到某一块（每 100 集一块）。
    var episodeGridPage = 0
    /// 下载选择态：true 时面板顶行换成 取消 / 全选 / 下载 N 集，
    /// 格子点一下是勾选而不是切集。不弹窗，面板原地变。
    var isChoosingDownloads = false
    /// 选择态里勾中的集数。
    var downloadSelection: Set<Int> = []
    /// 横屏选集：从右侧滑进来的玻璃窗口（LP 3637 要的，不再是铺满整屏的面板）。
    var showsEpisodesPanel = false
}
