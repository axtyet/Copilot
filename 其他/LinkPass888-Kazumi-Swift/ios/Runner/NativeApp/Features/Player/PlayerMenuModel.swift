//
//  PlayerMenuModel.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：菜单 / 弹出层那一组状态。
//
//  归属：
//  * 「更多」菜单的开合与探针（系统菜单不把开合告诉代码，另挂 SystemMenuProbe 看它在不在）；
//  * 更多菜单里几个「开个页面」的入口（PlayerSheet，一次只可能有一张）；
//  * 定时关闭；「播放信息」里媒体地址的「已复制」提示；
//  * 选源面板的控制器与「去规则仓库」延迟跳转标志。
//
//  注意：hideGeneration 同时是控制栏自动隐藏的计时器——每次交互 +1，
//  body 上的 `.task(id:)` 据此取消上一轮自动隐藏并重新计时。
//

import Foundation

/// 播放页菜单 / 弹出层状态（`PlayerScreen` 里 `@State` 持有）。
@Observable
final class PlayerMenuModel {
    /// 「更多」菜单开着：开着的时候不自动收控制栏，否则菜单会变成一张点不动的死图。
    var menuOpen = false
    var menuOpenedAt = Date()
    var probeSawMenu = false
    var probeLastSeen = Date()
    /// 每次交互 +1，body 上的 `.task(id:)` 据此取消上一轮自动隐藏并重新计时。
    var hideGeneration = 0
    /// 更多菜单里几个「开个页面」的入口，一次只可能有一张。
    var activeSheet: PlayerSheet?
    /// 「播放信息」里点了媒体地址后的「已复制」提示，1.2 秒后自动收回。
    var mediaURLCopied = false
    /// 「已复制」收回计时的重排序号，驱动播放信息面板的 `.task(id:)`。
    var mediaURLCopiedSerial = 0
    /// 定时关闭：截止时刻，nil 就是没定。
    var sleepTimerEnd: Date?
    var sleepTimerChosenMinutes: Int?
    var sleepTimerTask: Task<Void, Never>?
    /// 定时关闭世代号：每次定/取消 +1，到点核对还是不是当前这轮。
    var sleepTimerGeneration = 0
    /// 本页实例是否还在屏上（onAppear/onDisappear 维护）：定时关闭
    /// 到点只许退还活着的本页，页面已销毁或被盖住就只清状态。
    var isPlayerScreenOnScreen = false
    /// 播放页内呼出选源面板的控制器与「去规则仓库」延迟跳转标志（§6）。
    var playerSourceController: InfoController?
    var openRuleShopAfterSourceSheet = false
}
