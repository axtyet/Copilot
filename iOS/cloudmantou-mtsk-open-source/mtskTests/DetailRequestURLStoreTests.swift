import Foundation
import Testing
@testable import mtsk

/// 聚合源（书山聚合、大灰狼聚合等）的 data 桥详情地址带请求选项，如
/// `data:detailsUrl;base64,<payload>,{"type":"susan"}`。选项决定响应按字节返回十六进制串；
/// 从书架/历史等只剩展示地址的入口重新拉详情时，选项必须被补回，否则详情脚本
/// `JSON.parse(java.hexDecodeToString(result))` 会对空串抛 `Unexpected EOF`。
@Suite("Legado detail request URL options")
struct DetailRequestURLStoreTests {
    private static let displayURL = "data:detailsUrl;base64,eyJzb3VyY2UiOiLnlKrmo4nlsI/or7QifQ=="
    private static let requestURL = displayURL + #",{"type":"susan"}"#

    @MainActor
    @Test("records and restores request options by display URL")
    func storeRoundTrip() throws {
        let suite = "detail-request-url-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DetailRequestURLStore(defaults: defaults)

        store.record(sourceID: "src", detailURL: Self.displayURL, requestURL: Self.requestURL)
        #expect(store.requestURL(sourceID: "src", detailURL: Self.displayURL) == Self.requestURL)
        // 带选项的完整地址与展示地址归一到同一个键。
        #expect(store.requestURL(sourceID: "src", detailURL: Self.requestURL) == Self.requestURL)
        #expect(store.requestURL(sourceID: "other", detailURL: Self.displayURL) == nil)

        // 没有选项的地址不记录，也不覆盖已有记录。
        store.record(sourceID: "src", detailURL: Self.displayURL, requestURL: Self.displayURL)
        #expect(store.requestURL(sourceID: "src", detailURL: Self.displayURL) == Self.requestURL)
    }

    @MainActor
    @Test("fetch detail restores stored request options for the display address")
    func fetchBookDetailHydratesStoredOptions() async throws {
        let alias = "detail-store-\(UUID().uuidString)"
        let runner = RecordingDetailRunner()
        let useCase = FetchBookDetailUseCase(
            sourceRepository: DetailSourceRepo(sources: [Self.makeStoredSource(alias: alias)]),
            runner: runner
        )

        // 搜索进入详情：显式携带请求选项，执行时留存映射。
        _ = try await useCase.execute(
            sourceID: alias,
            detailURL: Self.displayURL,
            book: ["bookUrl": Self.displayURL, "detailRequestUrl": Self.requestURL]
        )
        // 书架/历史进入：只有展示地址，自动补回请求选项。
        _ = try await useCase.execute(
            sourceID: alias,
            detailURL: Self.displayURL,
            book: ["bookUrl": Self.displayURL]
        )

        #expect(runner.bookContexts.count == 2)
        #expect(runner.bookContexts.first?["detailRequestUrl"] == Self.requestURL)
        #expect(runner.bookContexts.last?["detailRequestUrl"] == Self.requestURL)
        #expect(runner.bookContexts.last?["bookUrl"] == Self.displayURL)
    }

    @Test("data bridge sources without options fall back to binary response when rules decode hex")
    func descriptorInfersBinaryResponseForHexBridge() throws {
        let bridgeObject: [String: Any] = [
            "bookSourceUrl": "书山聚合",
            "bookSourceName": "📚书山聚合",
            "ruleBookInfo": ["init": "<js>let res = JSON.parse(java.hexDecodeToString(result));</js>"]
        ]
        let bridge = try LegadoSourceAdapter.decodeLegadoSource(from: bridgeObject)
        #expect(LegadoAnalyzeURLRuntime.sourceRulesDecodeHexResponse(bridge))

        let plainObject: [String: Any] = [
            "bookSourceUrl": "https://plain.example",
            "bookSourceName": "常规站",
            "ruleBookInfo": ["init": "tag.body@html"]
        ]
        let plain = try LegadoSourceAdapter.decodeLegadoSource(from: plainObject)
        #expect(!LegadoAnalyzeURLRuntime.sourceRulesDecodeHexResponse(plain))

        let runtime = LegadoAnalyzeURLRuntime(
            urlNormalizer: URLNormalizer(),
            scriptEvaluator: LegadoScriptEvaluator { _, _, _ -> Any in "" }
        )
        func descriptor(for source: LegadoBookSource, ruleURL: String) throws -> RequestDescriptor {
            let params = LegadoRuntimeParams(
                key: nil, page: 1, baseURL: Self.displayURL,
                book: [:], chapter: [:], filters: [:], source: source
            )
            return try runtime.build(
                ruleURL: ruleURL, source: source, baseURL: Self.displayURL,
                params: params, resultURL: nil
            )
        }

        // 选项丢失的展示地址：规则要十六进制响应，按二进制响应返回。
        let bridgeDisplay = try descriptor(for: bridge, ruleURL: Self.displayURL)
        #expect(bridgeDisplay.binaryResponseMode)
        // 带选项的地址照常启用二进制响应。
        let bridgeWithOptions = try descriptor(for: bridge, ruleURL: Self.requestURL)
        #expect(bridgeWithOptions.binaryResponseMode)
        // 普通书源的 data 地址仍是文本响应。
        let plainDisplay = try descriptor(for: plain, ruleURL: Self.displayURL)
        #expect(plainDisplay.binaryResponseMode == false)
    }

    private static func makeStoredSource(alias: String) -> StoredSource {
        let searchAction = SourceAction(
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
        let bookSource = BookSource(
            sourceName: "📚书山聚合", sourceUrl: "书山聚合", sourceGroup: nil, sourceType: "text",
            enable: 1, weight: "0", miniAppVersion: nil, lastModifyTime: nil, httpHeaders: nil,
            searchBook: searchAction, bookDetail: searchAction, chapterList: searchAction,
            chapterContent: searchAction, bookWorld: nil, legadoSource: nil, loginUrl: nil
        )
        let normalized = NormalizedBookSource(
            alias: alias, sourceName: "📚书山聚合", sourceUrl: "书山聚合", sourceType: "text",
            isEnabled: true, weight: 0, miniAppVersion: nil, lastModifyTime: nil, httpHeaders: [:],
            searchBook: normalizedAction, bookDetail: normalizedAction, chapterList: normalizedAction,
            chapterContent: normalizedAction, bookWorld: [:], ruleEngine: "legado", legadoSource: nil
        )
        return StoredSource(
            alias: alias, rawJSON: "{}", importedAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000), source: bookSource, normalized: normalized
        )
    }
}

private actor DetailSourceRepo: SourceRepositoryProtocol {
    private let sources: [StoredSource]
    init(sources: [StoredSource]) { self.sources = sources }
    func upsert(_ storedSource: StoredSource) async throws -> Bool { true }
    func fetchAll() async throws -> [StoredSource] { sources }
    func fetchEnabled() async throws -> [StoredSource] { sources }
    func fetchEnabledForExecution() async throws -> [StoredSource] { sources }
    func fetchSource(alias: String) async throws -> StoredSource? { sources.first { $0.alias == alias } }
    func resolveExecutionSource(alias: String) async throws -> StoredSource? { sources.first { $0.alias == alias } }
    func disableSource(_ alias: String) async throws {}
    func deleteSource(_ alias: String) async throws {}
}

private final class RecordingDetailRunner: SourceActionRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var storedContexts: [[String: String]] = []

    var bookContexts: [[String: String]] {
        lock.lock(); defer { lock.unlock() }
        return storedContexts
    }

    private static func unusedError() -> Error {
        ReaderError.storageFailure("unexpected call in detail request URL test")
    }

    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) {
        throw Self.unusedError()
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
        throw Self.unusedError()
    }

    func runBookDetail(
        source: NormalizedBookSource,
        inputURL: String,
        book: [String: String]
    ) async throws -> (BookDetailModel, SourceRunReport) {
        lock.lock()
        storedContexts.append(book)
        lock.unlock()
        let detail = BookDetailModel(
            sourceID: source.alias,
            sourceName: source.sourceName,
            title: "测试书",
            url: inputURL
        )
        let report = SourceRunReport(
            sourceID: source.alias,
            sourceName: source.sourceName,
            actionID: "bookDetail",
            success: true,
            runtimeEngine: "test",
            requestURL: inputURL,
            executedRequestURL: inputURL,
            finalResponseURL: inputURL,
            resolvedSourceAlias: source.alias,
            message: nil,
            elapsedMs: 1
        )
        return (detail, report)
    }

    func runChapterList(
        source: NormalizedBookSource,
        inputURL: String,
        book: [String: String],
        runPreUpdateJs: Bool
    ) async throws -> ([ChapterItem], SourceRunReport) {
        throw Self.unusedError()
    }

    func runChapterContent(
        source: NormalizedBookSource,
        inputURL: String,
        maxPageCount: Int,
        nextChapterURL: String?,
        chapterTitle: String?,
        book: [String: String]
    ) async throws -> (ChapterContentModel, SourceRunReport) {
        throw Self.unusedError()
    }

    func runChapterReviews(
        source: NormalizedBookSource,
        chapterURL: String,
        title: String?,
        nextChapterURL: String?
    ) async throws -> ([LegadoChapterReviewItem], SourceRunReport) {
        throw Self.unusedError()
    }
}
