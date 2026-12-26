import Foundation
import Observation

struct BangumiTimelineEntry: Codable, Hashable, Sendable {
    var weekday: Int
    var showInTimeline: Bool
    var weekdayCustom: Bool

    init(weekday: Int, showInTimeline: Bool = false, weekdayCustom: Bool = false) {
        self.weekday = Self.normalize(weekday)
        self.showInTimeline = showInTimeline
        self.weekdayCustom = weekdayCustom
    }

    static func normalize(_ weekday: Int) -> Int {
        min(7, max(1, weekday))
    }

    private enum CodingKeys: String, CodingKey {
        case weekday
        case show
        case custom
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let weekday = try container.decodeIfPresent(Int.self, forKey: .weekday) ?? 1
        self.weekday = Self.normalize(weekday)
        self.showInTimeline = try container.decodeIfPresent(Bool.self, forKey: .show) ?? false
        self.weekdayCustom = try container.decodeIfPresent(Bool.self, forKey: .custom) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(weekday, forKey: .weekday)
        try container.encode(showInTimeline, forKey: .show)
        if weekdayCustom {
            try container.encode(true, forKey: .custom)
        }
    }
}

@MainActor
@Observable
final class BangumiTimelineStore {
    static let shared = BangumiTimelineStore()

    private static let storageKey = "kazumi.settings.bangumiTimelineEntries"
    private static let legacyKey = "kazumi.timeline.entries"

    private(set) var entries: [Int: BangumiTimelineEntry] = [:]

    private(set) var revision = 0

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entries = Self.load(defaults)
    }

    func entry(for bangumiID: Int) -> BangumiTimelineEntry? {
        entries[bangumiID]
    }

    var customWeekdays: [Int: Int] {
        entries.reduce(into: [Int: Int]()) { result, pair in
            guard pair.value.weekdayCustom else { return }
            result[pair.key] = BangumiTimelineEntry.normalize(pair.value.weekday)
        }
    }

    var shownWeekdays: [Int: Int] {
        entries.reduce(into: [Int: Int]()) { result, pair in
            guard pair.value.showInTimeline else { return }
            result[pair.key] = BangumiTimelineEntry.normalize(pair.value.weekday)
        }
    }

    func setWeekday(_ weekday: Int, for bangumiID: Int) {
        var entry = entries[bangumiID] ?? BangumiTimelineEntry(weekday: weekday)
        entry.weekday = BangumiTimelineEntry.normalize(weekday)
        entry.weekdayCustom = true
        entries[bangumiID] = entry
        save()
    }

    func setShowInTimeline(_ value: Bool, for bangumiID: Int, weekday: Int) {
        var entry = entries[bangumiID] ?? BangumiTimelineEntry(weekday: weekday)
        entry.showInTimeline = value
        entries[bangumiID] = entry
        save()
    }

    func remove(_ bangumiID: Int) {
        guard entries.removeValue(forKey: bangumiID) != nil else { return }
        save()
    }

    func dropIfNotWatching(_ bangumiID: Int, collectType: CollectType) {
        guard collectType != .watching else { return }
        remove(bangumiID)
    }

    // MARK: - 合并

    func resolveWeekdays(
        inCalendar: Set<Int>,
        collectTypes: [Int: CollectType],
        includeManualAdditions: Bool = true
    ) -> [Int: Int] {
        let shown = includeManualAdditions ? shownWeekdays : [:]
        var weekdays: [Int: Int] = [:]
        for (bangumiID, weekday) in customWeekdays {
            if !inCalendar.contains(bangumiID), shown[bangumiID] == nil { continue }
            weekdays[bangumiID] = weekday
        }
        for (bangumiID, weekday) in shown {
            if weekdays[bangumiID] != nil { continue }
            if inCalendar.contains(bangumiID) { continue }
            guard collectTypes[bangumiID] == .watching else { continue }
            weekdays[bangumiID] = weekday
        }
        return weekdays
    }

    // MARK: - 持久化

    private func save() {
        revision &+= 1
        let stored = entries.reduce(into: [String: BangumiTimelineEntry]()) { result, pair in
            result[String(pair.key)] = pair.value
        }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    private static func load(_ defaults: UserDefaults) -> [Int: BangumiTimelineEntry] {
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([String: BangumiTimelineEntry].self, from: data) {
            return normalizeKeys(decoded)
        }
        if let data = defaults.data(forKey: legacyKey) {
            let migrated = migrateLegacy(data)
            if !migrated.isEmpty {
                let stored = migrated.reduce(into: [String: BangumiTimelineEntry]()) { result, pair in
                    result[String(pair.key)] = pair.value
                }
                if let encoded = try? JSONEncoder().encode(stored) {
                    defaults.set(encoded, forKey: storageKey)
                }
            }
            return migrated
        }
        return [:]
    }

    private static func normalizeKeys(
        _ stored: [String: BangumiTimelineEntry]
    ) -> [Int: BangumiTimelineEntry] {
        stored.reduce(into: [Int: BangumiTimelineEntry]()) { result, pair in
            guard let id = Int(pair.key) else { return }
            result[id] = pair.value
        }
    }

    private static func migrateLegacy(_ data: Data) -> [Int: BangumiTimelineEntry] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else {
            return [:]
        }
        var result: [Int: BangumiTimelineEntry] = [:]
        for (key, value) in root {
            guard let id = Int(key) else { continue }
            result[id] = BangumiTimelineEntry(
                weekday: value["weekday"] as? Int ?? 1,
                showInTimeline: value["showInTimeline"] as? Bool ?? false,
                weekdayCustom: value["weekdayCustom"] as? Bool ?? false
            )
        }
        return result
    }

}