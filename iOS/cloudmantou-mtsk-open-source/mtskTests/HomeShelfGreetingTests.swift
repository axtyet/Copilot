//
//  HomeShelfGreetingTests.swift
//  mtskTests
//
//  书架顶栏时段问候的回归测试：小时分界、跨零点、日历时区与文案完整性。
//

import Foundation
import XCTest
@testable import mtsk

final class HomeShelfGreetingTests: XCTestCase {
    /// 固定公历与东八区，避免测试结果随本机时区变化。
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return calendar
    }()

    func testEachHourMapsToExpectedPeriod() {
        let expected: [HomeShelfGreeting] = [
            .lateNight, .lateNight, .lateNight, .lateNight, .lateNight, // 00–04
            .morning, .morning, .morning, .morning,                     // 05–08
            .forenoon, .forenoon, .forenoon,                            // 09–11
            .noon, .noon,                                               // 12–13
            .afternoon, .afternoon, .afternoon,                         // 14–16
            .dusk,                                                      // 17
            .evening, .evening, .evening, .evening, .evening,           // 18–22
            .lateNight                                                  // 23
        ]
        XCTAssertEqual(expected.count, 24)
        for hour in 0..<24 {
            XCTAssertEqual(HomeShelfGreeting.period(forHour: hour), expected[hour], "hour=\(hour)")
        }
    }

    func testPeriodBoundariesRespectMinutes() {
        let times: [(hour: Int, minute: Int, period: HomeShelfGreeting)] = [
            (0, 0, .lateNight), (4, 59, .lateNight),
            (5, 0, .morning), (8, 59, .morning),
            (9, 0, .forenoon), (11, 59, .forenoon),
            (12, 0, .noon), (13, 59, .noon),
            (14, 0, .afternoon), (16, 59, .afternoon),
            (17, 0, .dusk), (17, 59, .dusk),
            (18, 0, .evening), (22, 59, .evening),
            (23, 0, .lateNight), (23, 59, .lateNight)
        ]
        for time in times {
            let date = makeDate(hour: time.hour, minute: time.minute)
            XCTAssertEqual(
                HomeShelfGreeting.period(at: date, calendar: calendar), time.period,
                "\(time.hour):\(time.minute)"
            )
        }
    }

    func testSubtitleUsesPassedCalendar() {
        let date = makeDate(hour: 5, minute: 30) // 东八区 05:30 → 早上
        XCTAssertEqual(HomeShelfGreeting.period(at: date, calendar: calendar), .morning)
        XCTAssertEqual(
            HomeShelfGreeting.subtitle(at: date, calendar: calendar),
            HomeShelfGreeting.morning.subtitle
        )
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        // 同一时刻在 UTC 是前一天 21:30 → 晚上。
        XCTAssertEqual(HomeShelfGreeting.period(at: date, calendar: utc), .evening)
    }

    func testEveryPeriodHasNonEmptySubtitle() {
        XCTAssertEqual(HomeShelfGreeting.allCases.count, 7)
        for period in HomeShelfGreeting.allCases {
            XCTAssertFalse(period.subtitle.isEmpty, "\(period)")
        }
    }

    private func makeDate(hour: Int, minute: Int) -> Date {
        let components = DateComponents(year: 2026, month: 12, day: 25, hour: hour, minute: minute)
        return calendar.date(from: components)!
    }
}
