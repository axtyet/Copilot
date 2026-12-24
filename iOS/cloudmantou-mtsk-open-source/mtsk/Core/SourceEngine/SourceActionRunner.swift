//
//  SourceActionRunner.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Foundation

enum LegadoSiteHostMatcher {
    static func isSameSite(_ lhs: String, _ rhs: String) -> Bool {
        let left = normalized(lhs)
        let right = normalized(rhs)
        guard !left.isEmpty, !right.isEmpty else { return false }
        return left == right
            || left.hasSuffix("." + right)
            || right.hasSuffix("." + left)
    }

    private static func normalized(_ host: String) -> String {
        host.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
            .lowercased()
    }
}

struct SourceActionRunner: SourceActionRunning, LegadoChapterRuleVariableCarrying, BatchContentSourceActionRunning {
    private let environment: AppEnvironment
    private let requestBuilder: RequestBuilder
    private let responseLoader: ResponseLoader
    private let parserExecutor: ParserExecutor
    private let responseRuleExecutor: ResponseRuleExecutor
    private let urlNormalizer: URLNormalizer
    private let pageGuard: PageGuard
    private let contentCleaner: ContentCleaner
    private let logger: AppLogger
    private let legadoRunner: LegadoSourceActionRunner

    init(
        environment: AppEnvironment,
        requestBuilder: RequestBuilder,
        responseLoader: ResponseLoader,
        parserExecutor: ParserExecutor,
        javaScriptRuntime: JSRuntime,
        urlNormalizer: URLNormalizer,
        pageGuard: PageGuard,
        contentCleaner: ContentCleaner,
        logger: AppLogger
    ) {
        self.environment = environment
        self.requestBuilder = requestBuilder
        self.responseLoader = responseLoader
        self.parserExecutor = parserExecutor
        self.responseRuleExecutor = ResponseRuleExecutor(javaScriptRuntime: javaScriptRuntime)
        self.urlNormalizer = urlNormalizer
        self.pageGuard = pageGuard
        self.contentCleaner = contentCleaner
        self.logger = logger
        self.legadoRunner = LegadoSourceActionRunner(
            responseLoader: responseLoader,
            htmlXPathParser: parserExecutor.htmlXPathParser,
            jsonPathParser: parserExecutor.jsonPathParser,
            javaScriptRuntime: javaScriptRuntime,
            urlNormalizer: urlNormalizer,
            pageGuard: pageGuard,
            contentCleaner: contentCleaner,
            logger: logger
        )
    }

    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) {
        try await SourceSearchExecutor.run(
            legadoRunner: legadoRunner,
            source: source,
            keyword: keyword,
            page: page
        )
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
        try await SourceBookWorldExecutor.run(
            legadoRunner: legadoRunner,
            source: source,
            category: category,
            filterKey: filterKey,
            filterValue: filterValue,
            extraFilters: extraFilters,
            actionOverride: actionOverride,
            pageIndex: pageIndex
        )
    }

    func runBookDetail(
        source: NormalizedBookSource,
        inputURL: String,
        book: [String: String]
    ) async throws -> (BookDetailModel, SourceRunReport) {
        try await SourceBookDetailExecutor.run(
            legadoRunner: legadoRunner,
            source: source,
            inputURL: inputURL,
            book: book
        )
    }

    func runChapterList(
        source: NormalizedBookSource,
        inputURL: String,
        book: [String: String],
        runPreUpdateJs: Bool
    ) async throws -> ([ChapterItem], SourceRunReport) {
        try await SourceChapterListExecutor.run(
            legadoRunner: legadoRunner,
            source: source,
            inputURL: inputURL,
            book: book,
            runPreUpdateJs: runPreUpdateJs,
            legacyHandler: runLegacyChapterList(source:inputURL:)
        )
    }

    @MainActor
    private func runLegacyChapterList(source: NormalizedBookSource, inputURL: String) async throws -> ([ChapterItem], SourceRunReport) {
        let started = Date()
        logger.log("[chapterList] start: source=\(source.alias), inputURL=\(inputURL), requestInfo=\(source.chapterList.requestInfo.prefix(120)), list=\(source.chapterList.list ?? "nil")", category: "engine")
        let configuredMaxPages = Int(source.chapterList.moreKeys["maxPage"] ?? "") ?? 30
        let maxPages = min(max(configuredMaxPages, 1), 300)
        let wallClockBudgetSeconds: TimeInterval = 8
        let hasExplicitMaxPage = (source.chapterList.moreKeys["maxPage"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty == false
        var pageURL = inputURL
        var visited: Set<String> = []
        var dedupURLs = Set<String>()
        var items: [ChapterItem] = []
        var runtimeEngine: RuntimeEngine = .http
        var requestPageIndex = 1
        let requestInfoUsesPageIndex = chapterListRequestUsesPagination(source.chapterList.requestInfo)
        let declaredPageSize = max(intValue(for: "pageSize", in: source.chapterList.moreKeys) ?? 0, 0)
        var truncatedByBudget = false
        var truncatedByPageCap = false
        var partialError: String?
        var implicitNextFollowCount = 0
        var expectedBookID = chapterListBookID(from: inputURL)
        var retriedOnSourceHost = false
        var entryAttemptedRequestURLs: [String] = []
        var entryExecutedRequestURL: String?
        var entryFinalResponseURL: String?
        let canonicalChapterHost = URLComponents(string: inputURL)?.host?.lowercased()
        let implicitNextFollowCap: Int
        if hasExplicitMaxPage {
            implicitNextFollowCap = min(maxPages, 60)
        } else if requestInfoUsesPageIndex {
            implicitNextFollowCap = 20
        } else {
            implicitNextFollowCap = 3
        }

        for pageNum in 0 ..< maxPages {
            try Task.checkCancellation()
            if visited.contains(pageURL) { break }
            if !items.isEmpty, Date().timeIntervalSince(started) >= wallClockBudgetSeconds {
                truncatedByBudget = true
                logger.log("[chapterList] stop by wall-clock budget after \(visited.count) pages and \(items.count) chapters", category: "engine")
                break
            }
            visited.insert(pageURL)
            let previousCount = items.count

            do {
                let runtimeParams = RuleRuntimeParams(
                    pageIndex: requestPageIndex,
                    queryInfo: QueryInfo(
                        url: pageURL,
                        extra: [
                            "url": pageURL,
                            "detailUrl": entryFinalResponseURL ?? inputURL
                        ]
                    )
                )
                let request = try await requestBuilder.build(
                    action: source.chapterList,
                    source: source,
                    params: runtimeParams,
                    result: pageURL
                )
                if entryExecutedRequestURL == nil {
                    appendAttemptedRequestURL(request.url, to: &entryAttemptedRequestURLs)
                }
                logger.log("[chapterList] page \(pageNum) request url=\(request.url.prefix(200))", category: "engine")
                let (response, records) = try await loadRecordsWithFallback(
                    request: request,
                    action: source.chapterList,
                    runtimeParams: runtimeParams
                )
                let controlledRecords = applyRecordControls(records, action: source.chapterList, pageIndex: requestPageIndex)
                try enforceSuccessRuleIfNeeded(
                    action: source.chapterList,
                    response: response,
                    runtimeParams: runtimeParams,
                    records: controlledRecords,
                    fields: nil
                )
                runtimeEngine = response.runtimeEngine
                if entryExecutedRequestURL == nil {
                    entryExecutedRequestURL = request.url
                    entryFinalResponseURL = response.finalURL
                }
                if expectedBookID == nil {
                    expectedBookID = chapterListBookID(from: response.finalURL)
                        ?? chapterListBookID(from: request.url)
                }
                logger.log("[chapterList] page \(pageNum) parsed records=\(controlledRecords.count), engine=\(response.runtimeEngine), finalURL=\(response.finalURL.prefix(120))", category: "engine")

                var skipped = 0
                var skippedBookID = 0
                var skipSamples: [String] = []
                var pageRecordURLs = Set<String>()
                for fields in controlledRecords {
                    var title = firstNonEmpty(
                        fields,
                        keys: ["title", "bookName", "name", "chapterTitle", "chapterName", "text"]
                    ) ?? ""
                    var rawURL = firstNonEmpty(
                        fields,
                        keys: ["url", "detailUrl", "href", "link", "chapterUrl", "chapter_url"]
                    ) ?? ""
                    if (title.isEmpty || rawURL.isEmpty),
                       let rawHTML = fields["__rawHTML"],
                       let recovered = recoverChapterEntry(from: rawHTML) {
                        if title.isEmpty {
                            title = recovered.title
                        }
                        if rawURL.isEmpty {
                            rawURL = recovered.url
                        }
                    }
                    guard !title.isEmpty, var chapterURL = urlNormalizer.absoluteURL(base: response.finalURL, path: rawURL) else {
                        skipped += 1
                        if skipSamples.count < 3 {
                            skipSamples.append("missing title/url title='\(title.prefix(40))' rawURL='\(rawURL.prefix(120))'")
                        }
                        continue
                    }
                    if let canonicalChapterHost {
                        chapterURL = canonicalizeChapterURLHost(chapterURL, preferredHost: canonicalChapterHost)
                    }
                    guard !isLikelyNavigationChapterEntry(title: title, url: chapterURL) else {
                        skipped += 1
                        if skipSamples.count < 3 {
                            skipSamples.append("navigation title='\(title.prefix(40))' url='\(chapterURL.prefix(120))'")
                        }
                        continue
                    }
                    guard isLikelyChapterContentEntry(title: title, url: chapterURL) else {
                        skipped += 1
                        if skipSamples.count < 3 {
                            skipSamples.append("non-chapter title='\(title.prefix(40))' url='\(chapterURL.prefix(120))'")
                        }
                        continue
                    }
                    if let expectedBookID,
                       let chapterBookID = chapterListBookID(from: chapterURL),
                       chapterBookID != expectedBookID {
                        skipped += 1
                        skippedBookID += 1
                        if skipSamples.count < 3 {
                            skipSamples.append("bookId-mismatch title='\(title.prefix(40))' url='\(chapterURL.prefix(120))'")
                        }
                        continue
                    }
                    let normalizedChapterURL = normalizedURLString(chapterURL)
                    pageRecordURLs.insert(normalizedChapterURL)
                    guard dedupURLs.insert(normalizedChapterURL).inserted else { continue }
                    items.append(
                        ChapterItem(
                            sourceID: source.alias,
                            title: title,
                            url: chapterURL,
                            detailUrl: entryFinalResponseURL ?? response.finalURL,
                            index: items.count
                        )
                    )
                    if expectedBookID == nil {
                        expectedBookID = chapterListBookID(from: chapterURL)
                    }
                }
                if skipped > 0 {
                    logger.log("[chapterList] page \(pageNum) skipped \(skipped) records (invalid or navigation entries)", category: "engine")
                    for sample in skipSamples {
                        logger.log("[chapterList] page \(pageNum) skip sample: \(sample)", category: "engine")
                    }
                }
                if skippedBookID > 0, let expectedBookID {
                    logger.log("[chapterList] page \(pageNum) skipped \(skippedBookID) records by same-book guard (bookID=\(expectedBookID))", category: "engine")
                }
                if !items.isEmpty, pageNum == 0 {
                    logger.log("[chapterList] first chapters: \(items.prefix(3).map { "[\($0.title)] → \($0.url.prefix(80))" }.joined(separator: ", "))", category: "engine")
                }

                let appendedCount = items.count - previousCount

                // 目录分页：优先复用当前响应解析，避免同页重复请求。
                let pageFields = (try? parserExecutor.parseFields(
                    response: response,
                    action: source.chapterList,
                    runtimeParams: runtimeParams
                )) ?? [:]
                if let rawNext = pageFields["nextPageUrl"],
                   let absoluteNext = urlNormalizer.absoluteURL(base: response.finalURL, path: rawNext),
                   !pageRecordURLs.contains(normalizedURLString(absoluteNext)),
                   !absoluteNext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   !visited.contains(absoluteNext),
                   (expectedBookID == nil
                       || chapterListBookID(from: absoluteNext) == nil
                       || chapterListBookID(from: absoluteNext) == expectedBookID),
                   shouldFollowChapterListNextPage(
                       currentURL: response.finalURL,
                       nextURL: absoluteNext,
                       pageRecordURLs: pageRecordURLs,
                       appendedCount: appendedCount
                   ) {
                    if declaredPageSize > 0, appendedCount > 0, appendedCount < declaredPageSize {
                        break
                    }
                    if implicitNextFollowCount >= implicitNextFollowCap {
                        truncatedByPageCap = true
                        logger.log("[chapterList] stop by implicit page cap \(implicitNextFollowCap), chapters=\(items.count)", category: "engine")
                        break
                    }
                    implicitNextFollowCount += 1
                    pageURL = absoluteNext
                    requestPageIndex += 1
                } else if requestInfoUsesPageIndex {
                    let hasMoreByPageSize: Bool
                    if declaredPageSize > 0 {
                        hasMoreByPageSize = appendedCount >= declaredPageSize
                    } else {
                        hasMoreByPageSize = appendedCount > 0
                    }
                    if !hasMoreByPageSize {
                        break
                    }
                    requestPageIndex += 1
                } else {
                    break
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let errorSummary = error.localizedDescription
                if !retriedOnSourceHost,
                   items.isEmpty,
                   isRecoverableNetworkError(error),
                   let remapped = remapURLToSourceHost(currentURL: pageURL, sourceURL: source.sourceUrl),
                   remapped != pageURL,
                   !visited.contains(remapped) {
                    retriedOnSourceHost = true
                    logger.log(
                        "[chapterList] page \(pageNum) failed on '\(pageURL.prefix(120))', retry with source host '\(remapped.prefix(120))'",
                        category: "engine"
                    )
                    pageURL = remapped
                    continue
                }
                if !items.isEmpty {
                    partialError = errorSummary
                    logger.log("[chapterList] page \(pageNum) failed after partial success, keep \(items.count) chapters: \(errorSummary)", category: "engine")
                    break
                }
                logger.log("[chapterList] page \(pageNum) failed before any chapter: \(errorSummary)", category: "engine")
                throw error
            }
        }

        items = ChapterListOrderNormalizer.normalizeDescendingOnly(items)

        let reportMessage: String = {
            var segments = ["chapters=\(items.count)", "pages=\(visited.count)"]
            if truncatedByBudget { segments.append("partial=timeout-budget") }
            if truncatedByPageCap { segments.append("partial=page-cap") }
            if let partialError, !partialError.isEmpty { segments.append("partial=error:\(partialError)") }
            return segments.joined(separator: ", ")
        }()
        return (
            items,
            report(
                source: source,
                actionID: source.chapterList.actionID,
                requestURL: inputURL,
                executedRequestURL: entryExecutedRequestURL,
                finalResponseURL: entryFinalResponseURL,
                attemptedRequestURLs: entryAttemptedRequestURLs.count > 1 ? entryAttemptedRequestURLs : nil,
                success: true,
                runtimeEngine: runtimeEngine,
                message: reportMessage,
                started: started
            )
        )
    }

    func runChapterContent(
        source: NormalizedBookSource,
        inputURL: String,
        maxPageCount: Int,
        nextChapterURL: String?,
        chapterTitle: String?,
        book: [String: String]
    ) async throws -> (ChapterContentModel, SourceRunReport) {
        try await runChapterContent(
            source: source,
            inputURL: inputURL,
            maxPageCount: maxPageCount,
            nextChapterURL: nextChapterURL,
            chapterTitle: chapterTitle,
            book: book,
            chapterVariables: [:]
        )
    }

    func runChapterContent(
        source: NormalizedBookSource,
        inputURL: String,
        maxPageCount: Int,
        nextChapterURL: String?,
        chapterTitle: String?,
        book: [String: String],
        chapterVariables: [String: String]
    ) async throws -> (ChapterContentModel, SourceRunReport) {
        try await SourceChapterContentExecutor.run(
            legadoRunner: legadoRunner,
            source: source,
            inputURL: inputURL,
            maxPageCount: maxPageCount,
            nextChapterURL: nextChapterURL,
            chapterTitle: chapterTitle,
            book: book,
            chapterVariables: chapterVariables,
            legacyHandler: runLegacyChapterContent(source:inputURL:maxPageCount:nextChapterURL:)
        )
    }

    func runChapterReviews(
        source: NormalizedBookSource,
        chapterURL: String,
        title: String? = nil,
        nextChapterURL: String? = nil
    ) async throws -> ([LegadoChapterReviewItem], SourceRunReport) {
        try await legadoRunner.runChapterReviews(
            source: source,
            chapterURL: chapterURL,
            title: title,
            nextChapterURL: nextChapterURL
        )
    }

    func runBatchContent(
        source: NormalizedBookSource,
        book: [String: String],
        chapters: [ChapterItem],
        batchContext: BatchContentContext?
    ) async throws -> ([ChapterItem], SourceRunReport) {
        try await legadoRunner.runBatchContent(
            source: source,
            book: book,
            chapters: chapters,
            batchContext: batchContext
        )
    }

    @MainActor
    private func runLegacyChapterContent(
        source: NormalizedBookSource,
        inputURL: String,
        maxPageCount: Int,
        nextChapterURL: String?
    ) async throws -> (ChapterContentModel, SourceRunReport) {
        let started = Date()
        logger.log("[chapterContent] start: source=\(source.alias), inputURL=\(inputURL), requestInfo=\(source.chapterContent.requestInfo.prefix(120))", category: "engine")
        let configuredMaxPages = Int(source.chapterContent.moreKeys["maxPage"] ?? "")
        let callerMaxPages = max(maxPageCount, 1)
        let effectiveMaxPages: Int = {
            if let configuredMaxPages {
                return min(max(configuredMaxPages, 1), callerMaxPages, 100)
            }
            return min(callerMaxPages, 100)
        }()
        var pageURL = inputURL
        var visited: Set<String> = []
        var title: String?
        var rawSegments: [String] = []
        var lastResponseURL: String?
        var nextPage: String?
        var runtimeEngine: RuntimeEngine = .http
        var requestPageIndex = 1
        var entryAttemptedRequestURLs: [String] = []
        var entryExecutedRequestURL: String?
        var entryFinalResponseURL: String?

        for pageNum in 0 ..< effectiveMaxPages {
            try Task.checkCancellation()
            if visited.contains(pageURL) { break }
            visited.insert(pageURL)

            var requestURLForPage = pageURL
            var retriedSameURL = false
            var retriedOnSourceHost = false
            var shouldStopPaging = false
            var contentRequestRetryCount = 0

            while true {
                guard contentRequestRetryCount <= 2 else {
                    throw ReaderError.networkFailure("章节请求重试次数过多：\(requestURLForPage)")
                }
                let runtimeParams = RuleRuntimeParams(
                    pageIndex: requestPageIndex,
                    queryInfo: QueryInfo(url: requestURLForPage, extra: ["url": requestURLForPage, "detailUrl": requestURLForPage]),
                    responseURL: lastResponseURL,
                    lastResponse: LastResponseInfo(nextPageUrl: nextPage)
                )
                let request: RequestDescriptor
                do {
                    request = try await requestBuilder.build(
                        action: source.chapterContent,
                        source: source,
                        params: runtimeParams,
                        result: requestURLForPage
                    )
                } catch {
                    logger.log("[chapterContent] requestBuilder.build failed page \(pageNum): \(error)", category: "engine")
                    throw error
                }
                if entryExecutedRequestURL == nil {
                    appendAttemptedRequestURL(request.url, to: &entryAttemptedRequestURLs)
                }
                logger.log("[chapterContent] page \(pageNum) request url=\(request.url.prefix(200))", category: "engine")

                do {
                    let (response, fields) = try await loadFieldsWithFallback(
                        request: request,
                        action: source.chapterContent,
                        runtimeParams: runtimeParams
                    )
                    try enforceSuccessRuleIfNeeded(
                        action: source.chapterContent,
                        response: response,
                        runtimeParams: runtimeParams,
                        records: nil,
                        fields: fields
                    )
                    runtimeEngine = response.runtimeEngine
                    if entryExecutedRequestURL == nil {
                        entryExecutedRequestURL = request.url
                        entryFinalResponseURL = response.finalURL
                    }
                    let contentLen = (fields["content"] ?? "").count
                    logger.log("[chapterContent] page \(pageNum) fields=\(fields.keys.sorted()), contentLen=\(contentLen), engine=\(response.runtimeEngine)", category: "engine")
                    if title == nil {
                        title = fields["title"]
                    }
                    if let content = fields["content"], !content.isEmpty {
                        rawSegments.append(content)
                    }
                    lastResponseURL = response.finalURL

                    if let rawNext = fields["nextPageUrl"],
                       let absoluteNext = urlNormalizer.absoluteURL(base: response.finalURL, path: rawNext),
                       ChapterPaginationPolicy(pageGuard: pageGuard, urlNormalizer: urlNormalizer).allows(
                           currentURL: response.finalURL,
                           candidateURL: absoluteNext,
                           responseURL: response.finalURL,
                           nextChapterURL: nextChapterURL
                       ) {
                        nextPage = absoluteNext
                        pageURL = absoluteNext
                        requestPageIndex += 1
                    } else {
                        nextPage = nil
                    }
                    break
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    let errorSummary = error.localizedDescription
                    if isRecoverableNetworkError(error) {
                        if !retriedOnSourceHost,
                           let remapped = remapURLToSourceHost(currentURL: requestURLForPage, sourceURL: source.sourceUrl),
                           remapped != requestURLForPage,
                           !visited.contains(remapped) {
                            retriedOnSourceHost = true
                            contentRequestRetryCount += 1
                            requestURLForPage = remapped
                            pageURL = remapped
                            logger.log(
                                "[chapterContent] page \(pageNum) failed on '\(request.url.prefix(120))', retry with source host '\(remapped.prefix(120))'",
                                category: "engine"
                            )
                            continue
                        }
                        if !retriedSameURL {
                            retriedSameURL = true
                            contentRequestRetryCount += 1
                            logger.log(
                                "[chapterContent] page \(pageNum) transient network error, retry '\(request.url.prefix(120))'",
                                category: "engine"
                            )
                            continue
                        }
                    }

                    if !rawSegments.isEmpty {
                        logger.log(
                            "[chapterContent] page \(pageNum) failed after partial content, stop paging: \(errorSummary)",
                            category: "engine"
                        )
                        nextPage = nil
                        shouldStopPaging = true
                        break
                    }

                    logger.log("[chapterContent] page \(pageNum) failed before any content: \(errorSummary)", category: "engine")
                    throw error
                }
            }

            if shouldStopPaging || nextPage == nil {
                break
            }
        }

        let rawContent = rawSegments.joined(separator: "\n")
        let cleanContent = LegadoContentPostProcessor.applyGlobalReplaceRules(contentCleaner.clean(html: rawContent))
        let content = ChapterContentModel(
            sourceID: source.alias,
            title: title,
            rawContent: rawContent,
            cleanContent: cleanContent,
            nextPageUrl: nextPage,
            finalURL: lastResponseURL
        )
        logger.log("chapter loaded \(inputURL)", category: "reader")
        return (
            content,
            report(
                source: source,
                actionID: source.chapterContent.actionID,
                requestURL: inputURL,
                executedRequestURL: entryExecutedRequestURL,
                finalResponseURL: entryFinalResponseURL,
                attemptedRequestURLs: entryAttemptedRequestURLs.count > 1 ? entryAttemptedRequestURLs : nil,
                success: true,
                runtimeEngine: runtimeEngine,
                message: "segments=\(rawSegments.count), pages=\(visited.count)",
                started: started
            )
        )
    }

    private func report(
        source: NormalizedBookSource,
        actionID: String,
        requestURL: String?,
        executedRequestURL: String? = nil,
        finalResponseURL: String? = nil,
        attemptedRequestURLs: [String]? = nil,
        success: Bool,
        runtimeEngine: RuntimeEngine,
        message: String?,
        started: Date
    ) -> SourceRunReport {
        SourceRunReport(
            sourceID: source.alias,
            sourceName: source.sourceName,
            actionID: actionID,
            success: success,
            runtimeEngine: runtimeEngine.rawValue,
            requestURL: requestURL,
            executedRequestURL: executedRequestURL,
            finalResponseURL: finalResponseURL,
            attemptedRequestURLs: attemptedRequestURLs,
            resolvedSourceAlias: source.alias,
            message: message,
            elapsedMs: Int(Date().timeIntervalSince(started) * 1_000)
        )
    }

    private func appendAttemptedRequestURL(_ rawURL: String, to urls: inout [String]) {
        let normalized = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        guard urls.last != normalized else { return }
        urls.append(normalized)
    }

    private func firstNonEmpty(_ fields: [String: String], keys: [String]) -> String? {
        for key in keys {
            if let value = fields[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private func chapterListRequestUsesPagination(_ requestInfo: String) -> Bool {
        let lower = requestInfo.lowercased()
        return lower.contains("pageindex")
            || lower.contains("%@page")
            || lower.contains("{{page}}")
            || lower.contains("{page}")
            || lower.contains("%@offset")
            || lower.contains("offset")
    }

    private func isSameSiteHost(_ lhs: String, _ rhs: String) -> Bool {
        LegadoSiteHostMatcher.isSameSite(lhs, rhs)
    }

    private func shouldFollowChapterListNextPage(
        currentURL: String,
        nextURL: String,
        pageRecordURLs: Set<String>,
        appendedCount: Int
    ) -> Bool {
        // 没有新增章节时不继续翻页，避免被导航页 next 链接拖入长循环。
        guard appendedCount > 0 else { return false }
        guard
            let current = URLComponents(string: currentURL),
            let next = URLComponents(string: nextURL)
        else {
            return false
        }
        if let currentHost = current.host?.lowercased(),
           let nextHost = next.host?.lowercased(),
           currentHost != nextHost {
            return false
        }
        if normalizedURLWithoutFragment(current) == normalizedURLWithoutFragment(next) {
            return false
        }
        if pageRecordURLs.contains(normalizedURLWithoutFragment(next)) {
            return false
        }
        if isLikelyChapterContentURL(next) {
            return false
        }
        if !isLikelyChapterListPaginationURL(current: current, next: next) {
            return false
        }
        return true
    }

    private func normalizedURLString(_ rawURL: String) -> String {
        guard var components = URLComponents(string: rawURL) else {
            return rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        components.fragment = nil
        if let items = components.queryItems, !items.isEmpty {
            components.queryItems = items.sorted { lhs, rhs in
                if lhs.name == rhs.name {
                    return (lhs.value ?? "") < (rhs.value ?? "")
                }
                return lhs.name < rhs.name
            }
        }
        return (components.url?.absoluteString ?? rawURL).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func normalizedURLWithoutFragment(_ components: URLComponents) -> String {
        return normalizedURLString(components.url?.absoluteString ?? "")
    }

    private func isLikelyChapterListPaginationURL(current: URLComponents, next: URLComponents) -> Bool {
        if hasIncreasingPageQuery(current: current, next: next) {
            return true
        }

        let currentPath = current.path.lowercased()
        let nextPath = next.path.lowercased()
        let paginationTokens = ["list", "catalog", "chapterlist", "mulu", "menu", "dir", "directory", "page"]
        if paginationTokens.contains(where: { nextPath.contains($0) }) {
            return true
        }

        if nextPath.range(of: #"(?:list|catalog|chapter|mulu|dir)[/_-]?\d+\.html$"#, options: .regularExpression) != nil {
            return true
        }
        if nextPath.range(of: #"/index[_-]?\d+\.html$"#, options: .regularExpression) != nil {
            return true
        }
        if nextPath.range(of: #"/page/\d+/?$"#, options: .regularExpression) != nil {
            return true
        }

        // 允许 list/catalog 页常见的同路径 query 翻页。
        if currentPath == nextPath,
           paginationTokens.contains(where: { currentPath.contains($0) }),
           current.query != next.query {
            return true
        }

        return false
    }

    private func hasIncreasingPageQuery(current: URLComponents, next: URLComponents) -> Bool {
        let pageKeys = ["page", "p", "pg", "pn", "pageindex", "page_index", "pageno", "curpage"]
        let currentQuery = (current.queryItems ?? []).reduce(into: [String: String]()) { partial, item in
            partial[item.name.lowercased()] = item.value ?? ""
        }
        let nextQuery = (next.queryItems ?? []).reduce(into: [String: String]()) { partial, item in
            partial[item.name.lowercased()] = item.value ?? ""
        }
        for key in pageKeys {
            guard let nextRaw = nextQuery[key], let nextValue = Int(nextRaw) else { continue }
            let currentValue = Int(currentQuery[key] ?? "") ?? 0
            if nextValue > currentValue {
                return true
            }
        }
        return false
    }

    private func isLikelyChapterContentURL(_ components: URLComponents) -> Bool {
        let path = components.path.lowercased()
        let chapterPathPatterns = [
            #"/\d+(?:_\d+)?\.html$"#,
            #"/\d+/\d+(?:_\d+)?\.html$"#,
            #"/book/\d+/\d+(?:_\d+)?\.html$"#,
            #"/novel/\d+/\d+(?:_\d+)?\.html$"#
        ]
        for pattern in chapterPathPatterns {
            if path.range(of: pattern, options: .regularExpression) != nil {
                return true
            }
        }
        let chapterKeys = Set(["chapterid", "chapter_id", "cid", "chapter", "readid"])
        for item in components.queryItems ?? [] {
            let key = item.name.lowercased()
            if chapterKeys.contains(key),
               let value = item.value?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                return true
            }
        }
        return false
    }

    private func isLikelyNavigationChapterEntry(title: String, url: String) -> Bool {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerURL = url.lowercased()
        if trimmedTitle.isEmpty {
            return true
        }

        let hasChapterOrdinalPrefix = trimmedTitle.range(
            of: #"^第\s*[零〇一二三四五六七八九十百千万两\d]+\s*[章节回卷话集部篇]"#,
            options: .regularExpression
        ) != nil
        if hasChapterOrdinalPrefix,
           let components = URLComponents(string: url),
           isLikelyChapterContentURL(components) {
            return false
        }

        let exactNavigationTitles: Set<String> = [
            "上一页", "下一页", "上页", "下页", "首页", "目录", "章节目录",
            "上一章", "下一章", "上一节", "下一节", "章节列表", "全部章节",
            "首章", "末章", "尾页", "返回", "prev", "next", "back", "home"
        ]
        if exactNavigationTitles.contains(trimmedTitle) {
            return true
        }

        let fuzzyNavigationTokens = [
            "上一页", "下一页", "上页", "下页", "目录", "章节目录",
            "章节列表", "全部章节", "prev", "next", "back", "home"
        ]
        if !hasChapterOrdinalPrefix,
           fuzzyNavigationTokens.contains(where: { trimmedTitle.contains($0) }) {
            return true
        }
        if trimmedTitle.range(of: #"^(第)?\d{1,4}页$"#, options: .regularExpression) != nil {
            return true
        }
        if trimmedTitle.range(of: #"^\[?\d{1,4}\]?$"#, options: .regularExpression) != nil,
           let components = URLComponents(string: url),
           !isLikelyChapterContentURL(components) {
            return true
        }
        if lowerURL.contains("javascript:") || lowerURL.hasSuffix("#") {
            return true
        }
        if lowerURL.contains("/index") || lowerURL.hasSuffix("/index.html") {
            return true
        }
        return false
    }

    private func isLikelyChapterContentEntry(title: String, url: String) -> Bool {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmedTitle.isEmpty else { return false }
        if isLikelyNavigationChapterEntry(title: title, url: url) {
            return false
        }

        let chapterTokens = [
            "第", "章", "节", "回", "卷", "话", "集", "部", "篇",
            "序章", "楔子", "番外", "终章", "尾声", "完结",
            "chapter", "part", "prologue", "epilogue"
        ]
        if chapterTokens.contains(where: { trimmedTitle.contains($0.lowercased()) }) {
            return true
        }
        if let first = trimmedTitle.first, first.isNumber {
            return true
        }
        if trimmedTitle.range(of: #"^第\s*[零〇一二三四五六七八九十百千万两\d]+\s*[章节回卷话集部篇]"#, options: .regularExpression) != nil {
            return true
        }

        let lowerURL = url.lowercased()
        if lowerURL.range(of: #"/\d+(?:_\d+)?\.(?:html|htm)(?:\?|$)"#, options: .regularExpression) != nil {
            return true
        }
        if lowerURL.contains("/chapter") || lowerURL.contains("/read") {
            return true
        }
        if (2 ... 40).contains(trimmedTitle.count),
           lowerURL.contains(".html") || lowerURL.contains(".htm") {
            return true
        }
        return false
    }

    private func chapterListBookID(from rawURL: String) -> String? {
        guard let components = URLComponents(string: rawURL) else {
            return nil
        }
        let pathParts = components.path
            .lowercased()
            .split(separator: "/")
            .map(String.init)
        if let first = pathParts.first, first.allSatisfy(\.isNumber) {
            return first
        }
        if pathParts.count >= 2,
           (pathParts[0] == "book" || pathParts[0] == "novel"),
           pathParts[1].allSatisfy(\.isNumber) {
            return pathParts[1]
        }

        let queryItems = components.queryItems ?? []
        let bookKeys = Set(["bookid", "book_id", "bid", "book"])
        for item in queryItems {
            let key = item.name.lowercased()
            guard bookKeys.contains(key),
                  let value = item.value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty,
                  value.allSatisfy(\.isNumber)
            else {
                continue
            }
            return value
        }
        return nil
    }

    private func recoverChapterEntry(from rawHTML: String) -> (title: String, url: String)? {
        guard !rawHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let pattern = #"<a[^>]*href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>"#
        guard
            let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
            let match = regex.firstMatch(in: rawHTML, range: NSRange(rawHTML.startIndex..., in: rawHTML)),
            let hrefRange = Range(match.range(at: 1), in: rawHTML),
            let textRange = Range(match.range(at: 2), in: rawHTML)
        else {
            return nil
        }
        let href = rawHTML[hrefRange].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !href.isEmpty else { return nil }
        let innerText = String(rawHTML[textRange])
        let strippedText = innerText.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        let title = strippedText
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        return (title: title, url: href)
    }

    private func canonicalizeChapterURLHost(_ rawURL: String, preferredHost: String) -> String {
        guard
            var components = URLComponents(string: rawURL),
            let host = components.host?.lowercased(),
            isSameSiteHost(host, preferredHost),
            host != preferredHost
        else {
            return rawURL
        }
        components.host = preferredHost
        return components.url?.absoluteString ?? rawURL
    }

    private func isRecoverableNetworkError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            let recoverableCodes: Set<Int> = [
                NSURLErrorTimedOut,
                NSURLErrorCannotFindHost,
                NSURLErrorCannotConnectToHost,
                NSURLErrorNetworkConnectionLost,
                NSURLErrorDNSLookupFailed
            ]
            if recoverableCodes.contains(nsError.code) {
                return true
            }
        }
        return false
    }

    private func remapURLToSourceHost(currentURL: String, sourceURL: String) -> String? {
        guard
            var current = URLComponents(string: currentURL),
            let source = URLComponents(string: sourceURL),
            let currentHost = current.host?.lowercased(),
            let sourceHost = source.host?.lowercased(),
            isSameSiteHost(currentHost, sourceHost),
            currentHost != sourceHost
        else {
            return nil
        }
        current.scheme = source.scheme ?? current.scheme
        current.host = source.host
        current.port = source.port
        return current.url?.absoluteString
    }

    @MainActor
    private func loadRecordsWithFallback(
        request: RequestDescriptor,
        action: NormalizedSourceAction,
        runtimeParams: RuleRuntimeParams?
    ) async throws -> (LoadedResponse, [[String: String]]) {
        let parserParams = runtimeParamsWithRequestURL(runtimeParams, requestURL: request.url)
        let response: LoadedResponse
        do {
            response = try await responseLoader.load(request)
        } catch {
            let shouldRetry = !request.useWebView && shouldRetryWithWebView(error, request: request)
            logger.log("[loadRecords] network failed url=\(request.url.prefix(120)): \(error), willRetryWebView=\(shouldRetry)", category: "engine")
            guard shouldRetry else {
                throw error
            }
            logger.log("[loadRecords] network fallback retrying with WebView…", category: "engine")
            let fallbackRequest = Self.webViewFallbackRequest(from: request)
            let fallbackResponse = try await responseLoader.load(fallbackRequest)
            let preparedFallbackResponse = try responseRuleExecutor.apply(
                response: fallbackResponse,
                action: action,
                runtimeParams: parserParams
            )
            let filteredFallbackResponse = try applySourceRegexIfNeeded(preparedFallbackResponse, regex: fallbackRequest.sourceRegex)
            let fallbackRecords = try parserExecutor.parseRecords(response: filteredFallbackResponse, action: action, runtimeParams: parserParams)
            logger.log("[loadRecords] network fallback parsed \(fallbackRecords.count) records", category: "engine")
            return (filteredFallbackResponse, fallbackRecords)
        }
        logger.log("[loadRecords] loaded url=\(response.finalURL.prefix(120)), status=\(response.statusCode ?? -1), textLen=\(response.text?.count ?? 0)", category: "engine")
        do {
            let preparedResponse = try responseRuleExecutor.apply(
                response: response,
                action: action,
                runtimeParams: parserParams
            )
            let filteredResponse = try applySourceRegexIfNeeded(preparedResponse, regex: request.sourceRegex)
            let records = try parserExecutor.parseRecords(response: filteredResponse, action: action, runtimeParams: parserParams)
            logger.log("[loadRecords] parsed \(records.count) records", category: "engine")
            return (filteredResponse, records)
        } catch {
            let shouldRetry = !request.useWebView && shouldRetryWithWebView(error, request: request)
            logger.log("[loadRecords] parse failed: \(error), willRetryWebView=\(shouldRetry)", category: "engine")
            guard shouldRetry else {
                throw error
            }
            logger.log("[loadRecords] retrying with WebView…", category: "engine")
            let fallbackRequest = Self.webViewFallbackRequest(from: request)
            let fallbackResponse = try await responseLoader.load(fallbackRequest)
            logger.log("[loadRecords] webview loaded textLen=\(fallbackResponse.text?.count ?? 0)", category: "engine")
            let preparedFallbackResponse = try responseRuleExecutor.apply(
                response: fallbackResponse,
                action: action,
                runtimeParams: parserParams
            )
            let filteredFallbackResponse = try applySourceRegexIfNeeded(preparedFallbackResponse, regex: fallbackRequest.sourceRegex)
            let fallbackRecords = try parserExecutor.parseRecords(response: filteredFallbackResponse, action: action, runtimeParams: parserParams)
            logger.log("[loadRecords] webview parsed \(fallbackRecords.count) records", category: "engine")
            return (filteredFallbackResponse, fallbackRecords)
        }
    }

    @MainActor
    private func loadFieldsWithFallback(
        request: RequestDescriptor,
        action: NormalizedSourceAction,
        runtimeParams: RuleRuntimeParams?
    ) async throws -> (LoadedResponse, [String: String]) {
        let parserParams = runtimeParamsWithRequestURL(runtimeParams, requestURL: request.url)
        let response: LoadedResponse
        do {
            response = try await responseLoader.load(request)
        } catch {
            let shouldRetry = !request.useWebView && shouldRetryWithWebView(error, request: request)
            logger.log("[loadFields] network failed url=\(request.url.prefix(120)): \(error), willRetryWebView=\(shouldRetry)", category: "engine")
            guard shouldRetry else {
                throw error
            }
            logger.log("[loadFields] network fallback retrying with WebView…", category: "engine")
            let fallbackRequest = Self.webViewFallbackRequest(from: request)
            let fallbackResponse = try await responseLoader.load(fallbackRequest)
            let preparedFallbackResponse = try responseRuleExecutor.apply(
                response: fallbackResponse,
                action: action,
                runtimeParams: parserParams
            )
            let filteredFallbackResponse = try applySourceRegexIfNeeded(preparedFallbackResponse, regex: fallbackRequest.sourceRegex)
            let rawFallbackFields = try parserExecutor.parseFields(response: filteredFallbackResponse, action: action, runtimeParams: parserParams)
            let fallbackFields = applyFieldControls(rawFallbackFields, action: action)
            logger.log("[loadFields] network fallback parsed fields=\(fallbackFields.keys.sorted())", category: "engine")
            return (filteredFallbackResponse, fallbackFields)
        }
        logger.log("[loadFields] loaded url=\(response.finalURL.prefix(120)), status=\(response.statusCode ?? -1), textLen=\(response.text?.count ?? 0)", category: "engine")
        do {
            let preparedResponse = try responseRuleExecutor.apply(
                response: response,
                action: action,
                runtimeParams: parserParams
            )
            let filteredResponse = try applySourceRegexIfNeeded(preparedResponse, regex: request.sourceRegex)
            let rawFields = try parserExecutor.parseFields(response: filteredResponse, action: action, runtimeParams: parserParams)
            let fields = applyFieldControls(rawFields, action: action)
            logger.log("[loadFields] parsed fields=\(fields.keys.sorted())", category: "engine")
            return (filteredResponse, fields)
        } catch {
            let shouldRetry = !request.useWebView && shouldRetryWithWebView(error, request: request)
            logger.log("[loadFields] parse failed: \(error), willRetryWebView=\(shouldRetry)", category: "engine")
            guard shouldRetry else {
                throw error
            }
            logger.log("[loadFields] retrying with WebView…", category: "engine")
            let fallbackRequest = Self.webViewFallbackRequest(from: request)
            let fallbackResponse = try await responseLoader.load(fallbackRequest)
            logger.log("[loadFields] webview loaded textLen=\(fallbackResponse.text?.count ?? 0)", category: "engine")
            let preparedFallbackResponse = try responseRuleExecutor.apply(
                response: fallbackResponse,
                action: action,
                runtimeParams: parserParams
            )
            let filteredFallbackResponse = try applySourceRegexIfNeeded(preparedFallbackResponse, regex: fallbackRequest.sourceRegex)
            let rawFallbackFields = try parserExecutor.parseFields(response: filteredFallbackResponse, action: action, runtimeParams: parserParams)
            let fallbackFields = applyFieldControls(rawFallbackFields, action: action)
            logger.log("[loadFields] webview parsed fields=\(fallbackFields.keys.sorted())", category: "engine")
            return (filteredFallbackResponse, fallbackFields)
        }
    }

    /// Keeps the request's cookie owner but not its `sourceConcurrencyKey`:
    /// the WebView fallback has never been a rate-limited AnalyzeURL request.
    static func webViewFallbackRequest(from request: RequestDescriptor) -> RequestDescriptor {
        RequestDescriptor(
            url: request.url,
            method: request.method,
            headers: request.headers,
            queryItems: request.queryItems,
            bodyParams: request.bodyParams,
            bodyData: request.bodyData,
            uploadType: request.uploadType,
            uploadServerID: request.uploadServerID,
            uploadOrigin: request.uploadOrigin,
            multipartBodyParams: request.multipartBodyParams,
            multipartFileFields: request.multipartFileFields,
            multipartFileRequestFields: request.multipartFileRequestFields,
            charset: request.charset,
            retryCount: request.retryCount,
            forbidCookie: request.forbidCookie,
            forbidCache: request.forbidCache,
            allowsInsecureSSL: request.allowsInsecureSSL,
            cacheTime: request.cacheTime,
            sourceRegex: request.sourceRegex,
            useWebView: true,
            webViewHTML: request.webViewHTML,
            webViewJs: request.webViewJs?.isEmpty == false ? request.webViewJs : "document.documentElement.outerHTML",
            webViewJsDelay: max(request.webViewJsDelay, 0.5),
            webViewSkipUrls: request.webViewSkipUrls,
            webViewSkipUrlsUnless: request.webViewSkipUrlsUnless,
            webViewFinishOnCommit: request.webViewFinishOnCommit,
            cookieOwnerKey: request.resolvedCookieOwnerKey,
            debugStage: request.debugStage,
            proxy: request.proxy
        )
    }

    private func shouldRetryWithWebView(_ error: Error, request: RequestDescriptor) -> Bool {
        if case ReaderError.jsTimeout = error {
            return false
        }
        if request.url.lowercased().contains("/api/") {
            // API-first：避免解析失败后盲目切 WebView。
            return false
        }
        let message: String
        if case let ReaderError.parserFailure(details) = error {
            message = details
        } else if case let ReaderError.networkFailure(details) = error {
            message = details
        } else {
            message = error.localizedDescription
        }
        let lower = message.lowercased()
        let isHTTP403 = lower.contains("http 403")
        if isHTTP403, request.method != .get {
            return false
        }
        return lower.contains("list 未匹配")
            || lower.contains("缺少 content")
            || lower.contains("xpath")
            || lower.contains("html 响应为空")
            || lower.contains("json 响应无法解析")
            || lower.contains("解析规则不匹配")
            || lower.contains("书源返回为空")
            || lower.contains("无法解码")
            || lower.contains("list 不能为空")
            || lower.contains("validconfig")
            || lower.contains("decrypt")
            || isHTTP403
            || lower.contains("network connection was lost")
            || lower.contains("not connected to internet")
            || lower.contains("could not be found")
            || lower.contains("dns")
            || lower.contains("timed out")
            || lower.contains("cannot connect")
            || lower.contains("书源请求失败（-1005")
            || lower.contains("书源请求失败（-1003")
    }

    private func applySourceRegexIfNeeded(_ response: LoadedResponse, regex: String?) throws -> LoadedResponse {
        guard let regex, !regex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return response
        }
        guard let text = response.text, !text.isEmpty else {
            throw ReaderError.parserFailure("sourceRegex 生效失败：响应为空")
        }
        guard let expression = try? NSRegularExpression(pattern: regex, options: [.dotMatchesLineSeparators]) else {
            throw ReaderError.parserFailure("sourceRegex 无效：\(regex)")
        }
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        guard let match = expression.firstMatch(in: text, options: [], range: range) else {
            throw ReaderError.parserFailure("sourceRegex 未匹配到内容")
        }
        let captureRange = match.numberOfRanges > 1 ? match.range(at: 1) : match.range(at: 0)
        guard let swiftRange = Range(captureRange, in: text) else {
            throw ReaderError.parserFailure("sourceRegex 匹配内容不可读取")
        }
        let extracted = String(text[swiftRange])
        return LoadedResponse(
            finalURL: response.finalURL,
            statusCode: response.statusCode,
            headers: response.headers,
            rawData: Data(extracted.utf8),
            text: extracted,
            runtimeEngine: response.runtimeEngine
        )
    }

    private func applyRecordControls(
        _ records: [[String: String]],
        action: NormalizedSourceAction,
        pageIndex: Int
    ) -> [[String: String]] {
        var output = records.map { applyFieldControls($0, action: action) }

        let skipCount = max(intValue(for: "skipCount", in: action.moreKeys) ?? 0, 0)
        if pageIndex <= 1, skipCount > 0, skipCount < output.count {
            output.removeFirst(skipCount)
        } else if pageIndex <= 1, skipCount >= output.count {
            output.removeAll()
        }

        let pageSize = max(intValue(for: "pageSize", in: action.moreKeys) ?? 0, 0)
        if pageSize > 0, output.count > pageSize {
            output = Array(output.prefix(pageSize))
        }
        return output
    }

    private func applyFieldControls(
        _ fields: [String: String],
        action: NormalizedSourceAction
    ) -> [String: String] {
        var mutable = fields
        let declaredKeys = fieldListValue(for: "removeHtmlKeys", in: action.moreKeys)
        let dynamicKeys = parseFieldList(mutable["removeHtmlKeys"])
        let targets = Set((declaredKeys + dynamicKeys).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        if !targets.isEmpty {
            for key in targets {
                guard let value = mutable[key], !value.isEmpty else { continue }
                mutable[key] = contentCleaner.clean(html: value)
            }
        }
        mutable.removeValue(forKey: "removeHtmlKeys")
        return mutable
    }

    private func intValue(for key: String, in dictionary: [String: String]) -> Int? {
        guard let raw = dictionary[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return Int(raw)
    }

    private func fieldListValue(for key: String, in dictionary: [String: String]) -> [String] {
        parseFieldList(dictionary[key])
    }

    private func parseFieldList(_ raw: String?) -> [String] {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return []
        }
        if let data = raw.data(using: .utf8),
           let array = try? JSONSerialization.jsonObject(with: data) as? [Any] {
            return array.compactMap { value -> String? in
                let text = String(describing: value).trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
        }
        return raw
            .replacingOccurrences(of: "|", with: ",")
            .replacingOccurrences(of: ";", with: ",")
            .replacingOccurrences(of: "\n", with: ",")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func runtimeParamsWithRequestURL(_ params: RuleRuntimeParams?, requestURL: String) -> RuleRuntimeParams? {
        guard let params else { return nil }
        let query = params.queryInfo ?? QueryInfo(url: requestURL, extra: ["url": requestURL])
        let mergedExtra = query.extra.merging(["url": requestURL]) { current, _ in current }
        let mergedQuery = QueryInfo(
            url: query.url ?? requestURL,
            title: query.title,
            extra: mergedExtra
        )
        return RuleRuntimeParams(
            keyWord: params.keyWord,
            pageIndex: params.pageIndex,
            filters: params.filters,
            filterEntry: params.filterEntry,
            queryInfo: mergedQuery,
            responseURL: params.responseURL,
            lastResponse: params.lastResponse
        )
    }

    private func enforceSuccessRuleIfNeeded(
        action: NormalizedSourceAction,
        response: LoadedResponse,
        runtimeParams: RuleRuntimeParams?,
        records: [[String: String]]?,
        fields: [String: String]?
    ) throws {
        guard let rawRule = action.success?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawRule.isEmpty else {
            return
        }

        if let containsToken = rawRule.removingPrefixIfPresent("contains:") {
            guard response.text?.contains(containsToken) == true else {
                throw ReaderError.parserFailure("\(action.actionID).success contains 规则未通过：\(containsToken)")
            }
            return
        }
        if let regexPattern = rawRule.removingPrefixIfPresent("regex:") {
            let text = response.text ?? ""
            let range = NSRange(text.startIndex ..< text.endIndex, in: text)
            let regex = try NSRegularExpression(pattern: regexPattern, options: [.dotMatchesLineSeparators])
            guard regex.firstMatch(in: text, options: [], range: range) != nil else {
                throw ReaderError.parserFailure("\(action.actionID).success regex 规则未通过：\(regexPattern)")
            }
            return
        }

        if let fields, let directValue = fields[rawRule], isTruthySuccessValue(directValue) {
            return
        }
        if let records, rawRule.lowercased() == "recordsnotempty", !records.isEmpty {
            return
        }

        let probeValue = try probeSuccessRuleValue(
            rule: rawRule,
            action: action,
            response: response,
            runtimeParams: runtimeParams
        )
        if let probeValue, isTruthySuccessValue(probeValue) {
            return
        }

        throw ReaderError.parserFailure("\(action.actionID).success 规则未通过：\(rawRule)")
    }

    private func probeSuccessRuleValue(
        rule: String,
        action: NormalizedSourceAction,
        response: LoadedResponse,
        runtimeParams: RuleRuntimeParams?
    ) throws -> String? {
        let trimmedRule = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRule.isEmpty else { return nil }

        var candidates = [trimmedRule]
        if isBareRuleKey(trimmedRule) {
            candidates.append("$.\(trimmedRule)")
        }

        for candidate in candidates {
            let probeAction = successProbeAction(from: action, rule: candidate)
            if let value = try? parserExecutor.parseFields(
                response: response,
                action: probeAction,
                runtimeParams: runtimeParams
            )["title"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private func successProbeAction(from action: NormalizedSourceAction, rule: String) -> NormalizedSourceAction {
        NormalizedSourceAction(
            actionID: "successProbe",
            parserID: action.parserID,
            host: action.host,
            httpHeaders: action.httpHeaders,
            validConfig: nil,
            success: nil,
            responseFormatType: action.responseFormatType,
            responseDecryptType: action.responseDecryptType,
            jsParser: nil,
            requestInfo: action.requestInfo,
            list: nil,
            bookName: nil,
            title: rule,
            detailUrl: nil,
            url: nil,
            author: nil,
            cover: nil,
            desc: nil,
            cat: nil,
            status: nil,
            lastChapterTitle: nil,
            updateTime: nil,
            chapterListUrl: nil,
            content: nil,
            nextPageUrl: nil,
            moreKeys: action.moreKeys
        )
    }

    private func isTruthySuccessValue(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let normalized = trimmed.lowercased()
        let falseSet: Set<String> = [
            "0", "false", "no", "nil", "null", "undefined", "[]", "{}", "fail", "error", "blocked"
        ]
        return !falseSet.contains(normalized)
    }

    private func isBareRuleKey(_ rule: String) -> Bool {
        let invalidCharacters = CharacterSet(charactersIn: "./@:$[](){}|<>?=!\\")
        return rule.rangeOfCharacter(from: invalidCharacters) == nil
    }
}

private extension String {
    var nonBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func removingPrefixIfPresent(_ prefix: String) -> String? {
        guard lowercased().hasPrefix(prefix.lowercased()) else {
            return nil
        }
        let value = dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
