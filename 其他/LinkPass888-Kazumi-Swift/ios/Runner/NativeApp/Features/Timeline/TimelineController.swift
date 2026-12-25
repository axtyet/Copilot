//
//  TimelineController.swift
//  Kazumi
//
//  1:1 翻译 lib/pages/timeline/timeline_controller.dart 的核心路径：
//  * 当前季度走 getCalendar（7 天分组，下标 0 = 周一）；
//  * 历史季度走官方搜索接口（getCalendarBySearch），失败则退回镜像季度表；
//  * 支持按热度 / 评分 / 默认顺序排序。
//

import Foundation
import Observation

/// 与 Dart 的 TimelineSort 一致（默认「默认顺序」，与 timeline_options.dart 的文案一致）。
enum TimelineSort: String, CaseIterable, Identifiable, Sendable {
    case popularity
    case rating
    case defaultOrder

    var id: String { rawValue }

    /// 对应 timeline_options.dart 的 `_TimelineSortLabel`。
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
    /// 与 Flutter 版同名同义的三个「显示范围」开关，默认全部关闭。
    /// 键名沿用 SettingsKeys.timelineNotShowWatchedBangumis 等，备份文件可以互通。
    private enum FilterKeys {
        static let notShowWatched = "kazumi.settings.timelineNotShowWatchedBangumis"
        static let notShowAbandoned = "kazumi.settings.timelineNotShowAbandonedBangumis"
        static let onlyShowWatching = "kazumi.settings.timelineOnlyShowWatchingBangumis"
    }

    /// 7 天的番剧，下标 0 为周一。
    private(set) var bangumiCalendar: [[BangumiItem]] = []

    /// 接口返回的原始日历（未经用户自定义条目合并）。
    /// 每次合并都从它重新开始，改掉星期的番才能从原来那一天挪走。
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
    /// 集数胶囊的重算信号：从详情页返回、或磁盘预热完成时递增，
    /// 卡片在 body 里读它（经 currentEpisode），变了就重画拿到新值。
    private(set) var episodeCountsRevision = 0
    @ObservationIgnored private var prewarmTask: Task<Void, Never>?

    /// 隐藏看过的番剧（对应 notShowWatchedBangumis）。
    private(set) var notShowWatchedBangumis: Bool {
        didSet { defaults.set(notShowWatchedBangumis, forKey: FilterKeys.notShowWatched) }
    }

    /// 隐藏抛弃的番剧（对应 notShowAbandonedBangumis）。
    private(set) var notShowAbandonedBangumis: Bool {
        didSet { defaults.set(notShowAbandonedBangumis, forKey: FilterKeys.notShowAbandoned) }
    }

    /// 只看正在追的番剧（对应 onlyShowWatchingBangumis）。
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

    /// 供星期选择器使用的每日数量（过滤前）。
    var counts: [Int] {
        (0..<7).map { index in
            index < bangumiCalendar.count ? bangumiCalendar[index].count : 0
        }
    }

    /// 当前生效的筛选条数（右上角按钮上的角标）。
    var activeFilterCount: Int {
        [onlyShowWatchingBangumis, notShowWatchedBangumis, notShowAbandonedBangumis]
            .filter { $0 }
            .count
    }

    var seasonLabel: String {
        let calendar = Calendar(identifier: .gregorian)
        let year = calendar.component(.year, from: selectedDate)
        let month = calendar.component(.month, from: selectedDate)
        // 年份显式转字符串再拼接：整数插值可能被按千分位渲染成「2,026」。
        // 结果固定为「2026年秋季」，不加分隔符。
        return String(year) + String(localized: "年") + AnimeSeason.seasonString(month: month) + String(localized: "季")
    }

    var isCurrentSeason: Bool {
        AnimeSeason.isSameSeason(selectedDate, Date())
    }

    /// 卡片底部的时间胶囊：`HH:mm 更新`（对应 bangumi_timeline_card.dart 的
    /// `formatUpdateTime(updateEpoch) + ' 更新'`）。没有可靠时刻时不显示。
    func updateText(for item: BangumiItem) -> String? {
        guard let time = BangumiAirTimeService.shared.airTime(for: item.id) else { return nil }
        return String(localized: "\(String(describing: time)) 更新")
    }

    /// 卡片底部的集数胶囊：已经播出到第几集（1-based）。
    ///
    /// 口径与详情页「已更新/总集数」统一：内存缓存里有这部番的集数列表时
    /// （点进过详情、或磁盘预热过），按共享的 airedCount 数播期已过的条数，
    /// 和里面显示的必然一致。没有缓存集数时才退回放送时刻推算
    /// （AniList / bangumi-mal 季度表），推算值按总集数封顶——延期、停播时
    /// 推算仍可能与详情差一集，那是没进过详情时的已知误差，不为它逐卡发请求。
    /// 只读内存、不读盘，滚动时逐卡调用也不卡。尚未开播返回 nil，不显示胶囊。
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

    /// 集数胶囊的纯口径：缓存集数优先；推算封顶到总集数（eps 为 0 表示未知，不封顶），
    /// 小于 1 视为尚未开播不显示。
    nonisolated static func resolveCurrentEpisode(cachedAired: Int?, estimate: Int?, totalEpisodes: Int) -> Int? {
        if let cachedAired {
            return cachedAired > 0 ? cachedAired : nil
        }
        guard let estimate, estimate >= 1 else { return nil }
        return totalEpisodes > 0 ? min(estimate, totalEpisodes) : estimate
    }

    /// 页面重新出现时调用（从详情返回也算）：详情页刚拉过的集数已写回缓存内存，
    /// 递增信号让卡片重算；同时把当前列表里番剧的磁盘集数缓存异步预热进内存，
    /// 冷启动后没点进详情的番也能用集数列表口径，而不是推算。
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

    /// 对应 filterCalendar(watchingIds)：按三个开关过滤每一天。
    /// 收藏类型由调用方（LibraryStore）提供，控制器本身不依赖持久化的追番表。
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

    /// 对应 clearFilters。
    func clearFilters() {
        notShowAbandonedBangumis = false
        notShowWatchedBangumis = false
        onlyShowWatchingBangumis = false
    }

    /// 菜单回调内同步登记；即使同一个日期被连续选中，每次也有自己的代次。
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

    /// 下拉刷新等异步调用方仍等这一轮完成；菜单则在事件发生时同步登记选择。
    func loadSeason(_ date: Date? = nil, collectTypes: [Int: CollectType] = [:]) async {
        // 无指定季度的刷新与菜单在同一个主线程事件里取值、登记，不携带旧页面的日期。
        await selectSeason(date ?? selectedDate, collectTypes: collectTypes).value
    }

    /// 重新出现时只补一份缺失的数据，不重新选择「当季」。七个空桶也算没有数据。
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
        // 季度表与网络日历并行；既不挡住铺屏，也不让慢时刻请求挡住空数据重试。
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

    /// 手动改星期、缓存、网络、补时刻都经过同一个发布点。新合并取代旧合并，
    /// 即使两者属于同一次选季，迟到的详情请求也不能把旧分组写回去。
    @discardableResult
    func refreshCustomEntries(collectTypes: [Int: CollectType]) -> Task<Void, Never>? {
        self.collectTypes = collectTypes
        guard !baseCalendar.isEmpty else { return nil }
        return startMerge()
    }

    private func rebuildCalendar(for generation: Int) async {
        guard generation == self.generation else { return }
        _ = startMerge()
        // 合并过程中详情页可能又改了星期；下一阶段要用最新合并后的 ID。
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

    /// bangumi 日历按放进时间表的**列**重新分一次桶（0 = 星期一）。
    ///
    /// 分组仍以 bangumi 的星期为准，只在一种情况下换列：更新时刻在凌晨
    /// 0–5 点时，bangumi 记的是前一天的节目日（日曜 24:00 / 25:05），本地
    /// 时钟却已经是第二天，放进第二天才和卡片上的 HH:mm 对得上。规则见
    /// `TimelineColumn.weekday`，与 main 的 `_groupedBaseCalendar` 一致。
    ///
    /// 接口返回空（超时 / 无数据）时保持空表：调用方用 isEmpty 判断是否
    /// 显示「加载失败」，补成 7 个空列表会把它误判成「这周没有番」。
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

    /// 把用户设置过的条目并进日历（对应 _applyCustomTimelineEntries）。
    ///
    /// 星期只看两处：bangumi 日历的分组，以及用户点选过的放送星期。
    /// 哪一条算「用户选的」由 `BangumiTimelineStore.resolveWeekdays` 决定。
    static func mergeCustomEntries(
        into calendar: [[BangumiItem]],
        collectTypes: [Int: CollectType],
        includeManualAdditions: Bool,
        store: BangumiTimelineStore = .shared,
        cachedItem: @MainActor (Int) -> BangumiItem? = { BangumiSubjectCache.shared.item(for: $0) }
    ) async -> [[BangumiItem]] {
        guard !calendar.isEmpty else { return calendar }
        guard !store.entries.isEmpty else { return calendar }

        // 日历里已有的番：手动改星期时不用去收藏里找副本。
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

        // 手动添加的条目：日历里没有的番要单独拉一次详情，拉不到的跳过。
        //
        // 两处改动（冷启动首屏）：先用本地条目缓存——详情页看过一次就有，够铺卡片；
        // 剩下的才发请求，且分批并发。原来是「一条接一条地 await」，手动加了十几部番
        // 就是十几轮串行往返，首屏能生生慢十几秒。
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

    /// 对应 _getSchedulesBySeason：每页 20 条、最多 4 页并发拉取，按放送星期分列并落盘缓存。
    private static func networkCalendar(for date: Date) async -> [[BangumiItem]] {
        if AnimeSeason.isSameSeason(date, Date()) { return await BangumiAPI.calendar() }
        let range = AnimeSeason.seasonRange(for: date)
        if BangumiAcceleration.usesKazumiCache {
            let mirror = await BangumiAPI.mirrorSeasonCalendar(start: range.start, end: range.end)
            if Task.isCancelled || !mirror.allSatisfy(\.isEmpty) { return mirror }
        }
        return await BangumiAPI.seasonCalendarBySearch(start: range.start, end: range.end)
    }

    /// 对应 changeSort。
    func changeSort(_ sort: TimelineSort) {
        self.sort = sort
        bangumiCalendar = applySort(bangumiCalendar)
    }

    private func applySort(_ calendar: [[BangumiItem]]) -> [[BangumiItem]] {
        switch sort {
        case .defaultOrder:
            // 与卡片底部「HH:mm 更新」完全同源（优先 AniList 实测时刻，再退回季度表）：
            // 同一列内按当天时刻从早到晚，无时刻的排最后，同序回退 id。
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
