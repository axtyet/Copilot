//
//  PlayerSurfaceFeedbackModel.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：画面上的即时反馈那一组状态。
//
//  归属：
//  * 画面锁（锁上 / 解开、锁着时点一下浮出的解锁提示）；
//  * 截图取景框闪光；
//  * 超分档位切换后在 1/4 线上的提示。
//
//  只搬「只碰自己那组状态」的定时函数（showUnlockAffordance、
//  flashScreenshot、flashSuperResolution）；toggleSurfaceLock、
//  takeScreenshot、applySuperResolution 还要碰菜单、控制栏、
//  内核与设置，留在 PlayerScreen 里。
//
//  带方法所以跟 PlayerSurfaceModel 一样标 @MainActor：Task 闭包里
//  写回自己的状态，在严格并发下才合法。
//

import SwiftUI

/// 播放页画面反馈状态（`PlayerScreen` 里 `@State` 持有）。
@MainActor
@Observable
final class PlayerSurfaceFeedbackModel {
    /// 画面是否锁住（LP 2026-10-28 第 4 条）：锁上手势全不响应，只留
    /// 「点一下把左边缘那颗锁定钮叫出来」。锁定钮在画面左边缘、截图钮
    /// 在右边缘，跟快退 / 快进那两颗同一行（竖向居中）。
    var isLocked = false
    /// 锁着时点一下只把解锁那一颗浮出来几秒——这是唯一的解锁入口。
    var unlockAffordanceShown = false
    /// 解锁提示收回计时的重排序号：PlayerScreen 的 `.task(id:)` 据此
    /// 取消上一轮并重新计时，视图消失时系统自动取消。
    var unlockAffordanceSerial = 0
    /// 截图取景框动画进度（0 → 1 走一遍）。
    var screenshotFlash: CGFloat = 0
    var screenshotFlashSerial = 0
    /// 超分档位提示文案，1.4 秒后自己收回。
    /// 切超分档位时在 1/4 那条线上提示一下（Colo 2026-10-28）。
    var superResolutionHUD: String?
    var superResolutionHUDSerial = 0

    /// 锁着时点一下：只把解锁那一颗浮出来，1.2 秒后自己收回（与其它按钮浮现同长）。
    /// 已经浮着时再点也重新计时（序号照样抬，`.task(id:)` 重排），
    /// 不然第二次点完只剩上一轮的零头，看着像刚出来就消失。
    func showUnlockAffordance() {
        if !unlockAffordanceShown {
            withAnimation(.easeOut(duration: 0.2)) { unlockAffordanceShown = true }
        }
        unlockAffordanceSerial &+= 1
    }

    /// 锁上 / 解开时立刻收回解锁提示，并作废它的收回计时。
    func cancelUnlockAffordance() {
        unlockAffordanceSerial &+= 1
        unlockAffordanceShown = false
    }

    /// 取景框从外往里收、同时淡入淡出，0 → 1 走 0.55 秒（Colo 3667 的数）。
    /// 先无动画归零、下一拍再动画到 1，连拍时每拍都从 0 重播；
    /// 中间帧靠 ScreenshotFlashView 的 Animatable 插值真画出来。
    func flashScreenshot() {
        screenshotFlash = 0
        screenshotFlashSerial &+= 1
        let serial = screenshotFlashSerial
        DispatchQueue.main.async { [weak self] in
            guard let self, serial == screenshotFlashSerial else { return }
            withAnimation(.linear(duration: 0.55)) { screenshotFlash = 1 }
        }
    }

    /// 超分档位提示：1.4 秒后自己收回。
    func flashSuperResolution(_ text: String) {
        withAnimation(.easeOut(duration: 0.15)) { superResolutionHUD = text }
        superResolutionHUDSerial &+= 1
    }
}
