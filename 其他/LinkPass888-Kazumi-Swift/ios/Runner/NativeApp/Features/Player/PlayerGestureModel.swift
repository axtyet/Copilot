//
//  PlayerGestureModel.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：画面手势那一组状态。
//
//  归属：
//  * 拖动判定（这一串在调什么、起手值、手指走过的距离）；
//  * 三朵 HUD 浮层（亮度 / 音量横条、横滑秒数、双击播放 / 暂停）；
//  * 浮层淡出定时器与提示重排序号；
//  * 长按计时（按住画面到点就倍速、长按松手后挡掉系统补的短按）。
//
//  只搬状态：scheduleHUDHide 触发时才读 surface.isPlaying，搬进去会改
//  行为，留在 PlayerScreen 里；判定逻辑、阈值、时序、手势优先级一字不改。
//

import SwiftUI

/// 播放页画面手势状态（`PlayerScreen` 里 `@State` 持有）。
@Observable
final class PlayerGestureModel {
    /// 按住画面那一下的计时：手指一落下就开始数，到点就倍速。
    /// 武装标志 + 重排序号驱动 PlayerScreen 的 `.task(id:)`，
    /// 松手 / 开始拖动时撤防并抬序号作废上一轮。
    var surfacePressArmed = false
    var surfacePressSerial = 0
    /// 亮度 / 音量的横条浮层：左半边调亮度、右半边调音量，都自己画。
    var gestureHUD: GestureHUDValue?
    /// 横滑调进度时中间那朵「+15s」。
    var seekHUD: Int?
    /// 双击中间那朵播放 / 暂停符号。
    var playPauseHUD: String?
    /// 这一串拖动在调什么：进度、亮度还是音量。起手时按方向定死，中途不再改。
    var dragAxis: DragAxis?
    /// 起手那一刻的亮度或音量。
    var dragValueStart: Double?
    /// 横滑起手时这一集的进度，以及滑到哪儿（松手才真 seek）。
    var seekDragStart: Double?
    var seekDragTarget: Double?
    /// 方向锁定那一刻手指已经走过的距离：算进度 / 亮度 / 音量时从 0 起算，
    /// 不把跨过死区的那 24pt 直接算成进度或亮度。
    var dragOriginOffset: CGFloat = 0
    /// 浮层淡出的重排序号与本轮时长，下一次滑动抬序号作废重排。
    var hudHideSerial = 0
    var hudHideDelay: Double = 0.6
    /// 画面 1/4 处那句话的重排序号：同一句文案连着来两次（比如连着标两集）
    /// 要重新计时，不能沿用上一条的 2 秒（LP 2026-11-08）。
    var hudToastSerial = 0
    /// 最近一次长按触发的时间：长按松手后系统仍会补一次短按，用它挡掉。
    var lastLongPressAt: Date?
}
