import Foundation

/// 单章装配：漫画章节清单 + 图片源包。原生漫画阅读器与局域网网页阅读共用同一份实现，
/// 每次调用重新解析书源，换源后自动跟随新源；Cookie 分区与鉴权作用域也共用同一算法，
/// 保证两处发出的图片请求命中同一缓存键。
@MainActor
struct ComicChapterAssembly {
    let sourceRepository: SourceRepositoryProtocol
    let cookieManager: CookieManager
    let fetchComicChapter: FetchComicChapterUseCase

    func loadChapter(
        context: ComicLaunchContext,
        chapters: [ComicChapterDescriptor],
        chapterIndex: Int,
        forceRefresh: Bool = false
    ) async throws -> (manifest: ComicChapterManifest, source: ComicImageSourceBundle) {
        guard let descriptor = chapters.first(where: { $0.index == chapterIndex }) else {
            throw ReaderError.sourceNotFound("chapter \(chapterIndex)")
        }
        let sortedChapters = chapters.sorted(by: { $0.index < $1.index })
        let nextChapterURL = sortedChapters.first(where: { $0.index > chapterIndex })?.url
        let bookContext = comicBookContext(
            context: context,
            bookURL: descriptor.bookURL,
            chapterListURL: descriptor.tocURL
        )

        let (manifest, _) = try await fetchComicChapter.execute(
            bookID: context.bookID,
            sourceID: context.sourceID,
            chapterID: descriptor.id,
            chapterURL: descriptor.url,
            chapterIndex: descriptor.index,
            title: descriptor.title,
            nextChapterURL: nextChapterURL,
            forceRefresh: forceRefresh,
            bookContext: bookContext,
            chapterVariables: descriptor.ruleVariables
        )
        let bundle = try await sourceBundle(context: context, bookContext: bookContext)
        return (manifest, bundle)
    }

    func sourceBundle(context: ComicLaunchContext, bookContext: [String: String] = [:]) async throws -> ComicImageSourceBundle {
        let stored = try await sourceRepository.resolveBookSource(alias: context.sourceID)
        let sourceHeaders = stored?.normalized.httpHeaders ?? [:]
        let sourceURL = stored?.normalized.sourceUrl ?? ""
        // 香色源按别名分区（`cookiePartitionKey`），Legado 源沿用 bookSourceUrl。
        let xbsCookieOwnerKey = stored.flatMap {
            SourceRuntimeEngine.isNativeXiangse($0.normalized.ruleEngine) ? $0.cookiePartitionKey : nil
        }
        let cookieOwnerKey = xbsCookieOwnerKey ?? stored?.normalized.legadoSource?.bookSourceUrl ?? sourceURL
        let cookies = cookieManager.jar(forSourceKey: cookieOwnerKey).getCookie(for: sourceURL)
        let cookieHeader = sourceHeaders.first { $0.key.caseInsensitiveCompare("cookie") == .orderedSame }?.value ?? ""
        let authHeader = sourceHeaders.first { $0.key.caseInsensitiveCompare("authorization") == .orderedSame }?.value ?? ""
        let authMaterial = "\(cookieHeader)#\(authHeader)#\(cookies)"
        let authScope: String
        let trimmedAuth = authMaterial.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        if !trimmedAuth.isEmpty {
            let hash = ComicImageCacheKey.hex(authMaterial)
            authScope = "\(context.sourceID)#\(hash.prefix(12))"
        } else {
            authScope = context.sourceID
        }
        return ComicImageSourceBundle(
            sourceHeaders: sourceHeaders,
            legadoSource: stored?.normalized.legadoSource,
            authScope: authScope,
            bookURL: context.bookURL,
            bookContext: bookContext,
            cookieOwnerKey: xbsCookieOwnerKey,
            usesNativeXBS: stored.map { SourceRuntimeEngine.isNativeXiangse($0.normalized.ruleEngine) } ?? false
        )
    }
}
