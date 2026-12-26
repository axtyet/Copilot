import Foundation

@MainActor
final class TimelineCache {
    static let shared = TimelineCache()

    private let directory: URL

    private init() {
        let support = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? URL(fileURLWithPath: NSTemporaryDirectory())
        directory = support
            .appendingPathComponent("Kazumi", isDirectory: true)
            .appendingPathComponent("timeline", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: - 键

    private func fileURL(currentSeason: Bool, seasonStart: String?) -> URL {
        let name: String
        if currentSeason {
            name = "current.json"
        } else {
            let raw = seasonStart ?? "unknown"
            name = "season-\(raw.replacingOccurrences(of: ":", with: "-")).json"
        }
        return directory.appendingPathComponent(name)
    }

    // MARK: - 存档（内存结构化快照 + 后台落盘）

    private var memoryCurrentSeason: String?
    private var memoryCurrentDays: [JSONValue]?
    private var storedSeason: String?
    private var storedSeasonLoaded = false
    private var memorySeasonDays: [String: [JSONValue]] = [:]

    func storeCurrent(rawDays: [JSONValue], seasonStart: String) {
        guard !Task.isCancelled else { return }
        guard Self.isValidNonEmptyDays(rawDays) else {
            KazumiLogBuffer.shared.append(
                String(localized: "时间表缓存：这一份为空或结构无效，跳过"),
                category: .network
            )
            return
        }
        memoryCurrentSeason = seasonStart
        memoryCurrentDays = rawDays
        storedSeason = seasonStart
        storedSeasonLoaded = true
        let targetURL = fileURL(currentSeason: true, seasonStart: nil)
        Self.writeAsync(rawDays: rawDays, season: seasonStart, to: targetURL)
    }

    func storeSeason(rawDays: [JSONValue], start: String) {
        guard !Task.isCancelled else { return }
        guard Self.isValidNonEmptyDays(rawDays) else { return }
        memorySeasonDays[start] = rawDays
        let targetURL = fileURL(currentSeason: false, seasonStart: start)
        Self.writeAsync(rawDays: rawDays, season: start, to: targetURL)
    }

    nonisolated private static func isValidNonEmptyDays(_ days: [JSONValue]) -> Bool {
        guard days.count == 7 else { return false }
        var hasContent = false
        for day in days {
            guard case let .array(items) = day else { return false }
            if !items.isEmpty { hasContent = true }
        }
        return hasContent
    }

    private static let diskWrites = DispatchQueue(label: "Kazumi.TimelineCache.write", qos: .utility)

    private static func writeAsync(rawDays: [JSONValue], season: String, to url: URL) {
        diskWrites.async {
            let payload = JSONValue.object([
                "season": .string(season),
                "days": .array(rawDays),
            ])
            let text = JSONValue.serialize(payload, pretty: false)
            guard text != "{}" else { return }
            try? Data(text.utf8).write(to: url, options: .atomic)
        }
    }

    // MARK: - 取

    func currentRawDays(seasonStart: String) async -> [JSONValue]? {
        if memoryCurrentSeason == seasonStart, let days = memoryCurrentDays {
            return days
        }
        let previousSeason = memoryCurrentSeason
        let url = fileURL(currentSeason: true, seasonStart: nil)
        let read = await Self.readDays(at: url, seasonStart: seasonStart)
        guard !Task.isCancelled else { return nil }
        if memoryCurrentSeason == seasonStart, let days = memoryCurrentDays { return days }
        guard memoryCurrentSeason == previousSeason else { return nil }
        switch read {
        case let .ok(days):
            memoryCurrentSeason = seasonStart
            memoryCurrentDays = days
            storedSeason = seasonStart
            storedSeasonLoaded = true
            return days
        case .stale:
            memoryCurrentSeason = nil
            memoryCurrentDays = nil
            storedSeason = nil
            storedSeasonLoaded = true
            try? FileManager.default.removeItem(at: url)
            return nil
        case .missing:
            return nil
        }
    }

    private enum DiskRead: Sendable {
        case missing
        case stale
        case ok(days: [JSONValue])
    }

    nonisolated private static func readDays(at url: URL, seasonStart: String) async -> DiskRead {
        guard let data = try? Data(contentsOf: url) else { return .missing }
        let text = String(decoding: data, as: UTF8.self)
        guard let days = decodeDays(text, expectedSeason: seasonStart) else { return .stale }
        return .ok(days: days)
    }

    func localCurrentSnapshot(seasonStart: String) -> (days: [JSONValue], savedAt: Date?)? {
        let url = fileURL(currentSeason: true, seasonStart: nil)
        guard let data = try? Data(contentsOf: url),
              case let .object(root)? = try? JSONValue.decode(String(decoding: data, as: UTF8.self)),
              case let .string(season)? = root["season"], season == seasonStart,
              case let .array(days)? = root["days"], days.count == 7,
              days.allSatisfy({ if case .array = $0 { return true }; return false })
        else { return nil }
        let savedAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return (days, savedAt)
    }

    func storedCurrentSeasonStart() -> String? {
        if let memoryCurrentSeason { return memoryCurrentSeason }
        if storedSeasonLoaded { return storedSeason }
        storedSeasonLoaded = true
        let url = fileURL(currentSeason: true, seasonStart: nil)
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(SeasonIdentityPayload.self, from: data)
        else { return nil }
        storedSeason = payload.season
        return storedSeason
    }

    private struct SeasonIdentityPayload: Decodable {
        let season: String?
    }

    func seasonRawDays(start: String) async -> [JSONValue]? {
        if let cached = memorySeasonDays[start] {
            return cached
        }
        let url = fileURL(currentSeason: false, seasonStart: start)
        let read = await Self.readDays(at: url, seasonStart: start)
        guard !Task.isCancelled else { return nil }
        if let newer = memorySeasonDays[start] { return newer }
        guard case let .ok(days) = read else { return nil }
        memorySeasonDays[start] = days
        return days
    }

    nonisolated private static func decodeDays(_ text: String, expectedSeason: String?) -> [JSONValue]? {
        guard case let .object(root)? = try? JSONValue.decode(text),
              case let .array(days)? = root["days"],
              days.count == 7
        else { return nil }
        if let expectedSeason {
            guard case let .string(season)? = root["season"], season == expectedSeason else { return nil }
        }
        let hasContent = days.contains { day in
            if case let .array(items) = day { return !items.isEmpty }
            return false
        }
        return hasContent ? days : nil
    }
}
