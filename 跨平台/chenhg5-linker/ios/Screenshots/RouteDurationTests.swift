import XCTest
@testable import Linker

/// How long a route chosen in Requests lasts, as the API takes it, and the
/// time left as the page says it.
final class RouteDurationTests: XCTestCase {
    private let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func at(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    func testWhatTheAPITakes() {
        let now = at("2026-12-29T20:00:00Z")
        XCTAssertNil(RouteDuration.always.limits(now).for)
        XCTAssertNil(RouteDuration.always.limits(now).until)
        XCTAssertEqual(RouteDuration.hour.limits(now).for, "1h")
        XCTAssertEqual(RouteDuration.fourHours.limits(now).for, "4h")
        XCTAssertNil(RouteDuration.tonight.limits(now, calendar: utc).for)
        XCTAssertEqual(RouteDuration.tonight.limits(now, calendar: utc).until, "2026-12-29T23:59:00Z")
    }

    func testTonightIsNotOfferedJustBeforeMidnight() {
        XCTAssertTrue(RouteDuration.choices(at("2026-12-29T23:50:00Z"), calendar: utc).contains(.tonight))
        XCTAssertEqual(RouteDuration.choices(at("2026-12-29T23:58:30Z"), calendar: utc), [.always, .hour, .fourHours])
        XCTAssertEqual(RouteDuration.choices(at("2026-12-29T23:59:30Z"), calendar: utc), [.always, .hour, .fourHours])
    }

    func testTimeLeft() {
        let now = at("2026-12-29T20:00:00Z")
        XCTAssertEqual(TempRuleInfo.left(until: at("2026-12-29T20:45:10Z"), now: now).values, ["n": "45"])
        XCTAssertEqual(TempRuleInfo.left(until: at("2026-12-29T23:59:00Z"), now: now).values, ["h": "3", "m": "59"])
        XCTAssertEqual(TempRuleInfo.left(until: at("2027-01-03T01:00:00Z"), now: now).values, ["d": "4", "h": "5"])
        XCTAssertEqual(TempRuleInfo.left(until: at("2026-12-29T19:00:00Z"), now: now).values, ["n": "0"])
    }

    func testTheDaemonsTimes() {
        // Go writes up to nine decimals.
        for t in ["2026-12-29T20:00:00Z", "2026-12-29T20:00:00.123456789Z", "2026-12-29T20:00:00.12+08:00"] {
            XCTAssertNotNil(TempRuleInfo(id: "1", subject: "site:a.com", via: "DIRECT", expires: t).ends, t)
        }
    }
}
