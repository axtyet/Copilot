import Foundation
import Testing
@testable import Runner

@MainActor
struct PopularHeroCacheTests {
    @Test("轮播十个番的文字条目信息随热门缓存落盘，并保留原时间戳")
    func heroTextInfoCachedAndExpiresWithTrendingRow() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PopularHeroCacheTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let key = PopularRowCache.key("trending", source: PopularRowCache.currentSource)
        let savedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let initialItems = (1...10).map { id in
            PopularPoster(id: id, name: "Anime \(id)", imageURL: "https://example.invalid/\(id).jpg")
        }

        let writerCache = PopularRowCache(directory: directory)
        writerCache.store(initialItems, for: key, savedAt: savedAt)

        let enrichedItems = (1...10).map { id in
            PopularPoster(
                id: id,
                name: "Anime \(id)",
                nameCn: "番剧 \(id)",
                imageURL: "https://example.invalid/\(id).jpg",
                summary: "第 \(id) 部的完整简介文本。",
                airDate: "2026-10-01",
                rating: 8.0 + Double(id) * 0.1,
                totalEpisodes: 12 + id
            )
        }
        writerCache.updateEnrichedItems(enrichedItems, enrichedIDs: Set(1...10), for: key)

        // 保留初始 savedAt：补全回写不冒充一次新拉取。
        #expect(writerCache.savedAt(for: key) == savedAt)

        // 等待后台串行写盘队列清空后，用新的 PopularRowCache / PopularController 模拟冷启动读取。
        await writerCache.waitForPendingWrites()

        let readerCache = PopularRowCache(directory: directory)
        #expect(readerCache.savedAt(for: key) == savedAt)
        #expect(readerCache.enrichedIDs(for: key) == Set(1...10))

        let controller = PopularController(cache: readerCache)
        #expect(controller.paintFromCache())
        #expect(controller.heroItems.count == 10)
        for (index, item) in controller.heroItems.enumerated() {
            let id = index + 1
            #expect(item.id == id)
            #expect(item.nameCn == "番剧 \(id)")
            #expect(item.summary == "第 \(id) 部的完整简介文本。")
            #expect(item.airDate == "2026-10-01")
            #expect(item.totalEpisodes == 12 + id)
        }
    }

    /// 取数计数替身：记录每行被拉了几次，每行可排队返回指定结果（含失败的空清单）。
    @MainActor
    final class FetchStub {
        private(set) var counts: [String: Int] = [:]
        var queuedResults: [String: [[PopularPoster]]] = [:]

        func fetch(_ name: String) async -> [PopularPoster] {
            counts[name, default: 0] += 1
            if var queue = queuedResults[name], !queue.isEmpty {
                let result = queue.removeFirst()
                queuedResults[name] = queue
                return result
            }
            let base = name == "trending" ? 100 : 200
            return (1...10).map { PopularPoster(id: base + $0, name: "\(name) \($0)") }
        }
    }

    /// 同季已拉好的四行缓存：本季新番记当前季身份，排名/收藏在本季键下。
    private func seedFreshCache(in directory: URL) -> PopularRowCache {
        let cache = PopularRowCache(directory: directory)
        let source = PopularRowCache.currentSource
        let seasonTag = PopularRowCache.currentSeasonTag()
        let seasonKey = PopularRowCache.key("season", source: source)
        cache.store(
            (1...10).map { PopularPoster(id: 300 + $0, name: "season \($0)") },
            for: seasonKey,
            seasonIdentity: seasonTag
        )
        for name in ["ranked", "collected"] {
            let key = PopularRowCache.key(name, source: source, extra: seasonTag)
            cache.store((1...10).map { PopularPoster(id: 300 + $0, name: "\(name) \($0)") }, for: key)
        }
        let trendingKey = PopularRowCache.key("trending", source: source)
        cache.store((1...10).map { PopularPoster(id: $0, name: "旧热门 \($0)") }, for: trendingKey)
        return cache
    }

    @Test("热门番组冷启动必拉、同会话不重拉、下拉刷新强制重拉，其余三行同季不拉")
    func trendingFetchesOnColdStartOnly() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PopularTrendingTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let cache = seedFreshCache(in: directory)
        let stub = FetchStub()
        let controller = PopularController(
            cache: cache,
            fetchRow: { name in await stub.fetch(name) },
            fetchHeroDetail: { _, _ in nil },
            timelineSeasonTag: { PopularRowCache.currentSeasonTag() }
        )

        // 先画缓存：热门还是旧清单。
        #expect(controller.paintFromCache())
        #expect(controller.heroItems.first?.id == 1)

        // 冷启动第一次 load：缓存再新也拉热门，其余三行同季已拉过不拉。
        await controller.load()
        #expect(stub.counts["trending"] == 1)
        #expect(stub.counts["season"] == nil)
        #expect(stub.counts["ranked"] == nil)
        #expect(stub.counts["collected"] == nil)
        #expect(controller.heroItems.first?.id == 101)

        // 同一次运行内重复 load 不重拉。
        await controller.load()
        #expect(stub.counts["trending"] == 1)

        // 下拉刷新强制全拉。
        await controller.refresh()
        #expect(stub.counts["trending"] == 2)
        #expect(stub.counts["season"] == 1)
        #expect(stub.counts["ranked"] == 1)
        #expect(stub.counts["collected"] == 1)
    }

    @Test("热门番组拉失败保留旧缓存行，且不记已拉、下次 load 重试")
    func trendingFailureKeepsCacheAndRetries() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PopularTrendingTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let cache = seedFreshCache(in: directory)
        let stub = FetchStub()
        stub.queuedResults["trending"] = [[]]
        let controller = PopularController(
            cache: cache,
            fetchRow: { name in await stub.fetch(name) },
            fetchHeroDetail: { _, _ in nil },
            timelineSeasonTag: { PopularRowCache.currentSeasonTag() }
        )

        #expect(controller.paintFromCache())
        await controller.load()
        #expect(stub.counts["trending"] == 1)
        #expect(controller.heroItems.first?.id == 1)

        await controller.load()
        #expect(stub.counts["trending"] == 2)
        #expect(controller.heroItems.first?.id == 101)
    }

    @Test("拉回清单和已画出的一样就不动界面，只回写缓存；顺序变了才换")
    func sameListDoesNotTouchUI() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PopularSameListTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let cache = seedFreshCache(in: directory)
        let trendingKey = PopularRowCache.key("trending", source: PopularRowCache.currentSource)
        // 热门缓存是已补全版且写入时间很旧：拉回精简版同清单时，
        // 补全信息不能被冲掉，写入时间要更新。
        let oldSavedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let plainItems = (1...10).map { id in
            PopularPoster(id: id, name: "旧热门 \(id)", imageURL: "https://example.invalid/\(id).jpg")
        }
        cache.store(plainItems, for: trendingKey, savedAt: oldSavedAt)
        let enrichedItems = plainItems.map { item in
            var enriched = item
            enriched.nameCn = "番剧 \(item.id)"
            enriched.summary = "简介 \(item.id)"
            enriched.airDate = "2026-10-01"
            enriched.rating = 8.5
            enriched.totalEpisodes = 12
            return enriched
        }
        cache.updateEnrichedItems(enrichedItems, enrichedIDs: Set(1...10), for: trendingKey)

        let stub = FetchStub()
        // 冷启动拉回的精简版与已画出的补全版是同一清单；下拉刷新时顺序反过来。
        stub.queuedResults["trending"] = [plainItems, Array(plainItems.reversed())]
        var detailCalls = 0
        let controller = PopularController(
            cache: cache,
            fetchRow: { name in await stub.fetch(name) },
            fetchHeroDetail: { _, _ in
                detailCalls += 1
                return nil
            },
            timelineSeasonTag: { PopularRowCache.currentSeasonTag() }
        )

        #expect(controller.paintFromCache())
        let rowsBefore = controller.rows
        let heroBefore = controller.heroItems
        await controller.load()
        #expect(stub.counts["trending"] == 1)
        #expect(controller.rows == rowsBefore)
        #expect(controller.heroItems == heroBefore)
        #expect(detailCalls == 0)
        #expect(cache.enrichedIDs(for: trendingKey) == Set(1...10))
        #expect((cache.savedAt(for: trendingKey) ?? .distantPast) > oldSavedAt)

        // 顺序变了就是真变了，界面要换。
        await controller.refresh()
        #expect(controller.heroItems.first?.id == 10)
        #expect(controller.rows != rowsBefore)
    }

    @Test("本季新番跟随时间表季身份：同季不拉、新季度拉、拉失败保留旧行重试")
    func seasonFollowsTimelineIdentity() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PopularSeasonTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let cache = seedFreshCache(in: directory)
        let source = PopularRowCache.currentSource
        let seasonKey = PopularRowCache.key("season", source: source)
        // 缓存里是上一季的清单与季身份。
        cache.store(
            (1...10).map { PopularPoster(id: 400 + $0, name: "旧季 \($0)") },
            for: seasonKey,
            seasonIdentity: "2026-Q3"
        )

        final class TagBox { var tag: String? = "2026-Q4" }
        let tagBox = TagBox()
        let stub = FetchStub()
        func makeController() -> PopularController {
            PopularController(
                cache: cache,
                fetchRow: { name in await stub.fetch(name) },
                fetchHeroDetail: { _, _ in nil },
                timelineSeasonTag: { tagBox.tag }
            )
        }

        // 时间表已进入新季度：先画旧季清单，后台拉新季并记新身份。
        let first = makeController()
        #expect(first.paintFromCache())
        #expect(first.rows.first { $0.id == "season" }?.items.first?.id == 401)
        await first.load()
        #expect(stub.counts["season"] == 1)
        #expect(first.rows.first { $0.id == "season" }?.items.first?.id == 201)
        #expect(cache.seasonIdentity(for: seasonKey) == "2026-Q4")

        // 同一季度冷启动：不重拉。
        let second = makeController()
        #expect(second.paintFromCache())
        await second.load()
        #expect(stub.counts["season"] == 1)

        // 时间表再进新季度、但拉失败：旧行保留，身份不更新，下次 load 重试。
        tagBox.tag = "2027-Q1"
        stub.queuedResults["season"] = [[]]
        let third = makeController()
        #expect(third.paintFromCache())
        await third.load()
        #expect(stub.counts["season"] == 2)
        #expect(third.rows.first { $0.id == "season" }?.items.first?.id == 201)
        #expect(cache.seasonIdentity(for: seasonKey) == "2026-Q4")
        await third.load()
        #expect(stub.counts["season"] == 3)
        #expect(cache.seasonIdentity(for: seasonKey) == "2027-Q1")
    }

    @Test("综合排名跨季才拉：上一季缓存先画，本季键下没有就后台拉；同季收藏榜不拉")
    func rankedFetchesOnlyAcrossSeasons() async throws {
        let source = PopularRowCache.currentSource
        // 模拟刚跨季：综合排名只有上一季键下的缓存，本季键下没有。
        let crossDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PopularRankedTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: crossDirectory) }
        let crossCache = PopularRowCache(directory: crossDirectory)
        let seasonTag = PopularRowCache.currentSeasonTag()
        crossCache.store(
            (1...10).map { PopularPoster(id: 300 + $0, name: "season \($0)") },
            for: PopularRowCache.key("season", source: source),
            seasonIdentity: seasonTag
        )
        crossCache.store(
            (1...10).map { PopularPoster(id: 500 + $0, name: "旧排名 \($0)") },
            for: PopularRowCache.key("ranked", source: source, extra: PopularRowCache.previousSeasonTag())
        )
        crossCache.store(
            (1...10).map { PopularPoster(id: 300 + $0, name: "collected \($0)") },
            for: PopularRowCache.key("collected", source: source, extra: seasonTag)
        )
        crossCache.store(
            (1...10).map { PopularPoster(id: $0, name: "旧热门 \($0)") },
            for: PopularRowCache.key("trending", source: source)
        )

        let stub = FetchStub()
        let controller = PopularController(
            cache: crossCache,
            fetchRow: { name in await stub.fetch(name) },
            fetchHeroDetail: { _, _ in nil },
            timelineSeasonTag: { PopularRowCache.currentSeasonTag() }
        )
        #expect(controller.paintFromCache())
        // 跨季首屏先画上一季排名，不空白。
        #expect(controller.rows.first { $0.id == "ranked" }?.items.first?.id == 501)
        await controller.load()
        #expect(stub.counts["ranked"] == 1)
        #expect(controller.rows.first { $0.id == "ranked" }?.items.first?.id == 201)
        // 同季已拉过的收藏榜、本季新番不拉。
        #expect(stub.counts["collected"] == nil)
        #expect(stub.counts["season"] == nil)
    }

    @Test("换线路或升级换键后，旧来源缓存仍先画首屏")
    func legacySourceCachePaintsFirstScreen() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PopularLegacySourceTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        // 旧版来源标记 mirror 下的热门与本季新番，当前来源键下没有缓存。
        let cache = PopularRowCache(directory: directory)
        cache.store(
            (1...10).map { PopularPoster(id: 700 + $0, name: "旧热门 \($0)") },
            for: PopularRowCache.key("trending", source: "mirror")
        )
        cache.store(
            (1...10).map { PopularPoster(id: 800 + $0, name: "旧本季 \($0)") },
            for: PopularRowCache.key("season", source: "mirror"),
            seasonIdentity: PopularRowCache.currentSeasonTag()
        )

        let controller = PopularController(
            cache: cache,
            fetchRow: { _ in [] },
            fetchHeroDetail: { _, _ in nil },
            timelineSeasonTag: { PopularRowCache.currentSeasonTag() }
        )
        #expect(controller.paintFromCache())
        #expect(controller.heroItems.first?.id == 701)
        #expect(controller.rows.first { $0.id == "season" }?.items.first?.id == 801)
        // 网络拉不到时旧行保留，不整行消失；失败行照报错误。
        await controller.load()
        #expect(controller.failedRowNames.contains("trending"))
        #expect(controller.heroItems.first?.id == 701)
        #expect(controller.rows.first { $0.id == "season" }?.items.first?.id == 801)
    }

    @Test("时间表季身份换算成季度标签口径")
    func timelineSeasonStartTagConversion() {
        // seasonRange 起点是季度首月的前一个月，12 月起点对应下一年 Q1。
        #expect(PopularRowCache.seasonTag(forTimelineSeasonStart: "2026-12-01") == "2027-Q1")
        #expect(PopularRowCache.seasonTag(forTimelineSeasonStart: "2026-03-01") == "2026-Q2")
        #expect(PopularRowCache.seasonTag(forTimelineSeasonStart: "2026-06-01") == "2026-Q3")
        #expect(PopularRowCache.seasonTag(forTimelineSeasonStart: "2026-09-01") == "2026-Q4")
        #expect(PopularRowCache.seasonTag(forTimelineSeasonStart: "junk") == nil)
    }
}
