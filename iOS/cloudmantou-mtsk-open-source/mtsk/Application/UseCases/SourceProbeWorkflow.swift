import Foundation

/// Snapshot of one book. Never resolve the source again halfway through a probe.
/// Direct ++ / -- debug commands intentionally have no upstream book or chapter.
struct SourceProbeCatalog {
    let url: String
    let book: [String: String]
    let itemKind: String?
    let detailURLs: [String?]

    init(url: String, book: [String: String] = [:], itemKind: String? = nil, detailURLs: [String?] = []) {
        self.url = url
        self.book = SourceReadingWorkflow.catalogContext(book, chapterListURL: url)
        self.itemKind = itemKind
        self.detailURLs = detailURLs
    }

    func firstRequest(in readable: [ChapterItem]) -> SourceChapterRequest? {
        guard let first = readable.first else { return nil }
        var context = book
        first.applyChapterURLs(to: &context, fallback: book["bookUrl"])
        if context["infoHtml"] == nil { context["infoHtml"] = context["tocHtml"] }
        return SourceChapterRequest(url: first.url, next: readable.dropFirst().first?.url,
                                    title: first.title, book: context, variables: first.ruleVariables)
    }
}

extension SourceReadingWorkflow {
    /// An HTTP refusal is not evidence of a broken rule. The interactive runner
    /// observes login challenges itself and still needs the original response.
    private func checkProbeStatus(_ report: SourceRunReport) throws {
        if let status = report.responseStatusCode, [401, 403, 429].contains(status) {
            throw ReaderError.sourceBlocked("HTTP \(status)，访问受限")
        }
    }

    func probeSearch(source: StoredSource, keyword: String) async throws -> ([SearchBookItem], SourceRunReport) {
        let output = try await search(source: source.normalized, keyword: keyword)
        try checkProbeStatus(output.1)
        return output
    }

    func probeDiscovery(source: StoredSource, category: String,
                        action: NormalizedSourceAction? = nil) async throws -> ([SearchBookItem], SourceRunReport) {
        let output = try await discovery(source: source.normalized, category: category, actionOverride: action)
        try checkProbeStatus(output.1)
        return output
    }

    func probeDetail(source: StoredSource, url: String, item: SearchBookItem?) async throws
        -> (catalog: SourceProbeCatalog, detail: BookDetailModel, report: SourceRunReport) {
        var search = SourceProbeBookContext.search(item)
        search["bookUrl"] = trimmedNonEmptyString(url)
        search["url"] = search["bookUrl"]
        let (detail, report) = try await detail(source: source, sourceID: source.alias, url: url, book: search,
                                                purpose: .probe)
        try checkProbeStatus(report)
        // Prefer the final URL after redirects. The original link is the last resort for
        // rules that parse both detail and catalog from the same document.
        let resolved = preferredChapterListURL(for: detail)
        let toc = resolved.isEmpty ? url.trimmingCharacters(in: .whitespacesAndNewlines) : resolved
        var context = SourceProbeBookContext.catalog(search, detail: detail, chapterListURL: toc)
        context["tocHtml"] = trimmedNonEmptyString(detail.tocHtml)
        let catalog = SourceProbeCatalog(url: toc, book: context, itemKind: item?.sourceType, detailURLs: [url, detail.url])
        return (catalog, detail, report)
    }

    func probeCatalog(source: StoredSource, context: SourceProbeCatalog) async throws -> ([ChapterItem], SourceRunReport) {
        let (chapters, report) = try await catalog(source: source, url: context.url, book: context.book)
        try checkProbeStatus(report)
        return (chapters.filter { !$0.isVolume && trimmedNonEmptyString($0.url) != nil }, report)
    }

    func probeChapter(source: StoredSource, context: SourceProbeCatalog?,
                      request: SourceChapterRequest) async throws -> (SourceChapterResponse, Bool) {
        try Task.checkCancellation()
        let runtimeKind = await BookRuntimeKindStore.shared.automaticSourceType(
            sourceID: source.alias, urls: (context?.detailURLs ?? []) + [context?.url]
        )
        let declared = normalizedSourceType(context?.itemKind)
        let itemKind = trimmedNonEmptyString(context?.itemKind) != nil && isKnownCanonicalSourceType(declared)
            ? BookSourceKind(stringValue: declared).stringValue : nil
        let kind = runtimeKind ?? itemKind ?? source.normalized.sourceType
        let response: SourceChapterResponse
        // Reading can resolve inline images; a check only needs the manifest. Avoid
        // TaskLocal.withValue on iOS 16, as in the existing batch checker.
        if #available(iOS 17.0, *) {
            let decode = BookContentModeDetector.normalizedReadingKind(fromString: kind) != .comic
            response = try await ChapterContentManifestOptions.$decodeInlineImages.withValue(decode) {
                try await chapter(source: source, request: request, sourceID: source.alias)
            }
        } else {
            response = try await chapter(source: source, request: request, sourceID: source.alias)
        }
        try checkProbeStatus(response.report)
        let readable = SourceChapterResponse.isReadable(response.content, report: response.report,
                                                       chapterURL: response.url, expectedKind: kind,
                                                       nativeXBS: source.format == .xiangse)
        return (response, readable)
    }
}
