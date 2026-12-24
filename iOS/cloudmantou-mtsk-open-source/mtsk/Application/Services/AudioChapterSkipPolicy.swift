import Foundation

/// Never skip the entire chapter, including when its duration is shorter than
/// the configured intro/outro or not yet known (streaming media).
enum AudioChapterSkipPolicy {
    static func seconds(_ value: Double) -> Double { value.isFinite ? min(max(value, 0), 600) : 0 }
    static func interval(duration: Double, intro: Double, outro: Double) -> ClosedRange<Double>? {
        guard duration.isFinite, duration > 5 else { return nil }
        let start = min(seconds(intro), duration - 5)
        let end = max(start + 5, duration - seconds(outro))
        return start...min(end, duration)
    }
    static func shouldSkipTail(time: Double, duration: Double, intro: Double, outro: Double) -> Bool {
        guard time.isFinite, seconds(outro) > 0,
              let interval = interval(duration: duration, intro: intro, outro: outro) else { return false }
        return interval.upperBound < duration && time >= interval.upperBound
    }

    /// 跳转之后，本章片尾是否算「已处理」：用户自己拖进片尾，是想听这一段，不能马上被跳到下一章；
    /// 拖回片尾之前则重新生效。
    static func tailHandledAfterSeek(to time: Double, duration: Double, intro: Double, outro: Double) -> Bool {
        shouldSkipTail(time: time, duration: duration, intro: intro, outro: outro)
    }
}
