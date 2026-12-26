import Foundation
import Observation

enum TimelineSort: String, CaseIterable, Identifiable, Sendable {
    case popularity
    case rating
    case defaultOrder

    var id: String { rawValue }

    var title: String {
        switch self {
        case .popularity: String(localized: "热度优先")
        case .rating: String(localized: "评分优先")
        case .defaultOrder: String(localized: "默认顺序")
        }
    }
}

@MainActor
@Observable
final class TimelineController {
    private enum FilterKeys {
        static let notShowWatched = "kazumi.settings.timelineNotShowWatchedBangumis"
        static let notShowAbandoned = "kazumi.settings.timelineNotShowAbandonedBangumis"
        static let onlyShowWatching = "kazumi.settings.timelineOnlyShowWatchingBangumis"
    }

    private(set) var bangumiCalendar: [[BangumiItem]] = []

    private(set) var baseCalendar: [[BangumiItem]] = []
    private(set) var selectedDate = Date()
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var mergeTask: Task<Void, Never>?
    @ObservationIgnored private var mergeRevision = 0
    private var collectTypes: [Int: CollectType] = [:]
    private(set) var isLoading = false
    private(set) var isTimeOut = false
    var sort: TimelineSort = .defaultOrder
    private(set) var episodeCountsRevision = 0
    @ObservationIgnored private var prewarmTask: Task<Void, Never>?

    private(set) var notShowWatchedBangumis: Bool {
        didSet { defaults.set(notShowWatchedBangumis, forKey: FilterKeys.notShowWatched) }
    }

    private(set) var notShowAbandonedBangumis: Bool {
        didSet { defaults.set(notShowAbandonedBangumis, forKey: FilterKeys.notShowAbandoned) }
    }

    private(set) var onlyShowWatchingBangumis: Bool {
        didSet { defaults.set(onlyShowWatchingBangumis, forKey: FilterKeys.onlyShowWatching) }
    }

    private let defaults = UserDefaults.standard

    @MainActor
    struct Sources {
        var cached: @MainActor (Date) async -> [[BangumiItem]]? = TimelineController.cachedCalendar
        var network: @MainActor (Date) async -> [[BangumiItem]] = TimelineController.networkCalendar
        var airTimes: @MainActor (Date) async -> Void = { await BangumiAirTimeService.shared.ensureLoaded(forSeasonOf: $0) }
        var aniList: @MainActor ([Int]) async -> Void = { await BangumiAirTimeService.shared.ensureAniListLoaded($0) }
        var merge: @MainActor ([[BangumiItem]], [Int: CollectType], Bool) async -> [[BangumiItem]] = { days, types, includeAdditions in
            await TimelineController.mergeCustomEntries(into: days, collectTypes: types, includeManualAdditions: includeAdditions)
        }
    }

    private let sources: Sources

    init(sources: Sources = Sources()) {
        self.sources = sources
        notShowWatchedBangumis = defaults.bool(forKey: FilterKeys.notShowWatched)
        notShowAbandonedBangumis = defaults.bool(forKey: FilterKeys.notShowAbandoned)
        onlyShowWatchingBangumis = defaults.bool(forKey: FilterKeys.onlyShowWatching)
    }

    var counts: [Int] {
        (0..<7).map { index in
            index < bangumiCalendar.count ? bangumiCalendar[index].count : 0
        }
    }

    var activeFilterCount: Int {
        [onlyShowWatchingBangumis, notShowWatchedBangumis, notShowAbandonedBangumis]
            .filter { $0 }
            .count
    }

    var seasonLabel: String {
        let calendar = Calendar(identifier: .gregorian)
        let year = calendar.component(.year, from: selectedDate)
        let month = calendar.component(.month, from: selectedDate)
        return String(year) + String(localized: "年") + AnimeSeason.seasonString(month: month) + String(localized: "季")
    }

    var isCurrentSeason: Bool {
        AnimeSeason.isSameSeason(selectedDate, Date())
    }

    func updateText(for item: BangumiItem) -> String? {
        guard let time = BangumiAirTimeService.shared.airTime(for: item.id) else { return nil }
        return String(localized: "\(String(describing: time)) 更新")
    }

    func currentEpisode(for item: BangumiItem) -> Int? {
        _ = episodeCountsRevision
        let cachedAired = BangumiSubjectCache.shared.memoryEpisodes(for: item.id)
            .flatMap { $0.isEmpty ? nil : $0.airedCount() }
        return Self.resolveCurrentEpisode(
            cachedAired: cachedAired,
            estimate: BangumiAirTimeService.shared.currentEpisode(for: item.id),
            totalEpisodes: item.eps
        )
    }

    nonisolated static func resolveCurrentEpisode(cachedAired: Int?, estimate: Int?, totalEpisodes: Int) -> Int? {
        if let cachedAired {
            return cachedAired > 0 ? cachedAired : nil
        }
        guard let estimate, estimate >= 1 else { return nil }
        return totalEpisodes > 0 ? min(estimate, totalEpisodes) : estimate
    }

    func refreshEpisodeCounts() {
        episodeCountsRevision += 1
        let ids = bangumiCalendar.flatMap { $0.map(\.id) }
        guard !ids.isEmpty, prewarmTask == nil else { return }
        prewarmTask = Task { [weak self] in
            var hydratedAny = false
            for id in ids {
                if await BangumiSubjectCache.shared.hydrateEpisodesAsync(for: id) {
                    hydratedAny = true
                }
            }
            guard let self else { return }
            self.prewarmTask = nil
            if hydratedAny { self.episodeCountsRevision += 1 }
        }
    }

    // MARK: - 显示范围

    func setNotShowWatchedBangumis(_ value: Bool) { notShowWatchedBangumis = value }
    func setNotShowAbandonedBangumis(_ value: Bool) { notShowAbandonedBangumis = value }
    func setOnlyShowWatchingBangumis(_ value: Bool) { onlyShowWatchingBangumis = value }

    func filterCalendar(
        watchingIDs: Set<Int>,
        watchedIDs: Set<Int>,
        droppedIDs: Set<Int>
    ) -> [[BangumiItem]] {
        (0..<7).map { day in
            guard day < bangumiCalendar.count else { return [] }
            return bangumiCalendar[day].filter { item in
                if notShowAbandonedBangumis, droppedIDs.contains(item.id) { return false }
                if notShowWatchedBangumis, watchedIDs.contains(item.id) { return false }
                if onlyShowWatchingBangumis, !watchingIDs.contains(item.id) { return false }
                return true
            }
        }
    }

    func clearFilters() {
        notShowAbandonedBangumis = false
        notShowWatchedBangumis = false
        onlyShowWatchingBangumis = false
    }

    @discardableResult
    func selectSeason(_ date: Date, collectTypes: [Int: CollectType] = [:]) -> Task<Void, Never> {
        loadTask?.cancel()
        mergeTask?.cancel()
        mergeTask = nil
        generation += 1
        if !AnimeSeason.isSameSeason(selectedDate, date) {
            baseCalendar = []
            bangumiCalendar = []
            TimelineWeekdayCache.replace(with: [])
        }
        selectedDate = date
        self.collectTypes = collectTypes
        isLoading = true
        isTimeOut = false
        let task = Task { [generation] in await load(date, generation: generation) }
        loadTask = task
        return task
    }

    func loadSeason(_ date: Date? = nil, collectTypes: [Int: CollectType] = [:]) async {
        await selectSeason(date ?? selectedDate, collectTypes: collectTypes).value
    }

    func loadIfNeeded(collectTypes: [Int: CollectType]) {
        guard !isLoading, bangumiCalendar.allSatisfy(\.isEmpty) else { return }
        selectSeason(selectedDate, collectTypes: collectTypes)
    }

    private func load(_ date: Date, generation: Int) async {
        guard generation == self.generation else { return }
        defer {
            if generation == self.generation {
                isLoading = false
                isTimeOut = bangumiCalendar.allSatisfy(\.isEmpty)
                loadTask = nil
            }
        }
        if bangumiCalendar.allSatisfy(\.isEmpty) {
            let cached = await sources.cached(date)
            guard generation == self.generation else { return }
            if let cached, !cached.allSatisfy(\.isEmpty) {
                baseCalendar = cached
                await rebuildCalendar(for: generation)
            }
        }

        guard generation == self.generation else { return }
        let airTimes = Task { if !Task.isCancelled { await sources.airTimes(date) } }
        defer { airTimes.cancel() }
        let calendar = await sources.network(date)
        guard generation == self.generation else { return }
        if !calendar.allSatisfy(\.isEmpty) || baseCalendar.allSatisfy(\.isEmpty) {
            baseCalendar = calendar
            await rebuildCalendar(for: generation)
        }
        guard generation == self.generation, !bangumiCalendar.allSatisfy(\.isEmpty) else { return }

        await airTimes.value
        guard generation == self.generation else { return }
        await rebuildCalendar(for: generation)
        guard generation == self.generation else { return }
        await sources.aniList(bangumiCalendar.flatMap { $0.map(\.id) })
        guard generation == self.generation else { return }
        await rebuildCalendar(for: generation)
    }

    private static func cachedCalendar(for date: Date) async -> [[BangumiItem]]? {
        if AnimeSeason.isSameSeason(date, Date()) { return await BangumiAPI.cachedCalendar() }
        let days = await TimelineCache.shared.seasonRawDays(start: AnimeSeason.seasonRange(for: date).start)
        return days?.map { day in
            guard case let .array(list) = day else { return [] }
            return list.compactMap { entry in
                guard !entry["subject"].isNull else { return nil }
                return BangumiItem.fromJSON(entry["subject"])
            }
        }
    }

    @discardableResult
    func refreshCustomEntries(collectTypes: [Int: CollectType]) -> Task<Void, Never>? {
        self.collectTypes = collectTypes
        guard !baseCalendar.isEmpty else { return nil }
        return startMerge()
    }

    private func rebuildCalendar(for generation: Int) async {
        guard generation == self.generation else { return }
        _ = startMerge()
        while generation == self.generation, let mergeTask { await mergeTask.value }
    }

    private func startMerge() -> Task<Void, Never> {
        mergeTask?.cancel()
        mergeRevision += 1
        let grouped = groupedBaseCalendar()
        let includeManualAdditions = isCurrentSeason
        let task = Task { [generation, mergeRevision, collectTypes] in
            defer {
                if generation == self.generation && mergeRevision == self.mergeRevision {
                    self.mergeTask = nil
                }
            }
            guard !Task.isCancelled else { return }
            let merged = await sources.merge(grouped, collectTypes, includeManualAdditions)
            guard generation == self.generation, !Task.isCancelled else { return }
            TimelineWeekdayCache.replace(with: grouped)
            bangumiCalendar = applySort(merged)
            isTimeOut = !isLoading && bangumiCalendar.allSatisfy(\.isEmpty)
        }
        mergeTask = task
        return task
    }

    private func groupedBaseCalendar() -> [[BangumiItem]] {
        guard !baseCalendar.isEmpty else { return [] }
        var grouped: [[BangumiItem]] = Array(repeating: [], count: 7)
        for (day, items) in baseCalendar.enumerated() {
            for item in items {
                let column = TimelineColumn.weekday(
                    bangumiWeekday: day + 1,
                    airTimeOf: item.id
                )
                grouped[column - 1].append(item)
            }
        }
        return grouped
    }

    static func mergeCustomEntries(
        into calendar: [[BangumiItem]],
        collectTypes: [Int: CollectType],
        includeManualAdditions: Bool,
        store: BangumiTimelineStore = .shared,
        cachedItem: @MainActor (Int) -> BangumiItem? = { BangumiSubjectCache.shared.item(for: $0) }
    ) async -> [[BangumiItem]] {
        guard !calendar.isEmpty else { return calendar }
        guard !store.entries.isEmpty else { return calendar }

        var items: [Int: BangumiItem] = [:]
        for day in calendar {
            for item in day {
                items[item.id] = item
            }
        }
        let inCalendar = Set(items.keys)

        let weekdays = store.resolveWeekdays(
            inCalendar: inCalendar, collectTypes: collectTypes, includeManualAdditions: includeManualAdditions
        )
        guard !weekdays.isEmpty else { return calendar }

        var missing: [Int] = []
        for bangumiID in weekdays.keys where items[bangumiID] == nil {
            if let cached = cachedItem(bangumiID) {
                items[bangumiID] = cached
            } else {
                missing.append(bangumiID)
            }
        }
        if !missing.isEmpty {
            let batchSize = 6
            var start = 0
            while start < missing.count {
                guard !Task.isCancelled else { return calendar }
                let batch = Array(missing[start..<min(start + batchSize, missing.count)])
                let fetched = await withTaskGroup(
                    of: (Int, BangumiItem?).self,
                    returning: [Int: BangumiItem].self
                ) { group in
                    for bangumiID in batch {
                        group.addTask { (bangumiID, await BangumiAPI.info(id: bangumiID)) }
                    }
                    var collected: [Int: BangumiItem] = [:]
                    for await (bangumiID, item) in group {
                        if let item { collected[bangumiID] = item }
                    }
                    return collected
                }
                for (bangumiID, item) in fetched {
                    items[bangumiID] = item
                }
                start += batchSize
            }
        }

        var merged: [[BangumiItem]] = calendar.map { day in
            day.filter { weekdays[$0.id] == nil }
        }
        while merged.count < 7 { merged.append([]) }
        for (bangumiID, weekday) in weekdays {
            guard let item = items[bangumiID] else { continue }
            let column = BangumiTimelineEntry.normalize(weekday) - 1
            merged[column].append(item)
        }
        return merged
    }

    private static func networkCalendar(for date: Date) async -> [[BangumiItem]] {
        if AnimeSeason.isSameSeason(date, Date()) { return await BangumiAPI.calendar() }
        let range = AnimeSeason.seasonRange(for: date)
        if BangumiAcceleration.usesKazumiCache {
            let mirror = await BangumiAPI.mirrorSeasonCalendar(start: range.start, end: range.end)
            if Task.isCancelled || !mirror.allSatisfy(\.isEmpty) { return mirror }
        }
        return await BangumiAPI.seasonCalendarBySearch(start: range.start, end: range.end)
    }

    func changeSort(_ sort: TimelineSort) {
        self.sort = sort
        bangumiCalendar = applySort(bangumiCalendar)
    }

    private func applySort(_ calendar: [[BangumiItem]]) -> [[BangumiItem]] {
        switch sort {
        case .defaultOrder:
            let service = BangumiAirTimeService.shared
            var resolvedTimes: [Int: String] = [:]
            for day in calendar {
                for item in day where resolvedTimes[item.id] == nil {
                    if let time = service.airTime(for: item.id) {
                        resolvedTimes[item.id] = time
                    }
                }
            }
            return calendar.map { day in
                day.sorted { lhs, rhs in
                    let left = resolvedTimes[lhs.id]
                    let right = resolvedTimes[rhs.id]
                    if left == nil, right == nil { return lhs.id < rhs.id }
                    if left == nil { return false }
                    if right == nil { return true }
                    if left == right { return lhs.id < rhs.id }
                    return (left ?? "") < (right ?? "")
                }
            }
        case .popularity:
            return calendar.map { day in
                day.sorted { lhs, rhs in
                    if lhs.votes == rhs.votes { return lhs.rank < rhs.rank }
                    return lhs.votes > rhs.votes
                }
            }
        case .rating:
            return calendar.map { day in
                day.sorted { lhs, rhs in
                    if lhs.ratingScore == rhs.ratingScore { return lhs.votes > rhs.votes }
                    return lhs.ratingScore > rhs.ratingScore
                }
            }
        }
    }
}
