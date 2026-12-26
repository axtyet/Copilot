import Foundation
import XCTest
@testable import mtsk

/// 简繁匹配：文本归一（搜索 / 换源 / 目录 / 封面 / 阅读过滤范围）、结果侧过滤去重与请求侧空结果异体字补搜。
final class SearchScriptVariantTests: XCTestCase {
    // MARK: - 文本归一与异体字

    func testTextNormalizerTreatsSimplifiedAndTraditionalAsEqual() {
        XCTAssertEqual(TextMatchNormalizer.canonical("絕望教室"), TextMatchNormalizer.canonical("绝望教室"))
        XCTAssertEqual(TextMatchNormalizer.canonical("绝望教室"), "绝望教室")
        XCTAssertEqual(TextMatchNormalizer.canonical(" 绝望 教室 "), "绝望教室")
        XCTAssertEqual(TextMatchNormalizer.canonical(""), "")
    }

    func testBookMatchTextUnifiesSimplifiedAndTraditional() {
        XCTAssertEqual(normalizedBookMatchText("《絕望教室》"), "绝望教室")
        XCTAssertEqual(normalizedBookMatchText("《絕望教室》"), normalizedBookMatchText("绝望教室"))
        XCTAssertEqual(bookAuthorMatchText("作者：愛潛水的烏賊"), "爱潜水的乌贼")
        XCTAssertEqual(bookAuthorMatchText("作者：愛潛水的烏賊"), bookAuthorMatchText("爱潜水的乌贼"))
        XCTAssertEqual(bookTitleCoreMatchText("絕望教室（精校版）"), "绝望教室")
        XCTAssertEqual(TextMatchNormalizer.matchKey("ＡＢＣ１２ 绝"), "abc12绝")
        XCTAssertEqual(TextMatchNormalizer.matchKey(nil), "")
    }

    func testReaderFilterBookScopeMatchesLegacyKeyForTraditionalBook() throws {
        let scope = try XCTUnwrap(ReaderFilterBookScope(sourceID: "s1", context: ["bookName": "絕望教室", "author": "某作者"]))
        let currentKey = "book-" + ReaderContentFingerprint.make(for: "绝望教室\u{1f}某作者")
        let legacyKey = "book-" + ReaderContentFingerprint.make(for: "絕望教室\u{1f}某作者")
        XCTAssertEqual(scope.key, currentKey)
        XCTAssertNotEqual(legacyKey, currentKey)

        // 规则里的 bookScope 按存储里的 JSON 形态解码。
        let legacyRuleScope = try JSONDecoder().decode(
            ReaderFilterBookScope.self,
            from: Data(#"{"key":"\#(legacyKey)","title":"絕望教室"}"#.utf8)
        )
        let currentRuleScope = try JSONDecoder().decode(
            ReaderFilterBookScope.self,
            from: Data(#"{"key":"\#(currentKey)","title":"絕望教室"}"#.utf8)
        )
        let otherRuleScope = try JSONDecoder().decode(
            ReaderFilterBookScope.self,
            from: Data(#"{"key":"book-other","title":"别的书"}"#.utf8)
        )
        XCTAssertTrue(scope.matches(ruleScope: legacyRuleScope))
        XCTAssertTrue(scope.matches(ruleScope: currentRuleScope))
        XCTAssertTrue(scope.matches(ruleScope: nil))
        XCTAssertFalse(scope.matches(ruleScope: otherRuleScope))

        // 简化字书名的新旧 key 相同，不需要兼容分支。
        let simplifiedScope = try XCTUnwrap(ReaderFilterBookScope(sourceID: "s1", context: ["bookName": "绝望教室", "author": "某作者"]))
        XCTAssertEqual(simplifiedScope.key, currentKey)
    }

    func testKeywordVariantAlternatesBetweenScripts() {
        XCTAssertEqual(SearchKeywordVariant.alternate(for: "绝望教室"), "絕望教室")
        XCTAssertEqual(SearchKeywordVariant.alternate(for: "絕望教室"), "绝望教室")
        XCTAssertEqual(SearchKeywordVariant.alternate(for: " 绝望教室 "), "絕望教室")
        XCTAssertNil(SearchKeywordVariant.alternate(for: "abc 123"))
        XCTAssertNil(SearchKeywordVariant.alternate(for: "   "))
    }

    // MARK: - 结果侧：过滤与去重

    func testPerSourceFilterKeepsTraditionalTitlesAndAuthors() {
        let item = Self.makeItem(sourceID: "s1", name: "絕望教室", author: "愛潛水的烏賊")
        XCTAssertEqual(
            SearchBooksUseCase.applyPerSourceFilter([item], keyword: "绝望教室", mode: .containsKeyword).map(\.bookName),
            ["絕望教室"]
        )
        XCTAssertEqual(
            SearchBooksUseCase.applyPerSourceFilter([item], keyword: "绝望教室", mode: .exactMatch).map(\.bookName),
            ["絕望教室"]
        )
        XCTAssertEqual(
            SearchBooksUseCase.applyPerSourceFilter([item], keyword: "爱潜水的乌贼", mode: .authorContains).map(\.bookName),
            ["絕望教室"]
        )
        XCTAssertTrue(
            SearchBooksUseCase.applyPerSourceFilter([item], keyword: "无关书名", mode: .containsKeyword).isEmpty
        )
    }

    func testDeduplicatorMergesTraditionalAndSimplifiedOrigins() {
        let simplified = Self.makeItem(sourceID: "s1", name: "绝望教室", author: "某作者")
        let traditional = Self.makeItem(sourceID: "s2", name: "絕望教室", author: "某作者")
        for mode in [SearchResultFilterMode.containsKeyword, .exactMatch] {
            let merged = SearchResultDeduplicator().deduplicate([simplified, traditional], keyword: "绝望教室", mode: mode)
            XCTAssertEqual(merged.count, 1, "mode=\(mode.rawValue)")
            XCTAssertEqual(merged.first?.originCount, 2, "mode=\(mode.rawValue)")
            XCTAssertEqual(merged.first?.origins, ["s1", "s2"], "mode=\(mode.rawValue)")
        }
    }

    // MARK: - 请求侧：空结果异体字补搜

    func testEmptyPrimaryFallsBackToTraditionalKeyword() async throws {
        let (defaults, suite) = try Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = VariantSearchGate()
        await gate.configure(resultsByKeyword: ["絕望教室": [("絕望教室", "某作者")]])
        let useCase = Self.makeUseCase(gate: gate, defaults: defaults)

        let response = try await useCase.execute(keyword: "绝望教室", scope: .all, resultFilter: .containsKeyword)

        XCTAssertEqual(response.items.map(\.bookName), ["絕望教室"])
        let keywords = await gate.keywords(for: "comic1")
        XCTAssertEqual(keywords, ["绝望教室", "絕望教室"])
        XCTAssertTrue(
            response.sourceReports.first?.message?.contains("简繁补搜(絕望教室)") == true,
            "message=\(response.sourceReports.first?.message ?? "nil")"
        )
    }

    func testEmptyListErrorFallsBackToSimplifiedKeyword() async throws {
        let (defaults, suite) = try Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = VariantSearchGate()
        await gate.configure(
            resultsByKeyword: ["绝望教室": [("绝望教室", "某作者")]],
            emptyThrowsKeywords: ["絕望教室"]
        )
        let useCase = Self.makeUseCase(gate: gate, defaults: defaults)

        let response = try await useCase.execute(keyword: "絕望教室", scope: .all, resultFilter: .containsKeyword)

        XCTAssertEqual(response.items.map(\.bookName), ["绝望教室"])
        let keywords = await gate.keywords(for: "comic1")
        XCTAssertEqual(keywords, ["絕望教室", "绝望教室"])
    }

    func testFilteredOutPrimaryStillFallsBack() async throws {
        let (defaults, suite) = try Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = VariantSearchGate()
        await gate.configure(resultsByKeyword: [
            "绝望教室": [("无关作品", "其他作者")],
            "絕望教室": [("絕望教室", "某作者")]
        ])
        let useCase = Self.makeUseCase(gate: gate, defaults: defaults)

        let response = try await useCase.execute(keyword: "绝望教室", scope: .all, resultFilter: .containsKeyword)

        XCTAssertEqual(response.items.map(\.bookName), ["絕望教室"])
        let keywords = await gate.keywords(for: "comic1")
        XCTAssertEqual(keywords, ["绝望教室", "絕望教室"])
    }

    func testNonEmptyPrimaryDoesNotFallBack() async throws {
        let (defaults, suite) = try Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = VariantSearchGate()
        await gate.configure(resultsByKeyword: [
            "绝望教室": [("绝望教室", "某作者")],
            "絕望教室": [("絕望教室", "某作者")]
        ])
        let useCase = Self.makeUseCase(gate: gate, defaults: defaults)

        let response = try await useCase.execute(keyword: "绝望教室", scope: .all, resultFilter: .containsKeyword)

        XCTAssertEqual(response.items.map(\.bookName), ["绝望教室"])
        let keywords = await gate.keywords(for: "comic1")
        XCTAssertEqual(keywords, ["绝望教室"])
    }

    func testKeywordWithoutVariantDoesNotFallBack() async throws {
        let (defaults, suite) = try Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = VariantSearchGate()
        await gate.configure(resultsByKeyword: [:])
        let useCase = Self.makeUseCase(gate: gate, defaults: defaults)

        let response = try await useCase.execute(keyword: "abc", scope: .all, resultFilter: .noFilter)

        XCTAssertTrue(response.items.isEmpty)
        let keywords = await gate.keywords(for: "comic1")
        XCTAssertEqual(keywords, ["abc"])
    }

    func testDisabledPreferenceSkipsFallback() async throws {
        let (defaults, suite) = try Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: SearchBooksUseCase.autoVariantFallbackDefaultsKey)
        let gate = VariantSearchGate()
        await gate.configure(resultsByKeyword: ["絕望教室": [("絕望教室", "某作者")]])
        let useCase = Self.makeUseCase(gate: gate, defaults: defaults)

        let response = try await useCase.execute(keyword: "绝望教室", scope: .all, resultFilter: .noFilter)

        XCTAssertTrue(response.items.isEmpty)
        let keywords = await gate.keywords(for: "comic1")
        XCTAssertEqual(keywords, ["绝望教室"])
    }

    func testSingleSourceSearchUsesFallback() async throws {
        let (defaults, suite) = try Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = VariantSearchGate()
        await gate.configure(resultsByKeyword: ["絕望教室": [("絕望教室", "某作者")]])
        let useCase = Self.makeUseCase(gate: gate, defaults: defaults)

        let (items, report) = try await useCase.executeSingleSource(
            sourceID: "comic1",
            keyword: "绝望教室",
            resultFilter: .containsKeyword
        )

        XCTAssertEqual(items.map(\.bookName), ["絕望教室"])
        XCTAssertTrue(report.success)
        XCTAssertTrue(report.message?.contains("简繁补搜(絕望教室)") == true, "message=\(report.message ?? "nil")")
        let keywords = await gate.keywords(for: "comic1")
        XCTAssertEqual(keywords, ["绝望教室", "絕望教室"])
    }

    func testFallbackFailureKeepsOriginalEmptyOutcome() async throws {
        let (defaults, suite) = try Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = VariantSearchGate()
        await gate.configure(
            resultsByKeyword: [:],
            emptyThrowsKeywords: ["绝望教室"],
            failingKeywords: ["絕望教室"]
        )
        let useCase = Self.makeUseCase(gate: gate, defaults: defaults)

        let response = try await useCase.execute(keyword: "绝望教室", scope: .all, resultFilter: .noFilter)

        XCTAssertTrue(response.items.isEmpty)
        let report = try XCTUnwrap(response.sourceReports.first)
        XCTAssertFalse(report.success)
        XCTAssertTrue(report.message?.hasPrefix("[empty]") == true, "message=\(report.message ?? "nil")")
        let keywords = await gate.keywords(for: "comic1")
        XCTAssertEqual(keywords, ["绝望教室", "絕望教室"])
    }

    // MARK: - 来源候选与书架识别

    @MainActor
    func testOriginCandidatesAndBookshelfMatchAcrossScripts() async throws {
        let (defaults, suite) = try Self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = VariantSearchGate()
        await gate.configure(resultsByKeyword: ["绝望教室": [("絕望教室", "某作者")]])
        let useCase = Self.makeUseCase(gate: gate, defaults: defaults)
        let viewModel = SearchViewModel(
            searchBooksUseCase: useCase,
            fetchSearchHistoryUseCase: FetchSearchHistoryUseCase(defaults: defaults),
            saveSearchHistoryUseCase: SaveSearchHistoryUseCase(defaults: defaults),
            userDefaults: defaults,
            logger: AppLogger()
        )

        viewModel.keyword = "绝望教室"
        await viewModel.search()

        let result = try XCTUnwrap(viewModel.results.first)
        XCTAssertEqual(result.bookName, "絕望教室")

        // 合并后的条目用简体名查来源候选，也要能找到繁体源里的原始条目。
        let simplifiedQuery = Self.makeItem(sourceID: "s2", name: "绝望教室", author: "某作者")
        XCTAssertEqual(viewModel.originCandidates(for: simplifiedQuery).map(\.sourceID), ["comic1"])

        // 书架里存的是简体书名，搜索结果是繁体书名时也要识别为已在书架。
        viewModel.updateBookshelfKeys(from: [
            BookshelfItemViewData(
                bookID: "comic1::/老一辈",
                sourceID: "comic1",
                sourceType: "comic",
                detailURL: "https://comic1.example/老一辈",
                title: "绝望教室",
                author: "某作者",
                coverURL: nil,
                localCoverPath: nil,
                progressText: "",
                chapterURL: "",
                chapterTitle: "",
                chapterIndex: 0,
                cachedChapters: nil,
                isUpdatePaused: false,
                createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
        ])
        XCTAssertTrue(viewModel.isInBookshelf(result))
    }
}

private extension SearchScriptVariantTests {
    static func makeDefaults() throws -> (defaults: UserDefaults, suite: String) {
        let suite = "search-script-variant-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }

    static func makeUseCase(gate: VariantSearchGate, defaults: UserDefaults) -> SearchBooksUseCase {
        SearchBooksUseCase(
            environment: .current,
            sourceRepository: VariantSearchSourceRepo(sources: [
                makeSource(alias: "comic1", name: "漫画源", sourceURL: "https://comic1.example", sourceType: "comic")
            ]),
            runner: VariantSearchRunner(gate: gate),
            deduplicator: SearchResultDeduplicator(),
            userDefaults: defaults
        )
    }

    static func makeItem(sourceID: String, name: String, author: String?) -> SearchBookItem {
        SearchBookItem(
            sourceID: sourceID,
            sourceName: sourceID,
            sourceType: "comic",
            weight: 0,
            bookName: name,
            author: author,
            detailUrl: "https://\(sourceID).example/\(name)",
            url: "https://\(sourceID).example/\(name)",
            cover: nil,
            desc: nil,
            category: nil,
            status: nil,
            lastChapterTitle: nil,
            wordCount: nil
        )
    }

    static func makeSource(
        alias: String,
        name: String,
        sourceURL: String,
        sourceType: String = "text",
        ruleEngine: String = "legado",
        rawJSON: String = "{}"
    ) -> StoredSource {
        let searchAction = SourceAction(
            actionID: "searchBook", parserID: "Legado", host: nil, httpHeaders: nil, validConfig: nil,
            responseFormatType: "json", responseDecryptType: nil, jsParser: nil, requestInfo: "",
            list: nil, bookName: nil, title: nil, detailUrl: nil, url: nil, author: nil, cover: nil,
            desc: nil, cat: nil, status: nil, lastChapterTitle: nil, updateTime: nil, chapterListUrl: nil,
            content: nil, nextPageUrl: nil, moreKeys: nil
        )
        let normSearch = NormalizedSourceAction(
            actionID: "searchBook", parserID: "Legado", host: "", httpHeaders: [:], validConfig: nil,
            responseFormatType: "json", responseDecryptType: nil, jsParser: nil, requestInfo: "",
            list: nil, bookName: nil, title: nil, detailUrl: nil, url: nil, author: nil, cover: nil,
            desc: nil, cat: nil, status: nil, lastChapterTitle: nil, updateTime: nil, chapterListUrl: nil,
            content: nil, nextPageUrl: nil, moreKeys: [:]
        )
        let bookSource = BookSource(
            sourceName: name, sourceUrl: sourceURL, sourceGroup: nil, sourceType: sourceType,
            enable: 1, weight: "0", miniAppVersion: nil, lastModifyTime: nil, httpHeaders: nil,
            searchBook: searchAction, bookDetail: searchAction, chapterList: searchAction,
            chapterContent: searchAction, bookWorld: nil, legadoSource: nil, loginUrl: nil
        )
        let normalized = NormalizedBookSource(
            alias: alias, sourceName: name, sourceUrl: sourceURL, sourceType: sourceType,
            isEnabled: true, weight: 0, miniAppVersion: nil, lastModifyTime: nil, httpHeaders: [:],
            searchBook: normSearch, bookDetail: normSearch, chapterList: normSearch,
            chapterContent: normSearch, bookWorld: [:], ruleEngine: ruleEngine, legadoSource: nil
        )
        return StoredSource(
            alias: alias, rawJSON: rawJSON, importedAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000), source: bookSource, normalized: normalized
        )
    }
}

private struct VariantSearchStubError: Error {}

private actor VariantSearchGate {
    private var resultsByKeyword: [String: [(title: String, author: String?)]] = [:]
    private var emptyThrowsKeywords: Set<String> = []
    private var failingKeywords: Set<String> = []
    private var observed: [String: [String]] = [:]

    func configure(
        resultsByKeyword: [String: [(title: String, author: String?)]],
        emptyThrowsKeywords: Set<String> = [],
        failingKeywords: Set<String> = []
    ) {
        self.resultsByKeyword = resultsByKeyword
        self.emptyThrowsKeywords = emptyThrowsKeywords
        self.failingKeywords = failingKeywords
    }

    func keywords(for sourceID: String) -> [String] {
        observed[sourceID] ?? []
    }

    func execute(source: NormalizedBookSource, keyword: String) throws -> ([SearchBookItem], SourceRunReport) {
        observed[source.alias, default: []].append(keyword)
        if failingKeywords.contains(keyword) {
            throw VariantSearchStubError()
        }
        let entries = resultsByKeyword[keyword] ?? []
        if entries.isEmpty, emptyThrowsKeywords.contains(keyword) {
            throw ReaderError.parserFailure("legado.search：书籍列表为空或字段映射未命中")
        }
        let items = entries.map { entry in
            SearchBookItem(
                sourceID: source.alias,
                sourceName: source.sourceName,
                sourceType: source.sourceType,
                weight: 0,
                bookName: entry.title,
                author: entry.author,
                detailUrl: "https://\(source.alias).example/\(entry.title)",
                url: "https://\(source.alias).example/\(entry.title)",
                cover: nil,
                desc: nil,
                category: nil,
                status: nil,
                lastChapterTitle: nil,
                wordCount: nil
            )
        }
        let report = SourceRunReport(
            sourceID: source.alias,
            sourceName: source.sourceName,
            actionID: "searchBook",
            success: true,
            runtimeEngine: "legado",
            requestURL: nil,
            message: "stub",
            elapsedMs: 5
        )
        return (items, report)
    }
}

private struct VariantSearchRunner: SourceActionRunning, SearchKeywordPrefilterConfigurable {
    let gate: VariantSearchGate

    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) {
        try await runSearch(source: source, keyword: keyword, page: page, usesXBSKeywordPrefilter: true)
    }

    func runSearch(
        source: NormalizedBookSource,
        keyword: String,
        page: Int,
        usesXBSKeywordPrefilter: Bool
    ) async throws -> ([SearchBookItem], SourceRunReport) {
        try await gate.execute(source: source, keyword: keyword)
    }

    func runBookWorld(source: NormalizedBookSource, category: String, filterKey: String?, filterValue: String?, extraFilters: [String: String], actionOverride: NormalizedSourceAction?, pageIndex: Int) async throws -> ([SearchBookItem], SourceRunReport) {
        throw ReaderError.storageFailure("unused")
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

private actor VariantSearchSourceRepo: SourceRepositoryProtocol {
    private let sources: [StoredSource]

    init(sources: [StoredSource]) {
        self.sources = sources
    }

    func upsert(_ storedSource: StoredSource) async throws -> Bool { true }
    func fetchAll() async throws -> [StoredSource] { sources }
    func fetchEnabled() async throws -> [StoredSource] { sources.filter(\.normalized.isEnabled) }
    func fetchEnabledForExecution() async throws -> [StoredSource] { sources.filter(\.normalized.isEnabled) }
    func fetchSource(alias: String) async throws -> StoredSource? { sources.first { $0.alias == alias } }
    func resolveExecutionSource(alias: String) async throws -> StoredSource? { sources.first { $0.alias == alias } }
    func disableSource(_ alias: String) async throws {}
    func deleteSource(_ alias: String) async throws {}
}
