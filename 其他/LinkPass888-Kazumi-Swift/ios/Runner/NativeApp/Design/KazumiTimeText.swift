import Foundation

enum KazumiTimeText {
    static func clock(_ date: Date) -> String {
        clockFormatter.string(from: date)
    }

    static func relative(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return String(localized: "今天 \(String(describing: clock(date)))") }
        if calendar.isDateInYesterday(date) { return String(localized: "昨天 \(String(describing: clock(date)))") }
        return SystemDateText.date(date, includeYear: false)
    }

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "H:mm"
        return formatter
    }()
}
