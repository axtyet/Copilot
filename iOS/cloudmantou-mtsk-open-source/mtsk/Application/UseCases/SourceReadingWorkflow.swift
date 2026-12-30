import Foundation

/// The source owns its parser and transport. The caller owns scheduling, login observation,
/// presentation, persistence and the choice of how many stages to run.
struct SourceReadingWorkflow {
    private let runner: SourceActionRunning
    let contentProcessor: ContentProcessor
    private let cacheRepository: CacheRepositoryProtocol?
    private let pageLimit: Int

    init(runner: SourceActionRunning, environment: AppEnvironment = .current,
         cacheRepository: CacheRepositoryProtocol? = nil, contentCleaner: ContentCleaner = ContentCleaner()) {
        self.runner = runner
        self.pageLimit = environment.maxChapterPageCount
        self.cacheRepository = cacheRepository
        self.contentProcessor = ContentProcessor(contentCleaner: contentCleaner)
    }

    func search(source: NormalizedBookSource, keyword: String, page: Int = 1,
                usesXBSKeywordPrefilter: Bool = true) async throws -> ([SearchBookItem], SourceRunReport) {
        try Task.checkCancellation()
        func run() async throws -> ([SearchBookItem], SourceRunReport) {
            try await runner.runSearch(source: source, keyword: keyword, page: page,
                                       usesXBSKeywordPrefilter: usesXBSKeywordPrefilter)
        }
        let output: ([SearchBookItem], SourceRunReport)
        // iOS 16.0–16.3 TaskLocal.withValue 崩溃，旧系统只通过普通参数传递过滤策略。
        if #available(iOS 17.0, *) {
            output = try await XBSSearchKeywordFilter.$isEnabled.withValue(usesXBSKeywordPrefilter) {
                try await run()
            }
        } else {
            output = try await run()
        }
        try Task.checkCancellation()
        return output
    }

    func discovery(source: NormalizedBookSource, category: String, filterKey: String? = nil,
                   filterValue: String? = nil, extraFilters: [String: String] = [:],
                   actionOverride: NormalizedSourceAction? = nil, pageIndex: Int = 1) async throws
        -> ([SearchBookItem], SourceRunReport) {
        try Task.checkCancellation()
        let output = try await runner.runBookWorld(
            source: source, category: category, filterKey: filterKey, filterValue: filterValue,
            extraFilters: extraFilters, actionOverride: actionOverride, pageIndex: pageIndex
        )
        try Task.checkCancellation()
        return output
    }

    enum DetailPurpose {
        case reading   // Record request options for subsequent bookshelf and history visits.
        case probe     // Preserve parser state for the immediately following catalog request.
        case preview   // Statistics only. Do not populate the detail runtime cache.
    }

    @MainActor
    func detail(source: StoredSource, sourceID: String, url detailURL: String, book: [String: String],
                purpose: DetailPurpose) async throws -> (BookDetailModel, SourceRunReport) {
        try Task.checkCancellation()
        var resolvedBook = book
        // 聚合源的 data 桥详情地址带请求选项（如 `data:detailsUrl;base64,…,{"type":"susan"}`）。
        // 书架、历史等入口只剩去掉选项的展示地址；补回记录过的完整请求地址，否则响应不按十六进制返回，
        // 详情脚本 `hexDecodeToString(result)` 得到空串并抛 JSON Parse error: Unexpected EOF。
        let requestURL = Self.effectiveRequestURL(sourceID: sourceID, detailURL: detailURL, book: book)
        if let requestURL {
            if trimmedNonEmptyString(resolvedBook["detailRequestUrl"]) == nil {
                resolvedBook["detailRequestUrl"] = requestURL
            }
            if purpose == .reading {
                DetailRequestURLStore.shared.record(sourceID: sourceID, detailURL: detailURL, requestURL: requestURL)
            }
        }
        let output: (BookDetailModel, SourceRunReport)
        if purpose != .preview {
            output = try await runner.runBookDetail(
                source: source.normalized,
                inputURL: detailURL,
                book: resolvedBook
            )
        } else {
            // 发现页「数据」只读详情统计：不把每本排行作品的详情塞进目录/类型运行时缓存。
            output = try await LegadoSourceActionRunner.$skipsDetailRuntimeCaching.withValue(true) {
                try await runner.runBookDetail(
                    source: source.normalized,
                    inputURL: detailURL,
                    book: resolvedBook
                )
            }
        }
        try Task.checkCancellation()
        if let requestURL, purpose == .reading {
            // 详情响应可能重定向到最终地址，最终地址同样可按同一请求地址补回选项。
            DetailRequestURLStore.shared.record(sourceID: sourceID, detailURL: output.0.url, requestURL: requestURL)
        }
        return output
    }

    @MainActor
    private static func effectiveRequestURL(
        sourceID: String,
        detailURL: String,
        book: [String: String]
    ) -> String? {
        if let explicit = trimmedNonEmptyString(book["detailRequestUrl"]) {
            return explicit
        }
        let trimmedDetail = detailURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let (urlPart, options) = LegadoURLOptionSplitter.splitRawURLOptions(trimmedDetail)
        if options != nil {
            return trimmedDetail
        }
        let display = urlPart.trimmingCharacters(in: .whitespacesAndNewlines)
        return DetailRequestURLStore.shared.requestURL(
            sourceID: sourceID,
            detailURL: display.isEmpty ? trimmedDetail : display
        )
    }

    static func normalizedCatalog(_ chapters: [ChapterItem], url: String) -> [ChapterItem] {
        ChapterListPlausibility.filter(ReaderCatalogOrder.normalize(chapters), chapterListURL: url)
    }

    /// The same normalized context is also used for the reader's cache scope.
    func catalog(source: StoredSource, url: String, book: [String: String]) async throws -> ([ChapterItem], SourceRunReport) {
        try Task.checkCancellation()
        let (chapters, report) = try await runner.runChapterList(
            source: source.normalized, inputURL: url, book: book, runPreUpdateJs: true
        )
        try Task.checkCancellation()
        return (Self.normalizedCatalog(chapters, url: url), report)
    }

    static func catalogContext(
        _ bookContext: [String: String],
        chapterListURL: String
    ) -> [String: String] {
        var context = bookContext.reduce(into: [String: String]()) { result, pair in
            let value = pair.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return }
            result[pair.key] = value
        }
        let normalizedChapterListURL = chapterListURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if context["tocUrl"]?.isEmpty != false {
            context["tocUrl"] = normalizedChapterListURL
        }
        if context["chapterListUrl"]?.isEmpty != false {
            context["chapterListUrl"] = normalizedChapterListURL
        }
        if context["bookUrl"]?.isEmpty != false {
            context["bookUrl"] = context["url"] ?? normalizedChapterListURL
        }
        if context["url"]?.isEmpty != false {
            context["url"] = context["bookUrl"] ?? normalizedChapterListURL
        }
        return context.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func reviews(source: StoredSource, request: SourceChapterRequest, chapterIndex: Int = 0) async throws
        -> ([LegadoChapterReviewItem], SourceRunReport) {
        try Task.checkCancellation()
        let chapter = ParagraphReviewChapter(url: request.url, title: request.title ?? "", index: chapterIndex,
                                             book: request.book, variables: request.variables, nextChapterURL: request.next)
        let result = try await runner.runChapterReviews(source: source.normalized, chapter: chapter)
        try Task.checkCancellation()
        return result
    }

    func chapter(source: StoredSource, request: SourceChapterRequest, sourceID: String,
                 trace: ReaderOpeningTrace? = nil) async throws -> SourceChapterResponse {
        try Task.checkCancellation()
        let bookContext = request.book
        var effectiveBookContext = bookContext
        if effectiveBookContext["tocHtml"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            let lookupKeys = [
                request.bookURL,
                bookContext["chapterListUrl"],
                bookContext["tocUrl"],
                request.originalURL,
                request.url
            ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }

            var cachedHtml: String?
            for key in lookupKeys {
                if let memoryHtml = await ChapterListHTMLRuntimeStore.shared.get(sourceID: sourceID, chapterListURL: key) {
                    cachedHtml = memoryHtml
                    break
                }
                if let dbHtml = try? await cacheRepository?.chapterListTocHtml(sourceID: sourceID, chapterListURL: key),
                   !dbHtml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    cachedHtml = dbHtml
                    break
                }
            }
            trace?.mark("contentTocHtmlLookupFinished", count: cachedHtml == nil ? 0 : 1)
            if let cachedHtml {
                effectiveBookContext["tocHtml"] = cachedHtml
                if effectiveBookContext["infoHtml"] == nil {
                    effectiveBookContext["infoHtml"] = cachedHtml
                }
            }
        }
        try Task.checkCancellation()
        let (content, report) = try await runner.runChapterContent(
            source: source.normalized, inputURL: request.url, maxPageCount: pageLimit,
            nextChapterURL: request.next, chapterTitle: request.title, book: effectiveBookContext,
            chapterVariables: request.variables
        )
        try Task.checkCancellation()
        let isLegado = source.normalized.legadoSource != nil || source.source.legadoSource != nil
        return SourceChapterResponse(content: isLegado ? content : processedChapterContent(content),
                                     report: report, url: request.url, book: effectiveBookContext)
    }

    private func processedChapterContent(_ content: ChapterContentModel) -> ChapterContentModel {
        let processedCleanContent = contentProcessor.processCleanContent(content.cleanContent)
        guard processedCleanContent != content.cleanContent else {
            return content
        }
        return ChapterContentModel(
            sourceID: content.sourceID,
            title: content.title,
            rawContent: content.rawContent,
            cleanContent: processedCleanContent,
            nextPageUrl: content.nextPageUrl,
            finalURL: content.finalURL
        )
    }
}

struct SourceChapterRequest {
    let originalURL: String
    let url: String
    let next: String?
    let title: String?
    let book: [String: String]
    let variables: [String: String]

    var bookURL: String? {
        trimmedNonEmptyString(book["bookUrl"]) ?? trimmedNonEmptyString(book["bookURL"]) ?? trimmedNonEmptyString(book["url"])
    }

    init(url: String, next: String?, title: String?, book: [String: String], variables: [String: String]) {
        let normalizer = URLNormalizer()
        self.originalURL = url
        self.url = normalizer.repairOverEscapedPercentEncoding(url)
        self.next = next.map(normalizer.repairOverEscapedPercentEncoding)
        self.title = title
        self.book = book
        self.variables = variables
    }
}

struct SourceChapterResponse {
    let content: ChapterContentModel
    let report: SourceRunReport
    let url: String
    let book: [String: String]

    var textRejection: String? {
        ReadingDataHealth.chapterContentRejectionReason(cleanContent: content.cleanContent, requestedURL: url)
    }

    static func isReadable(
        _ content: ChapterContentModel,
        report: SourceRunReport? = nil,
        chapterURL: String,
        expectedKind: String,
        nativeXBS: Bool = false
    ) -> Bool {
        let kind = BookContentModeDetector.normalizedReadingKind(fromString: expectedKind)
        switch kind {
        case .audio, .video:
            // 与播放器使用相同的地址、选项与相对路径语义，检测时不发起播放请求。
            let syntax: XBSMediaContent.Syntax = nativeXBS && kind == .video ? .nativeXBS : .extended
            let raw = content.rawContent.isEmpty ? content.cleanContent : content.rawContent
            let candidates = kind == .audio ? [raw, content.cleanContent] : [raw]
            return candidates.contains { value in
                guard let item = XBSMediaContent.video(from: value, host: content.finalURL ?? chapterURL,
                                                       syntax: syntax) else { return false }
                return XBSMediaContent.playableURL(item.url) != nil
            }
        case .comic:
            if case .success(let images) = ComicImageListExtractor.extract(
                from: content.rawContent, chapterURL: content.finalURL ?? chapterURL
            ) {
                return images.contains { $0.originalReference != XBSMediaContent.unavailableComicReference }
            }
            return false
        default:
            if ReadingDataHealth.isReadableChapterContent(content, requestedURL: chapterURL) {
                return true
            }
            guard let detected = BookContentModeDetector.detect(
                content: content,
                chapterURL: chapterURL,
                report: report
            ) else {
                return false
            }
            switch detected {
            case .audio, .video:
                return true
            case .comic:
                if case .success(let images) = ComicImageListExtractor.extract(
                    from: content.rawContent, chapterURL: content.finalURL ?? chapterURL
                ) {
                    return images.contains { $0.originalReference != XBSMediaContent.unavailableComicReference }
                }
                return false
            case .text, .file:
                return false
            }
        }
    }
}
