import Foundation

/// How long a route chosen in Requests lasts: for good, or for a while (a
/// temporary rule, which ends by itself; docs/api.md). The desktop's
/// choices (web/src/components/Duration.tsx).
enum RouteDuration: String, CaseIterable {
    case always, hour = "1h", fourHours = "4h", tonight

    /// 23:59 today, on this phone.
    static func tonight(_ now: Date = Date(), calendar: Calendar = .current) -> Date {
        calendar.date(bySettingHour: 23, minute: 59, second: 0, of: now) ?? now
    }

    /// The choices to offer now: too late in the evening, "until tonight"
    /// would be too short for a temporary rule (1 minute at least).
    static func choices(_ now: Date = Date(), calendar: Calendar = .current) -> [RouteDuration] {
        allCases.filter { $0 != .tonight || tonight(now, calendar: calendar).timeIntervalSince(now) >= 120 }
    }

    /// What the API takes: "for", or "until", or neither for good.
    func limits(_ now: Date = Date(), calendar: Calendar = .current) -> (for: String?, until: String?) {
        switch self {
        case .always: return (nil, nil)
        case .hour, .fourHours: return (rawValue, nil)
        case .tonight: return (nil, ISO8601DateFormatter().string(from: Self.tonight(now, calendar: calendar)))
        }
    }
}

/// GET /v1/temporary.
struct TempRuleList: Decodable {
    var rules: [TempRuleInfo]
}

/// A rule that ends by itself.
struct TempRuleInfo: Decodable, Identifiable {
    var id: String
    /// What it is about: "site:openai.com", "category:ai", ...
    var subject: String
    /// The policy it goes through: a line, a group, DIRECT or REJECT.
    var via: String
    var expires: String

    var ends: Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: expires) ?? ISO8601DateFormatter().date(from: expires)
    }

    /// The minutes, hours or days until it ends: the word's key and values.
    static func left(until end: Date, now: Date = Date()) -> (key: String, values: [String: String]) {
        let m = max(0, Int((end.timeIntervalSince(now) / 60).rounded()))
        if m < 60 { return ("temp.minutes", ["n": String(m)]) }
        let h = m / 60
        if h < 48 { return ("temp.hours", ["h": String(h), "m": String(m % 60)]) }
        return ("temp.days", ["d": String(h / 24), "h": String(h % 24)])
    }
}

/// POST /v1/temporary/extend and /v1/temporary/remove.
struct TempChange: Encodable {
    var id: String
    var until: String?
}
