import Foundation
import Observation

struct BangumiAirSchedule: Hashable, Sendable {
    var first: Date
    var period: TimeInterval

    func currentEpisode(now: Date = Date()) -> Int? {
        guard period > 0 else { return nil }
        let elapsed = now.timeIntervalSince(first)
        guard elapsed >= 0 else { return nil }
        return Int(elapsed / period) + 1
    }
}


@MainActor
@Observable
final class BangumiAirTimeService {
    static let shared = BangumiAirTimeService()

    private(set) var times: [Int: String] = [:]
    private(set) var schedules: [Int: BangumiAirSchedule] = [:]
    private(set) var malIDs: [Int: Int] = [:]
    private(set) var isLoading = false

    private var loadedSeasons = Set<String>()
    private var inFlight: [String: Task<Void, Never>] = [:]

    private static let maxAge: TimeInterval = 7 * 24 * 60 * 60
    private static let cacheMaxAge: TimeInterval = 365 * 24 * 60 * 60

    private let directory: URL
    private let sessionProvider: ProxyAwareURLSession
    private var session: URLSession { sessionProvider.session }

    private init() {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        directory = support
            .appendingPathComponent("Kazumi", isDirectory: true)
            .appendingPathComponent("update_times", isDirectory: true)

        sessionProvider = ProxyAwareURLSession {
            let configuration = URLSessionConfiguration.default
            configuration.timeoutIntervalForRequest = 15
            KazumiNetworkPolicy.applyProxy(to: configuration)
            return configuration
        }
    }

    // MARK: - 查询

    func nextUpdateEpoch(for subjectID: Int, now: Date = Date()) -> Int? {
        if let airing = AniListClient.shared.staleCached(subjectID, now: now), !airing.finished {
            if airing.isFresh(at: now) { return airing.airingAt }
            if let period = schedules[subjectID]?.period, period > 0 {
                return airing.airingAt + Int(period * 1000)
            }
        }
        return nextUpdateEpochFromSeason(subjectID: subjectID, now: now)
    }

    private func nextUpdateEpochFromSeason(subjectID: Int, now: Date) -> Int? {
        guard let schedule = schedules[subjectID], schedule.period > 0 else { return nil }
        let elapsed = now.timeIntervalSince(schedule.first)
        guard elapsed >= 0 else { return nil }
        let period = schedule.period
        let periods = (elapsed / period).rounded(.down) + 1
        return Int((schedule.first.timeIntervalSince1970 + periods * period) * 1000)
    }

    func airTime(for subjectID: Int) -> String? {
        guard let epoch = nextUpdateEpoch(for: subjectID) else { return nil }
        return Self.timeText(Date(timeIntervalSince1970: Double(epoch) / 1000))
    }

    func currentEpisode(for subjectID: Int, now: Date = Date()) -> Int? {
        if let airing = AniListClient.shared.staleCached(subjectID, now: now), !airing.finished {
            return airing.isFresh(at: now) ? airing.currentEpisode : airing.episode
        }
        return schedules[subjectID]?.currentEpisode(now: now)
    }

    func ensureAniListLoaded(_ subjectIDs: [Int]) async {
        let known = malIDs
        guard !known.isEmpty else { return }
        await AniListClient.shared.ensureLoaded(subjectIDs, malIDs: known)
    }

    func schedule(for subjectID: Int) -> BangumiAirSchedule? {
        schedules[subjectID]
    }

    func ensureLoaded(subjectID: Int, airDate: String) async {
        guard times[subjectID] == nil else { return }

        var seasons = Self.season(of: airDate).map { [$0] } ?? []
        seasons.append(Self.currentSeason())
        for season in Set(seasons.map(\.id)) where !loadedSeasons.contains(season) {
            await loadSeason(id: season)
        }
    }

    func ensureLoaded(entries: [LibraryEntry]) async {
        var needed = Set<String>()
        for entry in entries where times[entry.id] == nil {
            needed.insert(Self.currentSeason().id)
            if let season = Self.season(of: entry.airDate) {
                needed.insert(season.id)
            }
        }
        let pendingSeasons = needed.subtracting(loadedSeasons).sorted()
        guard !pendingSeasons.isEmpty else { return }
        let tasks = pendingSeasons.map { season in
            Task {
                await self.loadSeason(id: season)
            }
        }
        for task in tasks {
            await task.value
        }
    }

    func ensureLoaded(forSeasonOf date: Date) async {
        let target = Self.season(of: date)
        let current = Self.currentSeason()
        let needTarget = !loadedSeasons.contains(target.id)
        let needCurrent = current.id != target.id && !loadedSeasons.contains(current.id)
        guard needTarget || needCurrent else { return }
        if needTarget && needCurrent {
            async let targetLoad: Void = loadSeason(id: target.id)
            async let currentLoad: Void = loadSeason(id: current.id)
            _ = await (targetLoad, currentLoad)
        } else if needTarget {
            await loadSeason(id: target.id)
        } else {
            await loadSeason(id: current.id)
        }
    }

    func cacheDiagnostics() -> (directory: String, fileCount: Int, bytes: Int) {
        let manager = FileManager.default
        let files = (try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey]
        )) ?? []
        var bytes = 0
        for file in files {
            bytes += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return (directory.path, files.count, bytes)
    }

    // MARK: - 季度

    private struct Season: Hashable {
        let year: Int
        let month: Int
        var id: String { String(format: "%04d-%02d", year, month) }
    }

    private static func season(of date: Date) -> Season {
        let components = Calendar(identifier: .gregorian)
            .dateComponents([.year, .month], from: date)
        let year = components.year ?? 2024
        let month = components.month ?? 1
        return Season(year: year, month: ((month - 1) / 3) * 3 + 1)
    }

    private static func season(of airDate: String) -> Season? {
        let parts = airDate.split(separator: "-")
        guard parts.count >= 2,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              (1...12).contains(month)
        else { return nil }
        return Season(year: year, month: ((month - 1) / 3) * 3 + 1)
    }

    private static func currentSeason() -> Season {
        let components = Calendar(identifier: .gregorian)
            .dateComponents([.year, .month], from: Date())
        let year = components.year ?? 2024
        let month = components.month ?? 1
        return Season(year: year, month: ((month - 1) / 3) * 3 + 1)
    }

    private static func remoteURLs(for season: Season) -> [URL] {
        let month = String(format: "%02d", season.month)
        return RulesRepoClient.bangumiMalURLs(relativePath: "data/seasons/\(season.year)/\(month).json")
    }

    private func cacheURL(for season: Season) -> URL {
        directory.appendingPathComponent("\(season.id).json")
    }

    private struct ParsedSeason: Sendable {
        var times: [Int: String]
        var schedules: [Int: BangumiAirSchedule]
        var malIDs: [Int: Int]
    }

    private struct DiskReadOutcome: Sendable {
        var isFresh: Bool
        var staleData: Data?
        var freshParsed: ParsedSeason?
    }

    private nonisolated static func pruneOldCaches(
        in directory: URL,
        keeping current: URL,
        maxAge: TimeInterval
    ) {
        let manager = FileManager.default
        let cutoff = Date().addingTimeInterval(-maxAge)
        let files = (try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for file in files where file.pathExtension == "json" && file != current {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            guard let modified, modified < cutoff else { continue }
            try? manager.removeItem(at: file)
        }
    }

    // MARK: - 加载

    private func loadSeason(id: String) async {
        if let running = inFlight[id] {
            await running.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.fetchSeason(id: id)
        }
        inFlight[id] = task
        await task.value
        inFlight[id] = nil
    }

    private func fetchSeason(id: String) async {
        isLoading = true
        var applied = false
        defer {
            isLoading = false
            if applied { loadedSeasons.insert(id) }
        }

        let components = id.split(separator: "-")
        guard components.count == 2,
              let year = Int(components[0]),
              let month = Int(components[1])
        else { return }
        let season = Season(year: year, month: month)
        let fileURL = cacheURL(for: season)
        let maxAge = Self.maxAge
        let cacheMaxAge = Self.cacheMaxAge
        let cacheDirectory = directory

        let diskOutcome = await Self.readDiskCache(fileURL: fileURL, maxAge: maxAge)

        if diskOutcome.isFresh, let parsed = diskOutcome.freshParsed {
            apply(parsed)
            applied = true
            return
        }

        for remote in Self.remoteURLs(for: season) {
            do {
                let (data, response) = try await session.data(from: remote)
                if let http = response as? HTTPURLResponse {
                    if (200...299).contains(http.statusCode) {
                        let parsed = await Self.parseSeasonPayload(data)
                        apply(parsed)
                        applied = true
                        Task {
                            await Self.writeDiskCache(
                                data: data,
                                fileURL: fileURL,
                                cacheDirectory: cacheDirectory,
                                cacheMaxAge: cacheMaxAge
                            )
                        }
                        return
                    }
                    if http.statusCode != 404 { break }
                }
            } catch {
                break
            }
        }

        if let staleData = diskOutcome.staleData {
            let parsed = await Self.parseSeasonPayload(staleData)
            apply(parsed)
            applied = true
        }
    }

    private func apply(_ parsed: ParsedSeason) {
        for (subjectID, time) in parsed.times {
            times[subjectID] = time
        }
        for (subjectID, schedule) in parsed.schedules {
            schedules[subjectID] = schedule
        }
        for (subjectID, malID) in parsed.malIDs {
            malIDs[subjectID] = malID
        }
    }

    private static let hhmmFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static func timeText(_ date: Date) -> String {
        hhmmFormatter.string(from: date)
    }

    nonisolated private static func readDiskCache(fileURL: URL, maxAge: TimeInterval) async -> DiskReadOutcome {
        guard let data = try? Data(contentsOf: fileURL) else {
            return DiskReadOutcome(isFresh: false, staleData: nil, freshParsed: nil)
        }
        let modified = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
        let isFresh = modified.map { Date().timeIntervalSince($0) < maxAge } ?? false
        if isFresh {
            return DiskReadOutcome(
                isFresh: true,
                staleData: nil,
                freshParsed: await Self.parseSeasonPayload(data)
            )
        }
        return DiskReadOutcome(isFresh: false, staleData: data, freshParsed: nil)
    }

    nonisolated private static func writeDiskCache(
        data: Data,
        fileURL: URL,
        cacheDirectory: URL,
        cacheMaxAge: TimeInterval
    ) async {
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
        Self.pruneOldCaches(in: cacheDirectory, keeping: fileURL, maxAge: cacheMaxAge)
    }

    private nonisolated static func parseSeasonPayload(_ data: Data) async -> ParsedSeason {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["items"] as? [String: Any]
        else { return ParsedSeason(times: [:], schedules: [:], malIDs: [:]) }

        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        let formatters = [withFraction, plain]

        let hhmm = DateFormatter()
        hhmm.locale = Locale(identifier: "en_US_POSIX")
        hhmm.dateFormat = "HH:mm"

        var times: [Int: String] = [:]
        var schedules: [Int: BangumiAirSchedule] = [:]
        var malIDs: [Int: Int] = [:]
        times.reserveCapacity(items.count)
        schedules.reserveCapacity(items.count)
        malIDs.reserveCapacity(items.count)

        for (key, value) in items {
            guard let subjectID = Int(key), let entry = value as? [String: Any] else { continue }
            if let malID = entry["mal_id"] as? Int {
                malIDs[subjectID] = malID
            }
            let beginText = entry["begin"] as? String ?? ""
            let broadcast = entry["broadcast"] as? String ?? ""
            guard beginText.count > 10,
                  let period = parseBroadcastPeriod(broadcast),
                  let begin = parseInstant(beginText, formatters: formatters)
            else { continue }
            schedules[subjectID] = BangumiAirSchedule(first: begin, period: period)
            times[subjectID] = hhmm.string(from: begin)
        }
        return ParsedSeason(times: times, schedules: schedules, malIDs: malIDs)
    }

    private nonisolated static func parseBroadcastPeriod(_ value: String) -> TimeInterval? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("R/") else { return nil }
        let parts = trimmed.split(separator: "/")
        guard parts.count == 3 else { return nil }
        let period = String(parts[2])
        guard period.hasPrefix("P") else { return nil }
        var seconds: TimeInterval = 0
        var digits = ""
        for character in period.dropFirst() {
            if character.isNumber {
                digits.append(character)
            } else if character == "D" {
                seconds += (Double(digits) ?? 0) * 86_400
                digits = ""
            } else if character == "H" {
                seconds += (Double(digits) ?? 0) * 3_600
                digits = ""
            } else if character == "T" {
                digits = ""
            } else {
                return nil
            }
        }
        return seconds > 0 ? seconds : nil
    }

    private nonisolated static func parseInstant(_ text: String, formatters: [ISO8601DateFormatter]) -> Date? {
        for formatter in formatters {
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
}
