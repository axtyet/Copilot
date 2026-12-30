import Foundation

/// 局域网漫画阅读：本地纯图 EPUB 与在线漫画共用一个会话服务。
/// 图片一律由手机侧产出最终字节（本地直接读文件、在线走解码管线并重新编码），
/// 书源地址、Cookie、解码脚本与请求上下文不离开手机。
/// 进度使用「章 + 章内页序号 + 页内比例」坐标，保存前经版本校验，冲突映射为 409。
@MainActor
final class LANComicReading {
    struct SavedProgress: Sendable {
        let revision: String
        let updatedAt: Date
    }

    struct LocalOpened: Sendable {
        let book: LocalBook
        let root: URL
        let pages: [LocalComicPages.Page]
    }

    struct OnlineOpened: Sendable {
        let summary: LANOnlineReading.Summary
        let launch: ComicLaunchContext
        let chapters: [ComicChapterDescriptor]
        let general: ReadingProgressEntry
        let locator: ComicReaderLocator?
    }

    private let online: LANOnlineReading
    private let assembly: ComicChapterAssembly
    private let pipeline: ComicImagePipeline
    private let comicProgress: SQLiteComicReadingProgressRepository
    private var localOpened: [String: LocalOpened] = [:]
    private var localCoverURLs: [String: URL] = [:]
    private var onlineOpened: [String: OnlineOpened] = [:]
    private var manifests: [String: ComicChapterManifest] = [:]
    private var bundles: [String: ComicImageSourceBundle] = [:]
    private var manifestOrder: [String] = []
    /// 网页展示尺寸上限：与原生阅读器一致，避免超大图撑爆内存与带宽。
    static let maxPixelDimension: CGFloat = 2048
    private static let manifestCacheLimit = 4
    private static let localPageBytesLimit = 32 * 1024 * 1024

    init(
        online: LANOnlineReading,
        assembly: ComicChapterAssembly,
        pipeline: ComicImagePipeline,
        comicProgress: SQLiteComicReadingProgressRepository
    ) {
        self.online = online
        self.assembly = assembly
        self.pipeline = pipeline
        self.comicProgress = comicProgress
    }

    /// 共享范围或会话结束时清空打开状态；页表与清单按需重建。
    func reset() {
        localOpened.removeAll()
        localCoverURLs.removeAll()
        onlineOpened.removeAll()
        manifests.removeAll()
        bundles.removeAll()
        manifestOrder.removeAll()
    }

    // MARK: - 版本摘要

    /// 漫画双表联合版本：位置行或通用书架行任一变化都必须改变版本。
    /// 网页端的 baseRevision 与事务内复核共用这一份摘要。
    nonisolated static func revision(locator: ComicReaderLocator?, general: ReadingProgressEntry?) -> String {
        var parts: [String] = ["comic"]
        if let locator {
            parts.append(contentsOf: [
                "\(locator.chapterIndex)", "\(locator.pageIndex)", "\(locator.progressInPage)",
                "\(locator.updatedAt.timeIntervalSince1970)", locator.chapterID, locator.chapterURL
            ])
        } else {
            parts.append("no-locator")
        }
        if let general {
            parts.append("\(general.updatedAt.timeIntervalSince1970)|\(general.offset)")
        } else {
            parts.append("no-general")
        }
        return LANReadingContent.digest(parts.joined(separator: "|"))
    }

    /// 本地漫画章节的页表版本：章节文件被替换或重新导入后旧坐标失效。
    static func localPagesRevision(book: LocalBook, index: Int, pages: [LocalComicPages.Page]) -> String {
        let names = pages.filter { $0.chapterIndex == index }.map { $0.url.lastPathComponent }
        return LANReadingContent.digest("local-comic|\(book.id)|\(book.importedAt.timeIntervalSince1970)|\(index)|\(names.joined(separator: "\u{1F}"))")
    }

    // MARK: - 本地漫画 EPUB

    func openLocal(publicID: String, book: LocalBook, root: URL) async throws -> LocalOpened {
        if let opened = localOpened[publicID], opened.book.id == book.id, !opened.pages.isEmpty { return opened }
        let contents = root.appendingPathComponent(book.id, isDirectory: true).appendingPathComponent("contents", isDirectory: true)
        // 页表扫描涉及逐章文件读取与宽高解析，放后台执行，避免阻塞主线程转场。
        let pages = await Task.detached(priority: .userInitiated) {
            LocalComicPages.pages(book, root: contents)
        }.value
        guard !pages.isEmpty else { throw LANReadingError.unavailable }
        let opened = LocalOpened(book: book, root: contents, pages: pages)
        localOpened[publicID] = opened
        return opened
    }

    func localCatalogPayload(publicID: String, book: LocalBook, pages: [LocalComicPages.Page], baseRevision: String) -> [String: Any] {
        let count = book.chapters.count
        let index = min(max(book.chapterIndex, 0), max(count - 1, 0))
        return ["id": publicID, "kind": "comic", "origin": "local", "format": "epub",
                "title": book.title, "author": book.author,
                "chapters": book.chapters.map(\.title),
                "resume": ["index": index,
                           "page": Self.localResumePage(pages: pages, chapter: index, progression: book.progression),
                           "fraction": min(max(book.comicPageOffset ?? 0, 0), 1)],
                "progressRevision": baseRevision, "writable": true, "network": false]
    }

    func localChapterPayload(book: LocalBook, pages: [LocalComicPages.Page], index: Int) throws -> [String: Any] {
        guard book.chapters.indices.contains(index) else { throw LANReadingError.missing }
        let inChapter = pages.filter { $0.chapterIndex == index }
        guard !inChapter.isEmpty else { throw LANReadingError.unavailable }
        let pageList = inChapter.enumerated().map { ["i": $0.offset, "ratio": Double($0.element.aspectRatio)] as [String: Any] }
        return ["index": index, "title": book.chapters[index].title, "total": book.chapters.count,
                "pages": pageList, "revision": Self.localPagesRevision(book: book, index: index, pages: pages),
                "pageCount": inChapter.count]
    }

    /// 本地漫画没有独立封面文件时，用首章第一页作封面。只读首章文件，
    /// 不建立整本页表；结果按会话缓存，书架反复刷新不重复扫盘。
    func localFirstPageCoverURL(publicID: String, book: LocalBook, root: URL) async -> URL? {
        if let cached = localCoverURLs[publicID] { return cached }
        guard let first = book.chapters.first else { return nil }
        let contents = root.appendingPathComponent(book.id, isDirectory: true).appendingPathComponent("contents", isDirectory: true)
        let url = await Task.detached(priority: .userInitiated) { () -> URL? in
            guard let scanned = LocalComicPages.scan(first.path, root: contents) else { return nil }
            return scanned.1.first
        }.value
        guard let url else { return nil }
        localCoverURLs[publicID] = url
        return url
    }

    func localPage(pages: [LocalComicPages.Page], index: Int, page: Int) async -> (Data, String)? {
        let inChapter = pages.filter { $0.chapterIndex == index }
        guard inChapter.indices.contains(page) else { return nil }
        let url = inChapter[page].url
        let data = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url) }.value
        guard let data, !data.isEmpty, data.count <= Self.localPageBytesLimit else { return nil }
        let mime: String
        switch url.pathExtension.lowercased() {
        case "png": mime = "image/png"
        case "jpg", "jpeg": mime = "image/jpeg"
        case "webp": mime = "image/webp"
        case "gif": mime = "image/gif"
        case "avif": mime = "image/avif"
        default: mime = "application/octet-stream"
        }
        return (data, mime)
    }

    /// 章内页序号 → 章内进度，与原生保存路径（savedPosition）同一换算。
    static func localProgression(pages: [LocalComicPages.Page], index: Int, page: Int) throws -> Double {
        let inChapter = pages.filter { $0.chapterIndex == index }
        guard inChapter.indices.contains(page) else { throw LANReadingError.invalid }
        return inChapter.count > 1 ? Double(page) / Double(inChapter.count - 1) : 0
    }

    /// 已存进度 → 章内页序号（恢复用，与 restoredPage 同一语义）。
    static func localResumePage(pages: [LocalComicPages.Page], chapter: Int, progression: Double) -> Int {
        let global = LocalComicPages.restoredPage(in: pages, chapter: chapter, progression: progression)
        let inChapter = pages.filter { $0.chapterIndex == chapter }
        guard let first = inChapter.first else { return 0 }
        return min(max(global - first.id, 0), max(inChapter.count - 1, 0))
    }

    // MARK: - 在线漫画

    func openOnline(publicID: String, summary: LANOnlineReading.Summary) async throws -> OnlineOpened {
        if let opened = onlineOpened[publicID], opened.summary.bookID == summary.bookID { return opened }
        let opened = try await online.open(summary, allowNetwork: true)
        let sourceID = ReadingDataHealth.sourceID(from: summary.bookID)
        let bookURL = ReadingDataHealth.detailURL(from: summary.bookID)
        // 目录序号统一按展示顺序重排，保证网页端下标与描述符下标一致。
        let descriptors = opened.chapters.enumerated().map { offset, chapter in
            ComicChapterDescriptor(index: offset, id: chapter.id, url: chapter.url, title: chapter.title,
                bookURL: chapter.bookUrl ?? bookURL, tocURL: chapter.baseUrl ?? chapter.detailUrl,
                ruleVariables: chapter.ruleVariables)
        }
        let launch = ComicLaunchContext(bookID: summary.bookID, title: summary.title, author: summary.author,
            coverURL: nil, sourceID: sourceID, bookURL: bookURL, tocURL: nil, chapters: descriptors)
        let locator = try? await comicProgress.fetch(bookID: summary.bookID)
        let value = OnlineOpened(summary: summary, launch: launch, chapters: descriptors,
                                 general: opened.progress, locator: locator)
        onlineOpened[publicID] = value
        return value
    }

    func onlineCatalogPayload(publicID: String, opened: OnlineOpened) -> [String: Any] {
        let count = opened.chapters.count
        let storedChapter = opened.locator?.chapterIndex ?? opened.general.locator?.chapterIndex ?? 0
        let index = min(max(storedChapter, 0), max(count - 1, 0))
        let page: Int
        let fraction: Double
        if let locator = opened.locator, locator.chapterIndex == index {
            page = max(locator.pageIndex, 0)
            fraction = min(max(Double(locator.progressInPage), 0), 1)
        } else {
            // 通用书架行的 offset 存页序号（SaveComicProgressUseCase 双写语义）。
            page = max(Int(opened.general.offset), 0)
            fraction = 0
        }
        return ["id": publicID, "kind": "comic", "origin": "online", "format": "online",
                "title": opened.summary.title, "author": opened.summary.author,
                "chapters": opened.chapters.map(\.title),
                "resume": ["index": index, "page": page, "fraction": fraction],
                "progressRevision": Self.revision(locator: opened.locator, general: opened.general),
                "writable": true, "network": true]
    }

    /// 取章节清单（命中缓存直接返回）；同时刷新图片源包，换源后自动跟随。
    @discardableResult
    func onlineChapter(publicID: String, opened: OnlineOpened, index: Int) async throws -> ComicChapterManifest {
        let key = Self.manifestKey(publicID, index)
        if let cached = manifests[key] { return cached }
        guard opened.chapters.indices.contains(index) else { throw LANReadingError.missing }
        let (manifest, bundle) = try await assembly.loadChapter(
            context: opened.launch, chapters: opened.chapters, chapterIndex: index)
        guard !manifest.pages.isEmpty else { throw LANReadingError.unavailable }
        manifests[key] = manifest
        bundles[publicID] = bundle
        manifestOrder.append(key)
        while manifestOrder.count > Self.manifestCacheLimit {
            manifests.removeValue(forKey: manifestOrder.removeFirst())
        }
        return manifest
    }

    func onlineChapterPayload(publicID: String, opened: OnlineOpened, index: Int, progressRevision: String) async throws -> [String: Any] {
        let manifest = try await onlineChapter(publicID: publicID, opened: opened, index: index)
        let title = opened.chapters.indices.contains(index) ? opened.chapters[index].title : manifest.title
        let pages = manifest.pages.enumerated().map { ["i": $0.offset] as [String: Any] }
        return ["index": index, "title": title, "total": opened.chapters.count,
                "pages": pages, "revision": manifest.revision, "pageCount": manifest.pages.count,
                "progressRevision": progressRevision]
    }

    func onlinePage(publicID: String, opened: OnlineOpened, index: Int, page: Int) async throws -> (Data, String) {
        let manifest = try await onlineChapter(publicID: publicID, opened: opened, index: index)
        guard manifest.pages.indices.contains(page) else { throw LANReadingError.invalid }
        guard let bundle = bundles[publicID] else { throw LANReadingError.invalid }
        let request = ComicImageLoadRequest.make(page: manifest.pages[page], manifest: manifest, bundle: bundle,
            maxPixelDimension: Self.maxPixelDimension, priority: .userInitiated)
        let data = try await pipeline.loadJPEGBytes(request)
        return (data, "image/jpeg")
    }

    /// 两表现值重新读取后的版本（打开后手机端可能又读过）。
    func currentRevision(bookID: String) async throws -> String {
        let locator = try? await comicProgress.fetch(bookID: bookID)
        let general = try await online.currentEntry(bookID: bookID)
        return Self.revision(locator: locator, general: general)
    }

    func saveOnline(publicID: String, opened: OnlineOpened, index: Int, page: Int, fraction: Double,
                    expectedRevision: String) async throws -> SavedProgress {
        guard opened.chapters.indices.contains(index), page >= 0 else { throw LANReadingError.invalid }
        let chapter = opened.chapters[index]
        let pageCount = manifests[Self.manifestKey(publicID, index)]?.pages.count ?? 0
        let locator = ComicReaderLocator(
            bookID: opened.summary.bookID,
            sourceID: ReadingDataHealth.sourceID(from: opened.summary.bookID),
            chapterID: chapter.id,
            chapterURL: chapter.url,
            chapterTitle: chapter.title,
            chapterIndex: index,
            pageIndex: page,
            pageCount: pageCount,
            progressInPage: Float(min(max(fraction, 0), 1)),
            mode: ComicReadingMode.scroll.rawValue,
            updatedAt: Date()
        )
        return try await Self.saveProgress(using: comicProgress, locator: locator, expectedRevision: expectedRevision)
    }

    /// 网页保存在线漫画进度：事务内复核两表版本后原子双写，手机新进度不会被覆盖。
    /// 通用书架行沿用现有文字 locator（与 SaveComicProgressUseCase 一致），offset 记页序号。
    @MainActor
    static func saveProgress(
        using comicProgress: SQLiteComicReadingProgressRepository,
        locator: ComicReaderLocator,
        expectedRevision: String
    ) async throws -> SavedProgress {
        let outcome = try await comicProgress.saveAtomic(
            locator: locator,
            generalProgress: { current in
                ReadingProgressEntry(bookID: current.bookID, bookTitle: current.bookTitle, author: current.author,
                    coverURL: current.coverURL, coverLocalPath: current.coverLocalPath,
                    chapterURL: locator.chapterURL, chapterTitle: locator.chapterTitle,
                    offset: Double(max(locator.pageIndex, 0)),
                    createdAt: current.createdAt,
                    updatedAt: max(locator.updatedAt, current.updatedAt.addingTimeInterval(0.001)),
                    locator: current.locator, isInBookshelf: true)
            },
            expectedRevision: expectedRevision,
            revision: { Self.revision(locator: $0, general: $1) }
        )
        switch outcome {
        case .saved(let savedLocator, let general):
            LastActualReadingStore.shared.record(bookID: savedLocator.bookID, sourceID: savedLocator.sourceID,
                mediaKind: "comic", isLocal: false, lastReadAt: savedLocator.updatedAt)
            return SavedProgress(revision: Self.revision(locator: savedLocator, general: general),
                                 updatedAt: savedLocator.updatedAt)
        case .conflict:
            throw LANReadingError.conflict
        case .missing:
            throw LANReadingError.missing
        }
    }

    private static func manifestKey(_ publicID: String, _ index: Int) -> String {
        publicID + "#" + String(index)
    }
}
