//
//  PlayerControlModel.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：控制层交互那一组瞬时状态。
//
//  归属：
//  * 控制栏显隐（自动隐藏计时见 PlayerMenuModel.hideGeneration）；
//  * 拖进度条（是否正在拖、目标时间、手指横坐标）；
//  * 「跳过秒数」弹窗（是否打开、输入框内容、校验错误）。
//
//  注意：进度条子视图拿的是 Binding，PlayerTransportBar 里用
//  Binding(get:set:) 桥接（@Observable 模型没有 $ 投影）。
//

import SwiftUI

/// 播放页控制层交互状态（`PlayerScreen` 里 `@State` 持有）。
@Observable
final class PlayerControlModel {
    /// 控制栏是否可见。
    var controlsVisible = true
    /// 是否正在拖进度条。
    var isScrubbing = false
    /// 拖动时的目标时间（秒）。
    var scrubValue: Double = 0
    /// 拖动时手指在进度条上的横坐标（点），目标时间跟它走。
    var scrubFingerX: CGFloat = 0
    /// 「跳过秒数」弹窗是否打开。
    var isEditingSkipSeconds = false
    var skipSecondsInput = ""
    var skipSecondsError: String?

    func presentSkipSecondsDialog(currentSeconds: Int) {
        skipSecondsInput = "\(currentSeconds)"
        skipSecondsError = nil
        withAnimation(.easeOut(duration: 0.15)) {
            isEditingSkipSeconds = true
        }
    }
}
