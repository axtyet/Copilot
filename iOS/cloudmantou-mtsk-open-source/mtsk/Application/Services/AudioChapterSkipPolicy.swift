import Foundation

/// 有声书片头 / 片尾跳过规则。
///
/// 规则只服务于听书播放页：章节时长未知、配置覆盖整章或剩余内容不足 5 秒时，
/// 整章都不跳过；用户手动拖进片头 / 片尾后，也不会被立刻拉走。
enum AudioChapterSkipPolicy {
    /// 单项最多跳过 1 小时，足够覆盖常见片头片尾，同时避免误输入把进度带到章节末尾。
    static let maximumSeconds: Double = 3600
    /// 跳过片头片尾后至少保留 5 秒正文；更短的章节整章不跳过。
    static let minimumPlayableSeconds: Double = 5

    struct Settings: Equatable {
        let intro: Double
        let outro: Double
    }

    static func seconds(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), maximumSeconds) : 0
    }

    /// 可播放区间。返回 `nil` 表示本章不应用任何跳过（时长未知、章节太短或两项互相覆盖）。
    static func interval(duration: Double, intro: Double, outro: Double) -> ClosedRange<Double>? {
        guard duration.isFinite, duration > minimumPlayableSeconds else { return nil }
        let start = seconds(intro)
        let end = duration - seconds(outro)
        guard end - start >= minimumPlayableSeconds else { return nil }
        return start...end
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

    /// 「当前位置设为片头结束」：向下取整，保证新章节不会跳过用户标记位置之后的内容。
    static func introSeconds(at time: Double) -> Double? {
        guard time.isFinite, time >= 0 else { return nil }
        return seconds(floor(time))
    }

    /// 「当前位置设为片尾开始」：向上取整，保证片尾从用户标记位置或更早开始，不多播片尾。
    static func outroSeconds(at time: Double, duration: Double) -> Double? {
        guard time.isFinite, duration.isFinite, duration > 0 else { return nil }
        let position = min(max(time, 0), duration)
        return seconds(ceil(duration - position))
    }

    // MARK: - 按书持久化

    static func introKey(bookID: String) -> String { "audio.skipIntro." + bookID }
    static func outroKey(bookID: String) -> String { "audio.skipOutro." + bookID }

    static func load(bookID: String, defaults: UserDefaults) -> Settings {
        Settings(
            intro: seconds(defaults.double(forKey: introKey(bookID: bookID))),
            outro: seconds(defaults.double(forKey: outroKey(bookID: bookID)))
        )
    }

    static func save(_ settings: Settings, bookID: String, defaults: UserDefaults) {
        defaults.set(seconds(settings.intro), forKey: introKey(bookID: bookID))
        defaults.set(seconds(settings.outro), forKey: outroKey(bookID: bookID))
    }
}
