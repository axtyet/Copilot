import Foundation

/// 切换书源页刚关上的一小段时间里，发现页左上角的「< 返回」和左缘右滑都不回书架。
///
/// 切换书源页左上角的「<」和发现页的「< 返回」在屏幕上是同一个位置：选择页正在 pop 时按下的那一下、
/// 或者连点的第二下，会穿透到下面的「< 返回」上，首页就直接跳回了书架（2026-10-18 录屏逐帧确认）。
enum DiscoverBackGuard {
    /// 从选择页最后一次记下关闭算起的保护时长。RootView 在两个时刻记：选中书源发起 pop 时，
    /// 和选择页 onDisappear（pop 动画结束、页面离开屏幕）时，所以 pop 动画本身全程都在保护里，
    /// 这个时长只需要盖住动画结束之后的那一段。
    ///
    /// 取 0.6 秒：pop 动画实测约 0.3 秒（iOS 26.5 模拟器录屏逐帧），用户录屏里穿透的那一下落在选择页
    /// 关闭后约 0.5 秒；就算 onDisappear 在动画一开始就触发，0.6 秒也盖得住动画加紧跟着的那一下。
    /// 再长就会挡到看清新书源后真想回书架的那一下。
    static let interval: TimeInterval = 0.6

    /// `now` 和 `pickerClosedAt` 用同一个单调时钟（`ProcessInfo.systemUptime`）。
    static func allowsBack(now: TimeInterval, pickerClosedAt: TimeInterval?) -> Bool {
        guard let pickerClosedAt else { return true }
        let elapsed = now - pickerClosedAt
        // 单调时钟不会倒退；真遇到也放行，宁可偶尔误回书架，也不能把返回一直锁住。
        return elapsed < 0 || elapsed >= interval
    }
}
