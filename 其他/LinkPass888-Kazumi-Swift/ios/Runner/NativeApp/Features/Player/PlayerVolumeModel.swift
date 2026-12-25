//
//  PlayerVolumeModel.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：系统音量监听那一组状态。
//
//  归属：AVAudioSession 输出音量与 MPVolumeView 滑杆的两条 KVO
//  观察、是否正在监听、以及上一次画出来的音量值（两条来源去重用）。
//
//  音量键只当触发，画的是手势那条浮层（LP 2026-11-06）。
//  两个来源都要挂（LP 2026-11-08 第 3 条）：加载 / 缓冲 / 暂停时
//  会话音量常常一整个阶段都不报变化，只有滑杆会动，所以不能只挂
//  会话那一个。
//
//  只搬状态：observeSystemVolume / observeVolumeSlider /
//  publishVolumeHUD / showVolumeHUD 还要碰手势浮层（gesture.gestureHUD、
//  gesture.dragAxis、scheduleHUDHide），留在 PlayerScreen 里。
//

import Foundation

/// 播放页音量监听状态（`PlayerScreen` 里 `@State` 持有）。
@Observable
final class PlayerVolumeModel {
    var volumeObserver: NSKeyValueObservation?
    var volumeSliderObserver: NSKeyValueObservation?
    /// 这一页还在盯音量吗：`onDisappear` 关掉，晚到的那几拍重试看见它就放弃。
    var isObservingVolume = false
    /// 上一次画出来的音量值：两个观察源会重复报同一个值，拿它去重。
    var lastShownVolume: Double = -1
}
