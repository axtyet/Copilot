//
//  PlayerDanmakuModel.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：弹幕那一组状态。
//
//  归属：弹幕开关、输入框草稿、以及「这一次的暂停是输入弹幕引起的」
//  标志（收键盘后只恢复这一种）。
//
//  注意：输入框拿的是 Binding，PlayerDanmakuField 里用
//  Binding(get:set:) 桥接（@Observable 模型没有 $ 投影）。
//

import Foundation

/// 播放页弹幕状态（`PlayerScreen` 里 `@State` 持有）。
@Observable
final class PlayerDanmakuModel {
    var danmakuEnabled = true
    var danmakuDraft = ""
    /// 这一次的暂停是「输入弹幕」引起的：收键盘后只恢复这一种。
    var pausedForDanmakuInput = false
}
