import Foundation
import Observation

/// 久看提醒（同电视版、同安卓 WatchCare）：连续观看每满 1 小时在画面顶上提示一次
/// （1、2、3 小时……逐次累加），不暂停。停了 10 分钟以上算休息过，重新计时。
/// 计时隔一会儿存一次，换集、换剧、退出再进来都接着算
@MainActor @Observable
final class HGWatchCare {
    static let shared = HGWatchCare()

    static let key = "hg.watchCare.v1"
    private static let msKey = "hg.watchCare.ms", tickKey = "hg.watchCare.tick", shownKey = "hg.watchCare.shown"

    /// 每满这么多分钟提醒一次
    static let stepMinutes = 60
    /// 停了超过这么久就算「休息过了」
    static let breakMs = 10 * 60_000
    /// 一次心跳最多算这么久：心跳被卡住再回来时，不会一下子跳过提醒点
    private static let maxDeltaMs = 5_000
    private static let saveEveryMs = 10_000

    /// 开关，默认开
    static var enabled: Bool {
        let d = UserDefaults.standard
        return d.object(forKey: key) == nil ? true : d.bool(forKey: key)
    }

    /// 每到一个提醒点加 1，播放页据此弹提示
    private(set) var firedCount = 0
    @ObservationIgnored private(set) var message = ""

    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var accMs = 0
    @ObservationIgnored private var lastTick = 0
    @ObservationIgnored private var shown = 0
    @ObservationIgnored private var savedAt = 0

    /// 纯计算：这一下心跳之后的累计时长、已提醒到第几次、这次要不要提醒（0 = 不用）
    nonisolated static func advance(now: Int, lastTick: Int, accMs: Int, shown: Int, stepMinutes: Int) -> (accMs: Int, shown: Int, dueMinutes: Int) {
        var acc = accMs, done = shown
        var delta = lastTick <= 0 ? 0 : now - lastTick
        // 停了很久，或者系统时间被往回调了：重新计时
        if delta < 0 || delta > breakMs { acc = 0; done = 0; delta = 0 }
        acc += min(delta, maxDeltaMs)
        guard stepMinutes > 0 else { return (acc, done, 0) }
        let reached = acc / (stepMinutes * 60_000)
        return reached > done ? (acc, reached, reached * stepMinutes) : (acc, done, 0)
    }

    /// 「1 小时 30 分钟」这样的时长
    nonisolated static func durationLabel(_ minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m) 分钟" }
        return m == 0 ? "\(h) 小时" : "\(h) 小时 \(m) 分钟"
    }

    /// 播放器心跳里调，只在真的出着画面时调
    func watching(now: Int = Int(Date().timeIntervalSince1970 * 1000)) {
        let d = UserDefaults.standard
        if !loaded {
            loaded = true
            // 时间戳按浮点读：毫秒级时间戳超出 32 位，从启动参数传进来时按整数读会被截断
            accMs = Int(d.double(forKey: Self.msKey)); lastTick = Int(d.double(forKey: Self.tickKey)); shown = d.integer(forKey: Self.shownKey)
        }
        let step = Self.advance(now: now, lastTick: lastTick, accMs: accMs, shown: shown, stepMinutes: Self.enabled ? Self.stepMinutes : 0)
        accMs = step.accMs; shown = step.shown; lastTick = now
        if step.dueMinutes > 0 {
            message = "已连续观看 \(Self.durationLabel(step.dueMinutes))，请适当休息"
            firedCount += 1
            HGTrace.log("care 久看提醒 \(step.dueMinutes) 分钟")
        }
        if step.dueMinutes > 0 || now - savedAt >= Self.saveEveryMs || now < savedAt {
            savedAt = now
            d.set(accMs, forKey: Self.msKey); d.set(now, forKey: Self.tickKey); d.set(shown, forKey: Self.shownKey)
        }
    }
}
