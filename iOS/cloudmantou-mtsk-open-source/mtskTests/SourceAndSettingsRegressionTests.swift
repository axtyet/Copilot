import Foundation
import XCTest
@testable import mtsk

final class SourceAndSettingsRegressionTests: XCTestCase {
    func testSettingsSearchIncludesNestedControlsAndAliases() {
        XCTAssertTrue(SettingsSearch("行距").contains(.text))
        XCTAssertTrue(SettingsSearch("选字").contains(.gestures))
        XCTAssertTrue(SettingsSearch("漫画 滚动条").contains(.comic))
        XCTAssertFalse(SettingsSearch("漫画 滚动条").contains(.text))
        XCTAssertTrue(SettingsSearch("webdav").contains(.backup))
        XCTAssertTrue(SettingsSearch("夜间壁纸").contains(.text))
        XCTAssertTrue(SettingsSearch("震动").contains(.haptics))
        for query in ["Wi‑Fi", "Wi‑Fi传输与字体", "Wi-Fi 传输", "WiFi传书", "wifi 字体", "传字体"] {
            XCTAssertTrue(SettingsSearch(query).contains(.wifi), query)
        }
        XCTAssertTrue(SettingsSearch("局域网阅读").contains(.lan))
        XCTAssertTrue(SettingsSearch("阅读历史").contains(.history))
        XCTAssertTrue(SettingsSearch("书源管理").contains(.sources))
        XCTAssertTrue(SettingsSearch("编辑侧滑菜单").contains(.drawer))
        XCTAssertTrue(SettingsSearch("管理分组").contains(.groups))
        XCTAssertTrue(SettingsSearch.Entry.allCases.allSatisfy(SettingsSearch("  ").contains))
    }

    func testCatalogOrderPreservesSourceFieldsAndDistinguishesLatestBlock() {
        func chapter(_ number: Int) -> ChapterItem {
            ChapterItem(sourceID: "s", title: "第\(number)章", url: "https://s/\(number).html",
                        index: number, updateTime: "time\(number)", ruleVariables: ["id": "\(number)"])
        }
        let descending = [5, 4, 3, 2, 1].map(chapter)
        let sorted = ChapterListOrderNormalizer.normalizeDescendingOnly(descending)
        XCTAssertEqual(sorted.map(\.index), Array(0..<5))
        XCTAssertEqual(sorted.map(\.title), [1, 2, 3, 4, 5].map(chapter).map(\.title))
        XCTAssertEqual(sorted.first?.ruleVariables["id"], "1")
        XCTAssertEqual(sorted.first?.updateTime, "time1")
        let latest = [32, 30, 31, 1, 2, 3, 4].map(chapter)
        XCTAssertEqual(ChapterListOrderNormalizer.normalizeDescendingOnly(latest).map(\.url), latest.map(\.url))
        let ordered = ChapterListOrderNormalizer.normalize(latest)
        XCTAssertEqual(ordered.map(\.url), [1, 2, 3, 4, 30, 31, 32].map(chapter).map(\.url))
        XCTAssertEqual(ordered.map(\.index), Array(0..<7))
    }

    func testShelfAndHistoryReadCustomFieldsWithProgress() async throws {
        let filename = "shelf-\(UUID().uuidString).sqlite"
        let directory = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk")
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(filename + suffix))
            }
        }
        let database = Database(filename: filename)
        let progress = SQLiteProgressRepository(database: database)
        let extras = SQLiteBookExtraRepository(database: database)
        let date = Date(timeIntervalSince1970: 1234)
        for id in ["shelf", "history", "plain"] {
            let entry = ReadingProgressEntry(
                bookID: id, bookTitle: id, author: "", coverURL: "", coverLocalPath: "",
                chapterURL: "", chapterTitle: "", offset: 0, createdAt: date, updatedAt: date,
                isInBookshelf: id != "history"
            )
            let insert = makeProgressInsertStatement(from: entry, policy: .insertOnly)
            try await database.execute(insert.sql, bindings: insert.bindings)
            if id != "plain" {
                var extra = BookExtraEntry(bookID: id, customCover: "cover.jpg", groupID: "group",
                                           stopUpdate: true, totalChapterNum: 45)
                extra.customTitle = "自定义" + id
                try await extras.save(extra)
            }
        }
        let shelf = try await progress.fetchBookshelfProgress(limit: 10)
        XCTAssertEqual(Set(shelf.map(\.entry.bookID)), ["shelf", "plain"])
        let book = try XCTUnwrap(shelf.first { $0.entry.bookID == "shelf" })
        XCTAssertEqual(book.groupID, "group")
        XCTAssertEqual(book.customTitle, "自定义shelf")
        XCTAssertEqual(book.customCover, "cover.jpg")
        XCTAssertTrue(book.stopUpdate)
        XCTAssertEqual(book.totalChapterNum, 45)
        let plain = try XCTUnwrap(shelf.first { $0.entry.bookID == "plain" })
        XCTAssertNil(plain.customTitle)
        XCTAssertFalse(plain.stopUpdate)
        let all = try await progress.fetchAllProgress(limit: 10)
        XCTAssertEqual(all.first { $0.entry.bookID == "history" }?.customTitle, "自定义history")
        await database.closeForAppReset()
    }

    func testProbeContextPreservesSearchFallbackAndDetailAliases() {
        let item = SearchBookItem(sourceID: "s", sourceName: "s", sourceType: nil, weight: 0,
                                  bookName: "搜索", author: "作者", detailUrl: "detail", detailRequestUrl: "request",
                                  url: nil, cover: " cover ", desc: nil, category: nil, status: nil,
                                  lastChapterTitle: nil, wordCount: nil)
        let search = SourceProbeBookContext.search(item)
        let detail = BookDetailModel(sourceID: "s", sourceName: "s", title: "详情",
                                     author: " ", cover: nil, desc: " 简介 ", tocHtml: "回放专用")
        let catalog = SourceProbeBookContext.catalog(search, detail: detail, chapterListURL: " toc ")
        XCTAssertEqual(catalog["name"], "详情")
        XCTAssertEqual(catalog["title"], catalog["bookName"])
        XCTAssertEqual(catalog["author"], "作者")
        XCTAssertEqual(catalog["coverUrl"], "cover")
        XCTAssertEqual(catalog["url"], "detail")
        XCTAssertEqual(catalog["detailRequestUrl"], "request")
        XCTAssertEqual(catalog["tocUrl"], "toc")
        XCTAssertEqual(catalog["intro"], "简介")
        XCTAssertNil(catalog["tocHtml"])
        XCTAssertTrue(SourceProbeBookContext.search(nil).isEmpty)
    }

    func testSharedURLMutationsStayWithTheSelectedID() async throws {
        let filename = "source-actions-\(UUID().uuidString).sqlite"
        let directory = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk")
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(filename + suffix))
            }
        }
        let database = Database(filename: filename)
        let repository = SQLiteSourceRepository(database: database)
        let url = "https://same.example"
        for id in [url, "aliasA", "aliasB"] {
            try await database.execute(
                """
                INSERT INTO sources (id, alias, book_source_url, source_name, source_url,
                    enable, weight, raw_json, normalized_json, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, 1, 0, '{}', '{}', 0, 0)
                """,
                bindings: [.text(id), .text(id), .text(id == url ? url : ""), .text(id), .text(url)]
            )
        }
        let target = try await repository.sourceIDForLegadoAction(url)
        XCTAssertEqual(target, url)
        try await repository.setSourceEnabled(target, enabled: false)
        let disabled = try await database.query("SELECT id FROM sources WHERE enable = 0")
        XCTAssertEqual(disabled.map { $0.string("id") }, [url])
        try await repository.deleteSource(target)
        let remaining = try await database.query("SELECT id FROM sources ORDER BY id")
        XCTAssertEqual(remaining.map { $0.string("id") }, ["aliasA", "aliasB"])
        do {
            _ = try await repository.sourceIDForLegadoAction(url)
            XCTFail("A removed Legado source must not resolve to an XBS source")
        } catch ReaderError.invalidSource { }
    }

    @MainActor
    func testDiscoverSettingsReturnActivatesBeforeSuspendedFetchAndDoesNotOverwriteSwitchedSource() async throws {
        let filename = "discover-settings-return-\(UUID().uuidString).sqlite"
        let directory = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk")
        let suiteName = "discover-settings-return-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(filename + suffix))
            }
        }

        let container = DependencyContainer(databaseFilename: filename)
        let sourceRepository = container.sourceRepository
        let rawJSON = """
        [
          {
            "bookSourceName": "发现源A",
            "bookSourceUrl": "https://discover-a.example",
            "enabled": true,
            "enabledExplore": true,
            "exploreUrl": "推荐::https://discover-a.example/list?page={{page}}",
            "ruleExplore": {
              "bookList": ".item",
              "name": ".title@text",
              "bookUrl": ".title@href"
            }
          },
          {
            "bookSourceName": "发现源B",
            "bookSourceUrl": "https://discover-b.example",
            "enabled": true,
            "enabledExplore": true,
            "exploreUrl": "精选::https://discover-b.example/list?page={{page}}",
            "ruleExplore": {
              "bookList": ".item",
              "name": ".title@text",
              "bookUrl": ".title@href"
            }
          }
        ]
        """
        _ = try await container.importSourcesUseCase.execute(rawJSON: rawJSON)

        let allSources = try await sourceRepository.fetchAll()
        let sourceA = try XCTUnwrap(allSources.first { $0.source.sourceName == "发现源A" })
        let sourceB = try XCTUnwrap(allSources.first { $0.source.sourceName == "发现源B" })
        XCTAssertTrue(SourceSummary(sourceA).isDiscoverEligible)
        XCTAssertTrue(SourceSummary(sourceB).isDiscoverEligible)

        let recorder = DiscoverBookWorldRecorder()
        let runner = DiscoverStubRunner(
            booksBySourceAlias: [
                sourceA.alias: "源A首屏书",
                sourceB.alias: "源B首屏书"
            ],
            recorder: recorder
        )
        let bookWorldUseCase = FetchSourceBookWorldUseCase(
            sourceRepository: sourceRepository,
            runner: runner
        )
        let gate = DiscoverSyncFetchGate()
        let viewModel = DiscoverViewModel(
            sourceRepository: sourceRepository,
            fetchSourceBookWorldUseCase: bookWorldUseCase,
            discoverEntryResolver: container.discoverEntryResolver,
            userDefaults: defaults,
            fetchSourceForSync: { alias in
                await gate.waitUntilReleased(alias: alias)
                return try await sourceRepository.fetchSource(alias: alias)
            }
        )

        await viewModel.load(loadFirstEntry: false)
        await viewModel.startSourceSwitch(SourceSummary(sourceA)).value
        XCTAssertEqual(viewModel.selectedSource?.alias, sourceA.alias)
        XCTAssertEqual(viewModel.items.map(\.bookName), ["源A首屏书"])

        viewModel.beginSettingsRoundTrip(for: sourceA)
        viewModel.markAuthStateChanged(for: [sourceA])
        viewModel.cancelActiveLoads()
        XCTAssertTrue(viewModel.isDeactivated)

        defer { Task { await gate.release() } }
        let syncTask = Task { @MainActor in
            await viewModel.activateAndSyncAfterAppear()
        }

        await gate.waitUntilFetchStarted()
        XCTAssertFalse(viewModel.isDeactivated)
        let fetchedAliases = await gate.recordedAliases()
        XCTAssertEqual(fetchedAliases, [sourceA.alias])

        await viewModel.startSourceSwitch(SourceSummary(sourceB)).value
        XCTAssertEqual(viewModel.selectedSource?.alias, sourceB.alias)
        XCTAssertEqual(viewModel.items.map(\.bookName), ["源B首屏书"])
        let aliasesBeforeRelease = await recorder.aliases()
        XCTAssertEqual(aliasesBeforeRelease, [sourceA.alias, sourceB.alias])

        await gate.release()
        await syncTask.value

        XCTAssertFalse(viewModel.isDeactivated)
        XCTAssertEqual(viewModel.selectedSource?.alias, sourceB.alias)
        XCTAssertEqual(viewModel.items.map(\.bookName), ["源B首屏书"])
        let aliasesAfterRelease = await recorder.aliases()
        XCTAssertEqual(aliasesAfterRelease, [sourceA.alias, sourceB.alias])
    }
}

private actor DiscoverSyncFetchGate {
    private var suspendedAliases: [String] = []
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var isReleased = false

    func waitUntilReleased(alias: String) async {
        suspendedAliases.append(alias)
        let waiters = enteredWaiters
        enteredWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
        guard !isReleased else { return }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func waitUntilFetchStarted() async {
        guard suspendedAliases.isEmpty else { return }
        await withCheckedContinuation { continuation in
            enteredWaiters.append(continuation)
        }
    }

    func release() {
        isReleased = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    func recordedAliases() -> [String] {
        suspendedAliases
    }
}

private actor DiscoverBookWorldRecorder {
    private var requestedAliases: [String] = []

    func record(alias: String) {
        requestedAliases.append(alias)
    }

    func aliases() -> [String] {
        requestedAliases
    }
}

private struct DiscoverStubRunner: SourceActionRunning {
    let booksBySourceAlias: [String: String]
    let recorder: DiscoverBookWorldRecorder

    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) {
        throw ReaderError.storageFailure("unused")
    }

    func runBookWorld(
        source: NormalizedBookSource,
        category: String,
        filterKey: String?,
        filterValue: String?,
        extraFilters: [String: String],
        actionOverride: NormalizedSourceAction?,
        pageIndex: Int
    ) async throws -> ([SearchBookItem], SourceRunReport) {
        await recorder.record(alias: source.alias)
        let bookName = booksBySourceAlias[source.alias] ?? "未知书籍"
        let item = SearchBookItem(
            sourceID: source.alias,
            sourceName: source.sourceName,
            sourceType: source.sourceType,
            weight: source.weight,
            bookName: bookName,
            author: "测试作者",
            detailUrl: "\(source.sourceUrl)/book/\(pageIndex)",
            url: "\(source.sourceUrl)/book/\(pageIndex)",
            cover: nil,
            desc: nil,
            category: category,
            status: nil,
            lastChapterTitle: nil,
            wordCount: nil
        )
        let report = SourceRunReport(
            sourceID: source.alias,
            sourceName: source.sourceName,
            actionID: "bookWorld",
            success: true,
            runtimeEngine: "legado",
            requestURL: "\(source.sourceUrl)/list",
            message: nil,
            elapsedMs: 5
        )
        return ([item], report)
    }

    func runBookDetail(source: NormalizedBookSource, inputURL: String, book: [String: String]) async throws -> (BookDetailModel, SourceRunReport) {
        throw ReaderError.storageFailure("unused")
    }

    func runChapterList(source: NormalizedBookSource, inputURL: String, book: [String: String], runPreUpdateJs: Bool) async throws -> ([ChapterItem], SourceRunReport) {
        throw ReaderError.storageFailure("unused")
    }

    func runChapterContent(source: NormalizedBookSource, inputURL: String, maxPageCount: Int, nextChapterURL: String?, chapterTitle: String?, book: [String: String]) async throws -> (ChapterContentModel, SourceRunReport) {
        throw ReaderError.storageFailure("unused")
    }

    func runChapterReviews(source: NormalizedBookSource, chapterURL: String, title: String?, nextChapterURL: String?) async throws -> ([LegadoChapterReviewItem], SourceRunReport) {
        throw ReaderError.storageFailure("unused")
    }
}
