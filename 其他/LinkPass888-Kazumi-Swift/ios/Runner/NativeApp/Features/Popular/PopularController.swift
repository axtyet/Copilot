import Foundation
import Observation

@MainActor
@Observable
final class PopularController {
    static let rowSize = 10
    static let heroLimit = 10

    private(set) var rows: [PopularRow] = []
    private(set) var shelfSuppressedZoomIDs: [String: Set<Int>] = [:]
    private(set) var isLoading = true
    private(set) var isFailed = false
    private(set) var failedRowNames: Set<String> = []

    var failedRowTitles: [String] {
        specs.filter { failedRowNames.contains($0.name) }.map(\.title)
    }

    private(set) var heroItems: [PopularPoster] = []

    private let cache: PopularRowCache
    private let subjectCache = BangumiSubjectCache.shared
    private var loadTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var trendingFetchedSource: String?
    private let fetchRow: @MainActor (String) async -> [PopularPoster]
    private let fetchHeroDetail: (@MainActor (Int, Bool) async -> BangumiItem?)?
    private let timelineSeasonTag: @MainActor () -> String?

    init(
        cache: PopularRowCache = .shared,
        fetchRow: @escaping @MainActor (String) async -> [PopularPoster] = { name in
            await PopularController.fetchRowFromNetwork(named: name)
        },
        fetchHeroDetail: (@MainActor (Int, Bool) async -> BangumiItem?)? = nil,
        timelineSeasonTag: @escaping @MainActor () -> String? = {
            TimelineCache.shared.storedCurrentSeasonStart().flatMap {
                PopularRowCache.seasonTag(forTimelineSeasonStart: $0)
            }
        }
    ) {
        self.cache = cache
        self.fetchRow = fetchRow
        self.fetchHeroDetail = fetchHeroDetail
        self.timelineSeasonTag = timelineSeasonTag
    }

    private struct RowSpec {
        let name: String
        let title: String
        let list: PopularListSource
    }

    private var specs: [RowSpec] {
        [
            RowSpec(name: "season", title: String(localized: "本季新番"), list: .season),
            RowSpec(name: "trending", title: String(localized: "热门番组"), list: .trending),
            RowSpec(name: "ranked", title: String(localized: "综合排名"), list: .ranked),
            RowSpec(name: "collected", title: String(localized: "收藏榜"), list: .collected),
        ]
    }

    private func cacheKey(for spec: RowSpec, source: String = PopularRowCache.currentSource) -> String {
        let seasonScoped = spec.name == "ranked" || spec.name == "collected"
        return PopularRowCache.key(
            spec.name,
            source: source,
            extra: seasonScoped ? PopularRowCache.currentSeasonTag() : nil
        )
    }

    private func legacySeasonCacheKey(tag: String, source: String) -> String {
        PopularRowCache.key(
            "season",
            source: source,
            extra: tag
        )
    }

    private func cachedItems(for spec: RowSpec) -> [PopularPoster]? {
        for source in PopularRowCache.fallbackSources {
            if let items = cache.items(for: cacheKey(for: spec, source: source)) { return items }
        }
        switch spec.name {
        case "season":
            for source in PopularRowCache.fallbackSources {
                if let items = cache.items(for: legacySeasonCacheKey(
                    tag: PopularRowCache.currentSeasonTag(), source: source
                )) { return items }
                if let items = cache.items(for: legacySeasonCacheKey(
                    tag: PopularRowCache.previousSeasonTag(), source: source
                )) { return items }
            }
            return nil
        case "ranked", "collected":
            for source in PopularRowCache.fallbackSources {
                let previousKey = PopularRowCache.key(
                    spec.name,
                    source: source,
                    extra: PopularRowCache.previousSeasonTag()
                )
                if let items = cache.items(for: previousKey) { return items }
            }
            return nil
        default:
            return nil
        }
    }

    private func cachedEnrichedIDs(for spec: RowSpec) -> Set<Int> {
        for source in PopularRowCache.fallbackSources {
            let ids = cache.enrichedIDs(for: cacheKey(for: spec, source: source))
            if !ids.isEmpty { return ids }
        }
        return []
    }

    private func currentSeasonIdentity() -> String {
        timelineSeasonTag() ?? PopularRowCache.currentSeasonTag()
    }

    private func cachedSeasonIdentity() -> String? {
        guard let seasonSpec = specs.first(where: { $0.name == "season" }) else { return nil }
        for source in PopularRowCache.fallbackSources {
            let key = cacheKey(for: seasonSpec, source: source)
            if cache.items(for: key) != nil {
                return cache.seasonIdentity(for: key)
            }
        }
        for source in PopularRowCache.fallbackSources {
            if cache.items(for: legacySeasonCacheKey(
                tag: PopularRowCache.currentSeasonTag(), source: source
            )) != nil {
                return PopularRowCache.currentSeasonTag()
            }
            if cache.items(for: legacySeasonCacheKey(
                tag: PopularRowCache.previousSeasonTag(), source: source
            )) != nil {
                return PopularRowCache.previousSeasonTag()
            }
        }
        return nil
    }

    @discardableResult
    func paintFromCache() -> Bool {
        guard rows.isEmpty else { return true }
        var painted: [PopularRow] = []
        for spec in specs {
            guard let items = cachedItems(for: spec), !items.isEmpty else { continue }
            if spec.name == "trending" {
                enrichedHeroIDs.formUnion(cachedEnrichedIDs(for: spec))
            }
            painted.append(makeRow(spec, items: items))
        }
        guard !painted.isEmpty else { return false }
        setRows(painted)
        isLoading = false
        return true
    }

    func load() async {
        if let existing = refreshTask ?? loadTask {
            await existing.value
            return
        }
        if rows.isEmpty { isLoading = true }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performLoad(force: false)
        }
        loadTask = task
        await task.value
        loadTask = nil
    }

    func refresh() async {
        if let existing = refreshTask {
            await existing.value
            return
        }
        if let existingLoad = loadTask {
            await existingLoad.value
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performLoad(force: true)
        }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    private func needsFetch(_ spec: RowSpec, source: String, seasonIdentity: String) -> Bool {
        switch spec.name {
        case "trending":
            return trendingFetchedSource != source
        case "season":
            return cachedSeasonIdentity() != seasonIdentity
        default:
            return cache.items(for: cacheKey(for: spec)) == nil
        }
    }

    private func performLoad(force: Bool) async {
        let specs = self.specs
        let source = BangumiAcceleration.routes.timeline.rawValue
        let seasonIdentity = currentSeasonIdentity()
        let stale = force ? specs : specs.filter {
            needsFetch($0, source: source, seasonIdentity: seasonIdentity)
        }
        guard !stale.isEmpty else {
            isLoading = false
            isFailed = rows.isEmpty
            if let trendingSpec = specs.first(where: { $0.name == "trending" }) {
                enrichedHeroIDs.formUnion(cachedEnrichedIDs(for: trendingSpec))
            }
            await enrichAllHeroes(force: false)
            return
        }

        let staleNames = Set(stale.map(\.name))
        let fetchRow = self.fetchRow
        let results = await withTaskGroup(of: (String, [PopularPoster]).self) { group in
            for spec in stale {
                let name = spec.name
                group.addTask {
                    let items = await fetchRow(name)
                    return (name, items)
                }
            }
            var fetched: [String: [PopularPoster]] = [:]
            for await (name, items) in group {
                fetched[name] = items
            }
            return fetched
        }

        var trendingChanged = false
        var updated: [PopularRow] = []
        for spec in specs {
            let key = cacheKey(for: spec)
            let existing = rows.first { $0.id == spec.name }
            let cached = cachedItems(for: spec)
            if staleNames.contains(spec.name) {
                if results[spec.name]?.isEmpty ?? true {
                    failedRowNames.insert(spec.name)
                } else {
                    failedRowNames.remove(spec.name)
                }
            }
            if staleNames.contains(spec.name), let fresh = results[spec.name], !fresh.isEmpty {
                let baseline = existing?.items ?? cached
                let identity = spec.name == "season" ? seasonIdentity : nil
                if let baseline, Self.isSameList(fresh, as: baseline) {
                    cache.store(
                        cache.items(for: key) ?? baseline,
                        for: key,
                        enrichedIDs: cachedEnrichedIDs(for: spec),
                        seasonIdentity: identity
                    )
                    if spec.name == "trending" {
                        trendingFetchedSource = source
                        enrichedHeroIDs.formUnion(cachedEnrichedIDs(for: spec))
                    }
                    updated.append(existing ?? makeRow(spec, items: baseline))
                } else {
                    cache.store(fresh, for: key, seasonIdentity: identity)
                    if spec.name == "trending" {
                        trendingChanged = true
                        trendingFetchedSource = source
                    }
                    updated.append(makeRow(spec, items: fresh))
                }
            } else if let existing {
                if spec.name == "trending" {
                    enrichedHeroIDs.formUnion(cachedEnrichedIDs(for: spec))
                }
                updated.append(existing)
            } else if let cached, !cached.isEmpty {
                if spec.name == "trending" {
                    enrichedHeroIDs.formUnion(cachedEnrichedIDs(for: spec))
                }
                updated.append(makeRow(spec, items: cached))
            }
        }

        if trendingChanged {
            enrichedHeroIDs.removeAll()
        }
        if (!updated.isEmpty || !force), updated != rows {
            setRows(updated)
        }
        isLoading = false
        isFailed = rows.isEmpty

        await enrichAllHeroes(force: force && trendingChanged)
    }

    private static func isSameList(_ fresh: [PopularPoster], as baseline: [PopularPoster]) -> Bool {
        guard fresh.count == baseline.count else { return false }
        return zip(fresh, baseline).allSatisfy { new, old in
            var merged = new
            if merged.nameCn.isEmpty { merged.nameCn = old.nameCn }
            if merged.imageURL.isEmpty { merged.imageURL = old.imageURL }
            if merged.summary.isEmpty { merged.summary = old.summary }
            if merged.airDate.isEmpty { merged.airDate = old.airDate }
            if merged.rating == 0 { merged.rating = old.rating }
            if merged.totalEpisodes == 0 { merged.totalEpisodes = old.totalEpisodes }
            return merged == old
        }
    }

    private func setRows(_ newRows: [PopularRow]) {
        rows = newRows
        shelfSuppressedZoomIDs = Self.computeShelfSuppressedZoomIDs(for: newRows)
    }

    private static func computeShelfSuppressedZoomIDs(for rows: [PopularRow]) -> [String: Set<Int>] {
        var seen = Set<Int>()
        var result: [String: Set<Int>] = [:]
        for row in rows {
            var suppressed = Set<Int>()
            for poster in row.items {
                if !seen.insert(poster.id).inserted {
                    suppressed.insert(poster.id)
                }
            }
            result[row.id] = suppressed
        }
        return result
    }

    private func makeRow(_ spec: RowSpec, items: [PopularPoster]) -> PopularRow {
        guard spec.name == "trending" else {
            return PopularRow(id: spec.name, title: spec.title, items: items, list: spec.list)
        }
        setHeroItems(Array(items.prefix(Self.heroLimit)))
        return PopularRow(
            id: spec.name,
            title: spec.title,
            items: Array(items.prefix(Self.rowSize)),
            list: spec.list
        )
    }

    private func setHeroItems(_ items: [PopularPoster]) {
        let known = Dictionary(heroItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        heroItems = items.map { fresh in
            guard let old = known[fresh.id] else { return fresh }
            var merged = fresh
            if merged.totalEpisodes == 0 { merged.totalEpisodes = old.totalEpisodes }
            if merged.summary.isEmpty { merged.summary = old.summary }
            if merged.airDate.isEmpty { merged.airDate = old.airDate }
            if merged.rating == 0 { merged.rating = old.rating }
            if merged.imageURL.isEmpty { merged.imageURL = old.imageURL }
            return merged
        }
    }

    // MARK: - 焦点区简介

    private var enrichedHeroIDs: Set<Int> = []

    func enrichHero(_ id: Int, force: Bool = false) async {
        guard force || !enrichedHeroIDs.contains(id) else { return }

        let detail: BangumiItem?
        if let fetchHeroDetail {
            detail = await fetchHeroDetail(id, force)
        } else if !force, let cached = await subjectCache.cachedItemAsync(for: id), !cached.summary.isEmpty {
            detail = cached
        } else {
            detail = await BangumiAPI.info(id: id)
        }
        guard let detail else { return }
        enrichedHeroIDs.insert(id)
        applyHeroDetail(detail)
    }

    private func enrichAllHeroes(force: Bool = false) async {
        let ids = heroItems.map(\.id).filter { force || !enrichedHeroIDs.contains($0) }
        guard !ids.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            for id in ids {
                group.addTask {
                    await self.enrichHero(id, force: force)
                }
            }
        }
        persistEnrichedHeroes()
    }

    private func persistEnrichedHeroes() {
        guard let trendingSpec = specs.first(where: { $0.name == "trending" }), !heroItems.isEmpty else { return }
        let heroIDs = Set(heroItems.map(\.id)).intersection(enrichedHeroIDs)
        guard !heroIDs.isEmpty else { return }
        let key = cacheKey(for: trendingSpec)
        cache.updateEnrichedItems(heroItems, enrichedIDs: heroIDs, for: key)
    }

    private func applyHeroDetail(_ item: BangumiItem) {
        guard let itemIndex = heroItems.firstIndex(where: { $0.id == item.id }) else { return }
        let old = heroItems[itemIndex]
        var enriched = PopularPoster(item)
        if !old.imageURL.isEmpty {
            enriched.imageURL = old.imageURL
        }
        guard enriched != old else { return }
        heroItems[itemIndex] = enriched
    }

    // MARK: - 取数（不碰 UI 状态，方便并行）

    static func fetchRowFromNetwork(named name: String) async -> [PopularPoster] {
        switch name {
        case "trending": return await fetchTrending()
        case "season": return await fetchSeason()
        case "ranked": return await fetchRanked()
        case "collected": return await fetchCollected()
        default: return []
        }
    }

    private static func fetchTrending() async -> [PopularPoster] {
        let limit = max(rowSize, heroLimit)
        let items = BangumiAcceleration.usesKazumiCache
            ? await BangumiAPI.mirrorPopular(limit: limit, offset: 0)
            : await BangumiAPI.trends(limit: limit, offset: 0)
        return (items ?? []).map(PopularPoster.init)
    }

    private static func fetchSeason() async -> [PopularPoster] {
        let range = AnimeSeason.seasonRange(for: Date())
        let groups = BangumiAcceleration.usesKazumiCache
            ? await BangumiAPI.mirrorSeasonCalendar(start: range.start, end: range.end)
            : await BangumiAPI.seasonCalendarBySearch(start: range.start, end: range.end)
        let flat = groups.flatMap { $0 }
        return flat.prefix(rowSize).map(PopularPoster.init)
    }

    private static func fetchRanked() async -> [PopularPoster] {
        let items = await BangumiAPI.ranked(limit: rowSize, offset: 0)
        return (items ?? []).map(PopularPoster.init)
    }

    private static func fetchCollected() async -> [PopularPoster] {
        let items = await BangumiAPI.collected(limit: rowSize, offset: 0)
        return (items ?? []).map(PopularPoster.init)
    }
}
