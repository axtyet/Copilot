//
//  PlayerPlaybackModel.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：播放呈现那一组状态。
//
//  归属：倍速（当前倍速、长按临时倍速及其恢复值）与画面比例。
//  倍速与比例都只在本次播放内生效，不写回设置。
//

import Foundation

/// 播放页倍速与画面比例状态（`PlayerScreen` 里 `@State` 持有）。
@Observable
final class PlayerPlaybackModel {
    var playbackRate: Float = 1.0
    /// 是否正处在长按临时倍速里。
    var isTemporarySpeed = false
    /// 进临时倍速之前的倍速，松手后恢复用。
    var rateBeforeTemporarySpeed: Float = 1.0
    /// 视频比例（自动 / 裁切填充 / 拉伸填充 / 4:3）。
    var aspectRatioMode: PlayerAspectRatioMode = .automatic
}
