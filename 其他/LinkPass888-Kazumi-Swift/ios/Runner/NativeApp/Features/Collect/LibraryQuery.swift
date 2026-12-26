import Foundation

enum CollectSort: String, CaseIterable, Identifiable, Hashable, Sendable {
    case updateTime
    case recentlyChanged
    case title
    case rating
    case airDate

    var id: String { rawValue }

    var label: String {
        switch self {
        case .updateTime: String(localized: "更新时间")
        case .recentlyChanged: String(localized: "最近变更")
        case .title: String(localized: "番剧名称")
        case .rating: String(localized: "评分最高")
        case .airDate: String(localized: "开播时间")
        }
    }
}

enum CollectLibraryQuery {
    // MARK: - 过滤

    static func filter(_ entries: [LibraryEntry], type: CollectType?, query: String) -> [LibraryEntry] {
        let terms = query
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)

        return entries.filter { entry in
            if let type, entry.collectType != type { return false }
            guard !terms.isEmpty else { return true }
            let names = [entry.nameCn, entry.name].joined(separator: "\n").lowercased()
            return terms.allSatisfy { names.contains($0) }
        }
    }

    // MARK: - 排序

    static func sort(
        _ entries: [LibraryEntry],
        by sort: CollectSort,
        updateTimes: [Int: Date]
    ) -> [LibraryEntry] {
        entries.sorted { lhs, rhs in
            switch sort {
            case .updateTime:
                switch (updateTimes[lhs.id], updateTimes[rhs.id]) {
                case (nil, nil):
                    return lhs.id < rhs.id
                case (nil, _):
                    return false
                case (_, nil):
                    return true
                case let (left?, right?):
                    if left != right { return left > right }
                    return lhs.id < rhs.id
                }

            case .recentlyChanged:
                return tieBreak(lhs, rhs)

            case .title:
                let left = lhs.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                let right = rhs.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                if left.isEmpty || right.isEmpty {
                    if left.isEmpty, right.isEmpty { return tieBreak(lhs, rhs) }
                    return !left.isEmpty
                }
                let result = left.compare(
                    right,
                    options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                    range: nil,
                    locale: .current
                )
                if result != .orderedSame { return result == .orderedAscending }
                return tieBreak(lhs, rhs)

            case .rating:
                if lhs.rating <= 0 || rhs.rating <= 0 {
                    if lhs.rating <= 0, rhs.rating <= 0 { return tieBreak(lhs, rhs) }
                    return lhs.rating > 0
                }
                if lhs.rating != rhs.rating { return lhs.rating > rhs.rating }
                return tieBreak(lhs, rhs)

            case .airDate:
                let left = dayValue(lhs.airDate)
                let right = dayValue(rhs.airDate)
                if left == nil || right == nil {
                    if left == nil, right == nil { return tieBreak(lhs, rhs) }
                    return left != nil
                }
                if left != right { return left! > right! }
                return tieBreak(lhs, rhs)
            }
        }
    }

    private static func tieBreak(_ lhs: LibraryEntry, _ rhs: LibraryEntry) -> Bool {
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
        return lhs.id < rhs.id
    }

    private static func dayValue(_ text: String) -> Int? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "-")
        guard parts.count >= 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1...12).contains(month),
              (1...31).contains(day)
        else { return nil }
        return year * 10_000 + month * 100 + day
    }

    // MARK: - 「更新时间」

    static func updateTimeForWeekday(
        hour: Int,
        minute: Int,
        weekday: Int,
        now: Date,
        firstAir: Date?
    ) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current

        let target = min(7, max(1, weekday))
        let today = calendar.startOfDay(for: now)
        let isoWeekday = ((calendar.component(.weekday, from: today) + 5) % 7) + 1
        let daysBack = (isoWeekday - target + 7) % 7
        guard let day = calendar.date(byAdding: .day, value: -daysBack, to: today) else {
            return nil
        }

        func slot(on day: Date) -> Date? {
            var components = calendar.dateComponents([.year, .month, .day], from: day)
            components.hour = hour
            components.minute = minute
            components.second = 0
            return calendar.date(from: components)
        }

        guard var epoch = slot(on: day) else { return nil }
        if epoch > now {
            guard let lastWeek = calendar.date(byAdding: .day, value: -7, to: day),
                  let previous = slot(on: lastWeek)
            else { return nil }
            epoch = previous
        }

        if let firstAir, epoch < firstAir { return nil }
        return epoch
    }
}
