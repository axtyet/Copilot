import Foundation

enum SystemDateText {
    private final class FormatterCache: @unchecked Sendable {
        static let shared = FormatterCache()

        private let lock = NSLock()
        private var withYearFormatter: DateFormatter?
        private var withoutYearFormatter: DateFormatter?
        private var localeObserver: NSObjectProtocol?

        private init() {
            localeObserver = NotificationCenter.default.addObserver(
                forName: NSLocale.currentLocaleDidChangeNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.invalidate()
            }
        }

        private func invalidate() {
            lock.lock()
            withYearFormatter = nil
            withoutYearFormatter = nil
            lock.unlock()
        }

        func string(from date: Date, includeYear: Bool) -> String {
            lock.lock()
            defer { lock.unlock() }
            if withYearFormatter == nil || withoutYearFormatter == nil {
                rebuildLocked()
            }
            let formatter = includeYear ? withYearFormatter! : withoutYearFormatter!
            return formatter.string(from: date)
        }

        private func rebuildLocked() {
            let locale = Locale.current
            let probe = DateFormatter()
            probe.locale = locale
            probe.dateStyle = .short
            probe.timeStyle = .none
            let shortPattern = probe.dateFormat ?? "y-MM-dd"

            let withYear = DateFormatter()
            withYear.locale = locale
            withYear.dateFormat = shortPattern

            let withoutYear = DateFormatter()
            withoutYear.locale = locale
            withoutYear.dateFormat = SystemDateText.withoutYear(shortPattern)

            withYearFormatter = withYear
            withoutYearFormatter = withoutYear
        }
    }

    static func date(_ date: Date, includeYear: Bool) -> String {
        FormatterCache.shared.string(from: date, includeYear: includeYear)
    }

    private static func withoutYear(_ pattern: String) -> String {
        var text = pattern.replacingOccurrences(
            of: "y+",
            with: "",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: "([^A-Za-z])\\1+",
            with: "$1",
            options: .regularExpression
        )
        while let first = text.first, !first.isLetter {
            text.removeFirst()
        }
        while let last = text.last, !last.isLetter {
            text.removeLast()
        }
        return text.isEmpty ? pattern : text
    }
}
