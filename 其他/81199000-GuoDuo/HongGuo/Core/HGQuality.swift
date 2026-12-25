// 清晰度：自动 / 1080P / 720P / 480P / 360P，选了全局记住（播放、预下、推荐存货都按它取源）。
// - 取源一次拿回这集全部清晰度（core/entry.js），这里按档位挑；没有这一档就往上找最近的一档，上面都没有才往下。
// - 自动：按最近几秒的实际下载速度挑「码率 × 4 ≤ 网速」的最高一档（推荐会并行预下好几部，留足余量）；
//   还没测到网速时先给最高档。
import Foundation

enum HGQuality: Int, CaseIterable, Identifiable {
    case auto = 0, p1080 = 1080, p720 = 720, p480 = 480, p360 = 360
    var id: Int { rawValue }
    var title: String { self == .auto ? "自动" : "\(rawValue)P" }

    static let key = "hg.quality"
    static var current: HGQuality {
        get { HGQuality(rawValue: UserDefaults.standard.integer(forKey: key)) ?? .auto }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    /// 网速余量：码率 × 4 ≤ 实测网速才选这一档
    static let headroom = 4.0

    /// 没给码率时按档位估（实测红果 HEVC：1080P ≈ 460kbps、720P ≈ 290kbps、480P ≈ 265kbps、360P ≈ 200kbps）
    static func estimatedBitrate(_ tier: Int) -> Double {
        switch tier {
        case 1000...: return 600_000
        case 700...: return 350_000
        case 500...: return 300_000
        case 400...: return 270_000
        default: return 200_000
        }
    }

    /// 从这些档位里挑一档。tiers = 每档短边像素（1080 / 720 / 540 …）；bitrates 与 tiers 一一对应（0 = 未知）
    static func pick(tiers: [Int], bitrates: [Int] = [], pref: HGQuality = current, bps: Double? = HGNetMeter.shared.bps) -> Int? {
        var rate: [Int: Double] = [:]
        for (i, t) in tiers.enumerated() where t > 0 {
            let b = i < bitrates.count ? Double(bitrates[i]) : 0
            rate[t] = max(rate[t] ?? 0, b > 0 ? b : estimatedBitrate(t))
        }
        let ts = rate.keys.sorted()
        guard let top = ts.last else { return nil }
        guard pref != .auto else {
            guard let bps else { return top }
            return ts.last { (rate[$0] ?? 0) * headroom <= bps } ?? ts.first
        }
        return ts.first { $0 >= pref.rawValue } ?? top
    }

    /// 片源排序：选中的那一档放最前，其余按离它的远近（同样远先高后低）——前面的下不动再试后面的
    static func ordered(_ variants: [HGVariant], pref: HGQuality = current) -> (list: [HGVariant], tier: Int?) {
        guard let want = pick(tiers: variants.map(\.tier), bitrates: variants.map { $0.bitrate ?? 0 }, pref: pref) else {
            return (variants, nil)
        }
        let list = variants.enumerated().sorted { a, b in
            let da = abs(a.element.tier - want), db = abs(b.element.tier - want)
            if da != db { return da < db }
            if a.element.tier != b.element.tier { return a.element.tier > b.element.tier }
            return a.offset < b.offset
        }.map(\.element)
        return (list, want)
    }
}

extension HGVariant {
    /// 档位 = 短边像素；没宽高时从「720p」这类标签里读，都没有为 0（只有一种清晰度的片源）
    var tier: Int {
        if let w = width, let h = height, w > 0, h > 0 { return min(w, h) }
        return Int(quality.filter(\.isNumber)) ?? 0
    }
}

/// 这集缓存的是哪一档、这集一共有哪些档（换清晰度时判断缓存还能不能用）
struct HGTierInfo: Codable, Equatable {
    var chosen: Int
    var tiers: [Int]
    var bitrates: [Int]

    init(chosen: Int, variants: [HGVariant]) {
        var seen: [Int: Int] = [:]
        for v in variants where v.tier > 0 { seen[v.tier] = max(seen[v.tier] ?? 0, v.bitrate ?? 0) }
        let ts = seen.keys.sorted(by: >)
        self.chosen = chosen; tiers = ts; bitrates = ts.map { seen[$0] ?? 0 }
    }

    /// 按现在的清晰度设置，这集该放哪一档
    func wanted(_ pref: HGQuality = HGQuality.current) -> Int? { HGQuality.pick(tiers: tiers, bitrates: bitrates, pref: pref) }
}

/// 实测下载速度：所有在下的视频加在一起，取最近 4 秒窗口（并行预下时是总带宽，不是单条连接）
final class HGNetMeter: @unchecked Sendable {
    static let shared = HGNetMeter()
    private let lock = NSLock()
    private var samples: [(t: TimeInterval, n: Int)] = []
    private var last: (bps: Double, at: TimeInterval)?

    func add(_ bytes: Int) {
        let now = Date.timeIntervalSinceReferenceDate
        lock.withLock {
            samples.append((now, bytes))
            samples.removeAll { now - $0.t > 4 }
            guard let first = samples.first, now - first.t >= 1 else { return }
            let total = samples.dropFirst().reduce(0) { $0 + $1.n }
            guard total >= 256 * 1024 else { return }
            last = (Double(total) * 8 / (now - first.t), now)
        }
    }

    /// 最近 10 分钟内测到的网速（bit/s）；没测到返回 nil
    var bps: Double? {
        lock.withLock {
            guard let l = last, Date.timeIntervalSinceReferenceDate - l.at < 600 else { return nil }
            return l.bps
        }
    }
}
