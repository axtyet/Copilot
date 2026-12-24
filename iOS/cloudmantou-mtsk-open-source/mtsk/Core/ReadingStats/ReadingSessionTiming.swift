//
//  ReadingSessionTiming.swift
//  mtsk
//
//  阅读统计 PR2：把“两次心跳之间该记多少秒”和“哪几天算连续阅读”做成纯函数，
//  不碰数据库、不碰定时器，方便单测把边界情况（时钟回退、跨天、今天还没读）都过一遍。
//  有状态的部分（谁在读、什么时候该发下一次心跳）在 ReadingSessionTracker 里。
//

import Foundation

enum ReadingSessionTiming {
    /// 两次心跳之间超过这个时长就按这个时长计入，不管实际隔了多久——
    /// 防止切后台几小时、锁屏一晚上回来，那段空白也被整段算成阅读时间。
    static let defaultIdleThreshold: TimeInterval = 180

    /// 一次心跳该记多少秒。`lastTickAt` 之后、`idleThreshold` 之前的部分会被舍弃，
    /// 时钟被用户往回调或者两个时间戳对不上时记 0，不会倒扣。
    static func activeSeconds(from lastTickAt: Date, to now: Date, idleThreshold: TimeInterval = defaultIdleThreshold) -> Int {
        guard idleThreshold > 0 else { return 0 }
        let delta = now.timeIntervalSince(lastTickAt)
        guard delta.isFinite, delta > 0 else { return 0 }
        return Int(min(delta, idleThreshold).rounded())
    }

    /// 稳定的"天"标识，用来做主键和排序；用固定格式和固定 locale，不受系统语言影响。
    /// 边界按 `calendar` 的时区走（默认当前时区），和书架其它地方的"今天/昨天"分组一致。
    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let formatter = Self.formatter(calendar: calendar)
        return formatter.string(from: date)
    }

    static func date(fromDayKey dayKey: String, calendar: Calendar = .current) -> Date? {
        Self.formatter(calendar: calendar).date(from: dayKey)
    }

    private static func formatter(calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    /// 连续阅读天数：从今天往前数，中间不能断。今天还没读不算断——
    /// 用户一天还没过完，不该在当天就看到昨天开始的连续记录归零（和打卡类 App 的常见做法一致）。
    static func streakDays(activeDayKeys: Set<String>, today: Date, calendar: Calendar = .current) -> Int {
        var cursor = calendar.startOfDay(for: today)
        if !activeDayKeys.contains(dayKey(for: cursor, calendar: calendar)) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: cursor) else { return 0 }
            cursor = yesterday
        }
        var count = 0
        while activeDayKeys.contains(dayKey(for: cursor, calendar: calendar)) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
        }
        return count
    }
}
