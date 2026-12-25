//
//  PopularController.swift
//  Kazumi
//
//  推荐页（竖版焦点区 + 横向货架）的数据装配。
//
//  四行固定（Ato 2739 / 2820）：本季新番 / 热门番组 / 综合排名 / 收藏榜，每行 10 条
//  （LP 2740：一个分组十条差不多，滑不到的点「更多」）。
//  焦点区吃热门番组那行的前 10 条，不单独发请求；热门番组货架也完整显示这 10 条。
//
//  取数口径（LP 2733 / Ato 2734 / LP 2827，四行 2026-12-11
//  先后改掉天数过期）：
//  * 进页面先把缓存画出来，再后台刷新，冷启动不空页等网；
//  * 热门番组和原版一样不按天数过期：每次冷启动后台拉一次最新清单，
//    同一次运行内不重复拉（镜像来源切换后重拉）；落盘缓存只作首屏先画
//    与离线/拉失败兜底；
//  * 本季新番跟随时间表的季度：时间表进入新季度才重新拉，同一季度内
//    不按天数过期、不每次冷启动重拉；
//  * 综合排名、收藏榜同样跟随季度：同一季度拉一次就一直用，
//    跨到新季度（缓存键季度标签变化）才重新拉，不按天数过期；
//  * 后台拉回的清单和已画出的一样（顺序与展示字段都同）就不动界面，
//    只回写缓存时间/季身份；
//  * 轮播十个番补全后的文字条目信息随热门番组缓存一并落盘，
//    热门清单真变了才清补全状态重新补；
//  * 支持下拉刷新强制重新拉取所有行。
//

import Foundation
import Observation

@MainActor
@Observable
final class PopularController {
    /// 每行条数。LP 定的「一个分组十条」。
    static let rowSize = 10
    /// 焦点区最多几张。
    static let heroLimit = 10

    private(set) var rows: [PopularRow] = []
    /// 每行货架需要抑制缩放源的重复番剧 ID 缓存（避免在视图 body 中逐帧重算）。
    private(set) var shelfSuppressedZoomIDs: [String: Set<Int>] = [:]
    /// 首屏还在等第一批数据（缓存和网络都还没结果）。
    private(set) var isLoading = true
    /// 四行全空且网络也失败。
    private(set) var isFailed = false
    /// 本轮拉取失败的行（键名）。有缓存先画着也照报：当前镜像不通
    /// 要让用户知道，去换镜像或检查网络，而不是悄悄回退另一条路。
    private(set) var failedRowNames: Set<String> = []

    /// 失败行的标题，按行序拼好给错误横幅用。
    var failedRowTitles: [String] {
        specs.filter { failedRowNames.contains($0.name) }.map(\.title)
    }

    /// 焦点区那几张：热门番组的前 10 条。
    ///
    /// 单独存一份供轮播字段补全使用；热门番组货架不剔除这些条目，仍完整显示这 10 条。
    private(set) var heroItems: [PopularPoster] = []

    private let cache: PopularRowCache
    /// 详情缓存（焦点区补简介复用这份，不另开一套）。
    private let subjectCache = BangumiSubjectCache.shared
    /// `load()` 在途去重任务，避免多处 `onAppear` / 重试并发拉取。
    private var loadTask: Task<Void, Never>?
    /// 下拉刷新在途去重任务。
    private var refreshTask: Task<Void, Never>?
    /// 本次运行内热门番组已经成功拉过的镜像来源；nil 表示还没拉过。
    ///
    /// 热门行和原版一样没有天数 TTL：冷启动第一次 load 必拉，
    /// 拉成功后同会话不再重拉；切了镜像来源（标记与当前来源对不上）
    /// 或下拉刷新才再拉。拉失败不记标记，下次 load 还能重试。
    private var trendingFetchedSource: String?
    /// 拉一行的取数口（测试注入计数用，生产走网络）。
    private let fetchRow: @MainActor (String) async -> [PopularPoster]
    /// 焦点区补全的详情取数口（测试注入用，nil 表示走详情缓存 + 接口）。
    private let fetchHeroDetail: (@MainActor (Int, Bool) async -> BangumiItem?)?
    /// 时间表当前季身份的取数口（季度标签口径，测试注入用）。
    ///
    /// 生产读 `TimelineCache` 存的当季身份（时间表上次成功拉到哪一季），
    /// 不发请求；时间表从没拉过返回 nil，调用方退回日历季度标签。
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

    /// 四行的定义：键名、标题。四行都不按天数过期，没有 TTL 字段：
    /// 热门冷启动必拉，其余三行跟随季度（见 `needsFetch`）。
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

    /// 某一行的缓存键（带镜像来源）。
    ///
    /// 综合排名、收藏榜带日历季度标签（LP 2983）：跨季键就变了，
    /// 新键下没缓存，自然重取一次，同一季度内拉一次就一直用。
    /// 本季新番键固定不变，季身份记在 payload 里（跟随时间表，见
    /// `currentSeasonIdentity`），旧季清单还能先画、离线还能看。
    /// 热门番组不带——它冷启动必拉，不靠换季失效。
    private func cacheKey(for spec: RowSpec, source: String = PopularRowCache.currentSource) -> String {
        let seasonScoped = spec.name == "ranked" || spec.name == "collected"
        return PopularRowCache.key(
            spec.name,
            source: source,
            extra: seasonScoped ? PopularRowCache.currentSeasonTag() : nil
        )
    }

    /// 旧版本本季新番的缓存键（键里带日历季度标签）。
    ///
    /// 新口径键固定、季身份记 payload；升级后第一次读不到新键时退回旧键
    /// 先画首屏，旧键的季度标签就是那份清单的季身份。
    private func legacySeasonCacheKey(tag: String, source: String) -> String {
        PopularRowCache.key(
            "season",
            source: source,
            extra: tag
        )
    }

    /// 某一行能先画出来的缓存清单：当前来源没有就依次退回其他线路组合
    /// 与旧版来源标记（换镜像、升级换键格式都不能让整行消失，新清单
    /// 拉回来之前旧的那份照画）；本季新番再退回旧键，综合排名/收藏榜
    /// 跨季后退回上一季的键。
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

    /// 热门行已补全的轮播条目 ID，同样跨来源兜底读。
    private func cachedEnrichedIDs(for spec: RowSpec) -> Set<Int> {
        for source in PopularRowCache.fallbackSources {
            let ids = cache.enrichedIDs(for: cacheKey(for: spec, source: source))
            if !ids.isEmpty { return ids }
        }
        return []
    }

    /// 本季新番应该跟随的季身份：时间表存的当季身份优先，
    /// 时间表从没成功拉过就退回日历季度标签，不因此每次冷启动都拉。
    private func currentSeasonIdentity() -> String {
        timelineSeasonTag() ?? PopularRowCache.currentSeasonTag()
    }

    /// 本季新番缓存里记的季身份；旧键那份的身份就是键里的日历季度标签。
    private func cachedSeasonIdentity() -> String? {
        guard let seasonSpec = specs.first(where: { $0.name == "season" }) else { return nil }
        for source in PopularRowCache.fallbackSources {
            let key = cacheKey(for: seasonSpec, source: source)
            if cache.items(for: key) != nil {
                // 新键下有清单就以它记的身份为准，没记身份按对不上处理、重拉一次。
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

    /// 用缓存把页面先画出来。返回是否画到了东西。
    @discardableResult
    func paintFromCache() -> Bool {
        // 已有数据时不重读磁盘、不覆写 rows，避免从详情页返回触发整页与所有缩放源全量重排。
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

    /// 刷新：在途去重。热门行冷启动必拉一次（同会话拉过不再拉），
    /// 其余三行仅在跨季（本季新番看时间表季身份，排名/收藏看缓存键
    /// 季度标签）时拉，同季保持原样。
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

    /// 下拉刷新：不管冷启动/季度口径，强制重新拉取所有行；
    /// 拉回与已画出的一样仍不动界面，热门清单真变了才重补轮播详情。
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

    /// 这一行本轮要不要拉（下拉刷新 force 时不走这里，四行全拉）。
    private func needsFetch(_ spec: RowSpec, source: String, seasonIdentity: String) -> Bool {
        switch spec.name {
        case "trending":
            // 热门行无天数过期：本次运行还没成功拉过（或镜像来源切了）就要拉。
            return trendingFetchedSource != source
        case "season":
            // 本季新番跟随时间表：缓存记的季身份和时间表当前季身份对不上
            // （时间表进入新季度，或还没拉过）才拉，同季一直用缓存。
            return cachedSeasonIdentity() != seasonIdentity
        default:
            // 综合排名、收藏榜：缓存键带日历季度标签，本季键下有缓存就一直用，
            // 跨季键变了、读不到才拉。
            return cache.items(for: cacheKey(for: spec)) == nil
        }
    }

    private func performLoad(force: Bool) async {
        let specs = self.specs
        // 热门行只跟时间表与榜单线路有关：换搜索线路不该让它重拉。
        let source = BangumiAcceleration.routes.timeline.rawValue
        let seasonIdentity = currentSeasonIdentity()
        let stale = force ? specs : specs.filter {
            needsFetch($0, source: source, seasonIdentity: seasonIdentity)
        }
        guard !stale.isEmpty else {
            isLoading = false
            isFailed = rows.isEmpty
            // 没有要拉的行时先还原已缓存在本地的补全状态，再补一次缺失项。
            if let trendingSpec = specs.first(where: { $0.name == "trending" }) {
                enrichedHeroIDs.formUnion(cachedEnrichedIDs(for: trendingSpec))
            }
            await enrichAllHeroes(force: false)
            return
        }

        // 仅并行拉取要拉的行（冷启动的热门行、跨季的其余行，或下拉刷新时的全部行）。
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
                // 拉了但没拉回来：记失败行报错误（缓存照画，不自动回退）。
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
                    // 拉回的和已画出的一样：界面不动（行、焦点区、补全状态
                    // 原样保留），只回写缓存——写入时间、季身份照更新，
                    // 已补全的条目信息不被精简版新清单冲掉。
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
                // 本轮不用拉或拉失败：已画出的行原样保留，别重排、别弄没。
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
        // 四行都没变就不换 rows，整页不重排。
        if (!updated.isEmpty || !force), updated != rows {
            setRows(updated)
        }
        isLoading = false
        isFailed = rows.isEmpty

        // 焦点区补简介（Ato 2761 破例）：补全后回写进热门番组缓存；
        // 热门清单真变了才清补全状态按新清单重新补，一样就不动。
        await enrichAllHeroes(force: force && trendingChanged)
    }

    /// 后台拉回的清单和已画出的是否算「一样」：条数、顺序、展示字段都同。
    ///
    /// 只比 ID 集合不够（顺序变了界面就该变），但也不能逐字段硬比：
    /// 缓存里那份可能已经补全过简介/话数，新拉回的是精简版，硬比永远
    /// 不一样。口径是把新清单缺的字段用旧的补齐后再比——补齐后全等，
    /// 说明换上去画出来和现在一模一样，不用动；新清单任何展示字段
    /// 真变了（顺序、名字、封面、评分……）都会比出不一样。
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

    /// 为每行货架计算需要抑制缩放源的重复番剧 ID（只保留首次出现的那张，避免同 Namespace 冲突）。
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

    /// 把一组条目装成一行。
    ///
    /// 热门番组那行和焦点区展示同一批条目：焦点区取前 10 条，货架也直接取前 10 条，不做剔除。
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

    /// 换焦点区那一批时，把已经补到的字段留下来（LP 6741）。
    ///
    /// 从详情页返回会先拿缓存重画一遍，缓存里是趋势榜那批精简条目（无简介、无话数），
    /// 直接换上去，刚补好的集数就没了——「有 → 进详情 → 返回 → 没」就是这么来的。
    /// 同一张海报以新到的为准，新到的缺什么就用旧的补什么。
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

    /// 已经从详情缓存里读过的条目，不重复读。
    private var enrichedHeroIDs: Set<Int> = []

    /// 给焦点区的某一张补上简介、年份、话数。
    ///
    /// 趋势榜给的是精简条目（无简介、无日期、无话数），完整信息只在详情接口里。
    /// 顺序是：热门缓存已存 → 详情缓存 → 没有才发一次请求。命中缓存时冷启动零额外请求。
    func enrichHero(_ id: Int, force: Bool = false) async {
        guard force || !enrichedHeroIDs.contains(id) else { return }

        let detail: BangumiItem?
        if let fetchHeroDetail {
            detail = await fetchHeroDetail(id, force)
        } else if !force, let cached = await subjectCache.cachedItemAsync(for: id), !cached.summary.isEmpty {
            // 缓存里有就直接用（详情页那份，24 小时有效，后台读盘不阻塞主线程）。
            detail = cached
        } else {
            detail = await BangumiAPI.info(id: id)
        }
        // 请求失败不记账：这一轮没拿到，下次进页面还能再试（LP 6737）。
        // 记在成功之后，而不是发请求之前——之前记在前面，一次失败就整场都不再补了。
        guard let detail else { return }
        enrichedHeroIDs.insert(id)
        applyHeroDetail(detail)
    }

    /// 焦点区轮播里的每一张并发补一次，不是只补第一张（LP 6737 / Ato 6738）：
    /// 轮播会自己往后翻，翻到没补过的那几张，集数就是空的——「有时有有时没有」就是这么来的。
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

    /// 把补全后的十部轮播番剧文字条目信息回写进热门缓存，保持原有写入时间。
    private func persistEnrichedHeroes() {
        guard let trendingSpec = specs.first(where: { $0.name == "trending" }), !heroItems.isEmpty else { return }
        let heroIDs = Set(heroItems.map(\.id)).intersection(enrichedHeroIDs)
        guard !heroIDs.isEmpty else { return }
        let key = cacheKey(for: trendingSpec)
        cache.updateEnrichedItems(heroItems, enrichedIDs: heroIDs, for: key)
    }

    /// 把详情里的完整信息换回焦点区那一张，其他字段（封面地址）保持不动。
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
        // 焦点区和货架都想展示同样的 10 条，只按两者中较大的条数拉一次。
        // 只走选的那条路，拉不到就报错误让用户换镜像/查网络，不自动回退。
        let limit = max(rowSize, heroLimit)
        let items = BangumiAcceleration.usesKazumiCache
            ? await BangumiAPI.mirrorPopular(limit: limit, offset: 0)
            : await BangumiAPI.trends(limit: limit, offset: 0)
        return (items ?? []).map(PopularPoster.init)
    }

    private static func fetchSeason() async -> [PopularPoster] {
        let range = AnimeSeason.seasonRange(for: Date())
        // 季度缓存只有 api.kazumi.fyi 有；时间表与榜单选直连时用搜索拼整季。
        // 同样不自动回退，拉不到报错误。
        let groups = BangumiAcceleration.usesKazumiCache
            ? await BangumiAPI.mirrorSeasonCalendar(start: range.start, end: range.end)
            : await BangumiAPI.seasonCalendarBySearch(start: range.start, end: range.end)
        // 接口按周一到周日分 7 组，铺一行就按星期顺序平铺。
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
