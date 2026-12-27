import XCTest
@testable import mtsk

final class SiteManagerSourceCollectionTests: XCTestCase {
    private func makeSummary(
        alias: String,
        name: String? = nil,
        group: String? = nil,
        sourceType: String = "text",
        ruleEngine: String = "legado",
        weight: Int = 0
    ) -> SourceSummary {
        let action = SourceAction(
            actionID: "searchBook", parserID: "Legado", host: nil, httpHeaders: nil, validConfig: nil,
            responseFormatType: "json", responseDecryptType: nil, jsParser: nil, requestInfo: "",
            list: nil, bookName: nil, title: nil, detailUrl: nil, url: nil, author: nil, cover: nil,
            desc: nil, cat: nil, status: nil, lastChapterTitle: nil, updateTime: nil, chapterListUrl: nil,
            content: nil, nextPageUrl: nil, moreKeys: nil
        )
        let normalizedAction = NormalizedSourceAction(
            actionID: "searchBook", parserID: "Legado", host: "", httpHeaders: [:], validConfig: nil,
            responseFormatType: "json", responseDecryptType: nil, jsParser: nil, requestInfo: "",
            list: nil, bookName: nil, title: nil, detailUrl: nil, url: nil, author: nil, cover: nil,
            desc: nil, cat: nil, status: nil, lastChapterTitle: nil, updateTime: nil, chapterListUrl: nil,
            content: nil, nextPageUrl: nil, moreKeys: [:]
        )
        let resolvedName = name ?? alias
        let bookSource = BookSource(
            sourceName: resolvedName, sourceUrl: "https://example.com/" + alias, sourceGroup: group,
            sourceType: sourceType, enable: 1, weight: String(weight), miniAppVersion: nil,
            lastModifyTime: nil, httpHeaders: nil, searchBook: action, bookDetail: action,
            chapterList: action, chapterContent: action, bookWorld: nil, legadoSource: nil, loginUrl: nil
        )
        let normalized = NormalizedBookSource(
            alias: alias, sourceName: resolvedName, sourceUrl: "https://example.com/" + alias,
            sourceType: sourceType, isEnabled: true, weight: weight, miniAppVersion: nil,
            lastModifyTime: nil, httpHeaders: [:], searchBook: normalizedAction,
            bookDetail: normalizedAction, chapterList: normalizedAction,
            chapterContent: normalizedAction, bookWorld: [:], ruleEngine: ruleEngine, legadoSource: nil
        )
        let stored = StoredSource(
            alias: alias, rawJSON: "{}", importedAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0), source: bookSource, normalized: normalized
        )
        return SourceSummary(stored)
    }

    @MainActor
    func testDiscoverPinFromSearchAndUnpinRestoresOriginalSections() {
        let catalog = DiscoverSourceCatalog([
            makeSummary(alias: "first"),
            makeSummary(alias: "comic", sourceType: "comic"),
            makeSummary(alias: "second", name: "Café")
        ])
        var search = DiscoverSourceCatalog.Listing(catalog: catalog, pinned: ["comic"], query: " CAFE ")
        XCTAssertTrue(search.setPinned(true, alias: "second"))
        XCTAssertEqual(Set(search.groups.keys), [.pinned])
        XCTAssertEqual(search.groups[.pinned]?.map(\.alias), ["second"])
        XCTAssertEqual(search.pinned, ["second", "comic"])

        var all = DiscoverSourceCatalog.Listing(catalog: catalog, pinned: search.pinned)
        XCTAssertEqual(Set(all.groups.keys), [.pinned, .text])
        XCTAssertEqual(all.groups[.pinned]?.map(\.alias), ["second", "comic"])
        XCTAssertEqual(all.groups[.text]?.map(\.alias), ["first"])

        XCTAssertTrue(all.setPinned(false, alias: "comic"))
        XCTAssertTrue(all.setPinned(false, alias: "second"))
        XCTAssertEqual(Set(all.groups.keys), [.text, .comic])
        XCTAssertEqual(all.groups[.text]?.map(\.alias), ["first", "second"])
        XCTAssertEqual(all.groups[.comic]?.map(\.alias), ["comic"])
        XCTAssertTrue(all.pinned.isEmpty)
    }

    func testDiscoverFirstPinAndRepeatedMovesKeepCatalogOrder() {
        let catalog = DiscoverSourceCatalog(["a", "b", "c"].map { makeSummary(alias: $0) })
        var list = DiscoverSourceCatalog.Listing(catalog: catalog, pinned: [])
        for alias in ["c", "a", "b"] {
            XCTAssertTrue(list.setPinned(true, alias: alias))
        }
        XCTAssertNil(list.groups[.text])
        XCTAssertEqual(list.groups[.pinned]?.map(\.alias), ["a", "b", "c"])
        XCTAssertFalse(list.setPinned(true, alias: "b"))
        for alias in ["b", "a", "c"] {
            XCTAssertTrue(list.setPinned(false, alias: alias))
        }
        XCTAssertNil(list.groups[.pinned])
        XCTAssertEqual(list.groups[.text], catalog.sources)
    }

    func testGroupFilterSelectsOnlyMembersAndUngroupedSelectsRest() {
        let sources = [
            makeSummary(alias: "a", group: "🌙 小说,收藏"),
            makeSummary(alias: "b", group: "📚 漫画"),
            makeSummary(alias: "c", group: nil)
        ]
        let collection = SiteManagerSourceCollection(sources)

        let comics = collection.filtering(state: .all, group: .group("📚 漫画"), query: "")
        XCTAssertEqual(comics.map(\.alias), ["b"])

        let multi = collection.filtering(state: .all, group: .group("收藏"), query: "")
        XCTAssertEqual(multi.map(\.alias), ["a"])

        let ungrouped = collection.filtering(state: .all, group: .ungrouped, query: "")
        XCTAssertEqual(ungrouped.map(\.alias), ["c"])
    }

    func testGroupFilterCombinesWithStateAndQuery() {
        let sources = [
            makeSummary(alias: "a", name: "Alpha", group: "漫画"),
            makeSummary(alias: "b", name: "Beta", group: "漫画"),
            makeSummary(alias: "c", name: "Alpha2", group: "小说")
        ]
        let collection = SiteManagerSourceCollection(sources)

        let result = collection.filtering(
            state: .enabled, group: .group("漫画"), query: "alp"
        )
        XCTAssertEqual(result.map(\.alias), ["a"])
    }

    /// 选中只含单一格式的分组后，分组内的格式计数只剩一种，但全库格式计数仍包含其他格式，
    /// 顶部格式筛选行据此保持显示。
    @MainActor
    func testSnapshotKeepsLibraryFormatCountsWideWhenGroupHasSingleFormat() {
        let sources = [
            makeSummary(alias: "a", group: "番茄听书音频"),
            makeSummary(alias: "b", group: "番茄听书音频"),
            makeSummary(alias: "c", group: "香色站", ruleEngine: "xiangse-adapter")
        ]
        let cache = SiteManagerProjectionCache()
        let snapshot = cache.snapshot(
            owner: ObjectIdentifier(cache), revision: 1, sources: sources,
            state: .all, format: .all, group: .group("番茄听书音频"), query: "",
            pinned: [], newlyImported: []
        )

        XCTAssertEqual(snapshot.filteredSources.map(\.alias), ["a", "b"])
        XCTAssertEqual(snapshot.formatCounts[.legado], 2)
        XCTAssertNil(snapshot.formatCounts[.xiangse])
        XCTAssertEqual(snapshot.libraryFormatCounts[.legado], 2)
        XCTAssertEqual(snapshot.libraryFormatCounts[.xiangse], 1)
        XCTAssertEqual(snapshot.libraryFormatCounts.filter { $0.value > 0 }.count, 2)
        XCTAssertEqual(snapshot.displayedSiteCount, 2)
    }

    func testSectionModelsFollowsNovelComicAudioVideoOrder() {
        let sources = [
            makeSummary(alias: "v", sourceType: "video"),
            makeSummary(alias: "a", sourceType: "audio"),
            makeSummary(alias: "c", sourceType: "comic"),
            makeSummary(alias: "t", sourceType: "text"),
            makeSummary(alias: "top", sourceType: "text")
        ]
        let sections = SiteManagerSourceCollection(sources).sectionModels(pinnedTopIDs: ["top"])
        XCTAssertEqual(sections.map(\.title), ["TOP", "小说", "漫画", "音频", "视频"])
        XCTAssertEqual(sections.map { $0.sources.map(\.alias) }, [["top"], ["t"], ["c"], ["a"], ["v"]])
    }

    func testHighlightedImportsSortFirstInsideOwnSectionBelowPinned() {
        let sources = [
            makeSummary(alias: "pinned", sourceType: "text", weight: 1),
            makeSummary(alias: "oldHeavy", sourceType: "text", weight: 99),
            makeSummary(alias: "newImport", sourceType: "text", weight: 1),
            makeSummary(alias: "newComic", sourceType: "comic", weight: 1)
        ]
        let sections = SiteManagerSourceCollection(sources).sectionModels(
            pinnedTopIDs: ["pinned"],
            highlightedIDs: ["newImport", "newComic"]
        )
        XCTAssertEqual(sections[0].sources.map(\.alias), ["pinned"])
        XCTAssertEqual(sections[1].sources.map(\.alias), ["newImport", "oldHeavy"])
        XCTAssertEqual(sections[2].sources.map(\.alias), ["newComic"])
    }
}
