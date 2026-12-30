import Combine
import Foundation

/// App-wide state shared by the library tool and by individual book details.
@MainActor
final class DownloadManagementService: ObservableObject {
    @Published private(set) var inventory: [DownloadManagementSummary] = []
    @Published private(set) var catalogs: [DownloadManagementBook: DownloadManagementCatalog] = [:]
    @Published private(set) var jobs: [DownloadManagementBook: DownloadManagementJob] = [:]

    private let cache: SQLiteCacheRepository
    private let progress: SQLiteProgressRepository
    private let sources: SourceRepositoryProtocol
    private let manifestRepository: SQLiteComicManifestRepository
    private let stateRepository: SQLiteDownloadStateRepository
    private let fetchDetail: FetchBookDetailUseCase
    private let fetchCatalog: FetchChapterListUseCase
    private let fetchContent: FetchChapterContentUseCase
    private let assembly: ComicChapterAssembly
    private let pipeline: ComicImagePipeline
    private let offline: ComicOfflineManager

    private struct Directory {
        var detail: BookDetailModel?
        var chapters: [ChapterItem]
        var tocURL: String?
        var isComplete: Bool
    }

    private struct ComicPages {
        var pages: [(request: ComicImageLoadRequest, disk: ComicImagePipeline.DownloadDiskPage)] = []
        var isRunning = false
        var isComplete: Bool { !pages.isEmpty && pages.allSatisfy { $0.disk.isValid } }
        var isOffline: Bool { isComplete && pages.allSatisfy { $0.disk.file?.isOffline ?? true } }
    }

    private struct Entry {
        let item: DownloadManagementItem
        let url: String
        let updatedAt: Date
        let novel: [SQLiteCacheRepository.DownloadPayload]
        let comic: ComicPages?

        var payloads: [(key: String, bytes: Int64)] {
            let files = comic?.pages.compactMap { page in
                page.disk.file.map { ("comic-file|\(page.request.cacheKey.fileKey)", $0.bytes) }
            } ?? []
            return novel.map { ($0.storageKey, $0.bytes) } + files
        }
    }

    private struct Snapshot {
        let book: DownloadManagementBook
        let directory: Directory
        let sourceName: String
        let comicContext: ComicLaunchContext?
        let entries: [Entry]
    }

    private var directories: [DownloadManagementBook: Directory] = [:]
    private var snapshots: [DownloadManagementBook: Snapshot] = [:]
    private var workers: [DownloadManagementBook: Task<Void, Never>] = [:]
    private var queued: [DownloadManagementBook: Set<String>] = [:]
    private var running: [DownloadManagementBook: Set<String>] = [:]
    private var deleting: Set<DownloadManagementBook> = []
    private var visibleReaders: [UUID: (bookID: String, kind: DownloadManagementKind)] = [:]
    private var inventoryRevision = UUID()
    private var catalogRevisions: [DownloadManagementBook: UUID] = [:]

    init(cache: SQLiteCacheRepository, progress: SQLiteProgressRepository, sources: SourceRepositoryProtocol,
         manifestRepository: SQLiteComicManifestRepository, stateRepository: SQLiteDownloadStateRepository,
         fetchDetail: FetchBookDetailUseCase, fetchCatalog: FetchChapterListUseCase, fetchContent: FetchChapterContentUseCase,
         assembly: ComicChapterAssembly, pipeline: ComicImagePipeline, offline: ComicOfflineManager) {
        self.cache = cache
        self.progress = progress
        self.sources = sources
        self.manifestRepository = manifestRepository
        self.stateRepository = stateRepository
        self.fetchDetail = fetchDetail
        self.fetchCatalog = fetchCatalog
        self.fetchContent = fetchContent
        self.assembly = assembly
        self.pipeline = pipeline
        self.offline = offline
    }

    func register(_ book: DownloadManagementBook, detail: BookDetailModel, chapters: [ChapterItem]) {
        let previous = directories[book]
        directories[book] = Directory(detail: detail,
                                      chapters: previous?.isComplete == true ? previous?.chapters ?? [] : chapters,
                                      tocURL: detail.chapterListUrl ?? previous?.tocURL,
                                      isComplete: previous?.isComplete == true)
    }

    func setReader(_ token: UUID, bookID: String?, kind: DownloadManagementKind) {
        if let bookID { visibleReaders[token] = (bookID, kind) }
        else { visibleReaders.removeValue(forKey: token) }
        for snapshot in snapshots.values { publish(snapshot) }
        inventory = inventory.map { row in
            guard let snapshot = snapshots[row.book] else { return row }
            return summary(snapshot)
        }
    }

    func refreshInventory() async throws {
        let revision = UUID()
        inventoryRevision = revision
        async let textRows = cache.downloadPayloads()
        async let failureRows = stateRepository.failures()
        let history = try await progress.fetchAll(limit: Int.max)
        let text = try await textRows
        let failures = try await failureRows
        let progressByID = Dictionary(history.map { ($0.bookID, $0) }, uniquingKeysWith: { first, _ in first })
        let bySource = Dictionary(grouping: history) { ReadingDataHealth.sourceID(from: $0.bookID) }
        var candidates = Dictionary(failures.map { ($0.book, $0.book) }, uniquingKeysWith: { first, _ in first })
        let shards = await pipeline.downloadDiskShards()
        let comicIDs = try await manifestRepository.downloadBookIDs()
        var comicOwners: [String: Set<String>] = [:]
        for (sourceID, bookID) in comicIDs {
            guard let detailURL = ReadingDataHealth.detailURL(from: bookID) else { continue }
            comicOwners[sourceID, default: []].insert(normalizedChapterURLMatchText(detailURL))
            guard shards.contains(ComicImageCache.bookShard(sourceID: sourceID, bookID: bookID)) else { continue }
            let book = DownloadManagementBook(sourceID: sourceID, detailURL: detailURL,
                                              title: progressByID[bookID]?.bookTitle ?? fallbackTitle(detailURL),
                                              bookID: bookID, kind: .comic)
            candidates[book] = book
        }
        for (sourceID, rows) in Dictionary(grouping: text, by: \.sourceID) {
            var owners: [String: ReadingProgressEntry] = [:]
            for entry in bySource[sourceID] ?? [] {
                if let url = ReadingDataHealth.detailURL(from: entry.bookID) {
                    owners[normalizedChapterURLMatchText(url)] = entry
                }
            }
            for row in rows {
                let owner = normalizedChapterURLMatchText(row.bookURL)
                guard !owner.isEmpty, comicOwners[sourceID]?.contains(owner) != true else { continue }
                let entry = owners[owner]
                let url = entry.flatMap { ReadingDataHealth.detailURL(from: $0.bookID) } ?? row.bookURL
                let book = DownloadManagementBook(sourceID: sourceID, detailURL: url,
                                                  title: entry?.bookTitle ?? fallbackTitle(url),
                                                  bookID: entry?.bookID, kind: .novel)
                candidates[book] = book
            }
        }
        for book in workers.keys { candidates[book] = book }

        let textBySource = Dictionary(grouping: text, by: \.sourceID)
        let failuresByBook = Dictionary(grouping: failures, by: \.book)
        var names: [String: String] = [:]
        var result: [DownloadManagementSummary] = []
        for book in candidates.values {
            try Task.checkCancellation()
            guard inventoryRevision == revision else { return }
            if names[book.sourceID] == nil { names[book.sourceID] = try await sourceName(book.sourceID) }
            let snapshot = try await makeSnapshot(
                book, directory: directories[book], sourceName: names[book.sourceID] ?? book.sourceID,
                text: textBySource[book.sourceID] ?? [], failures: failuresByBook[book] ?? [],
                reading: progressByID[book.storageBookID], includeDirectory: false, verifyPages: false
            )
            let row = summary(snapshot)
            if row.bytes > 0 || row.failureCount > 0 || workers[book] != nil { result.append(row) }
        }
        guard inventoryRevision == revision else { return }
        inventory = result
    }

    func load(_ book: DownloadManagementBook, forceRefresh: Bool = false) async throws {
        let revision = UUID()
        catalogRevisions[book] = revision
        let inputs = try await readScopedInputs(sourceID: book.sourceID)
        let reading = try await progress.fetch(bookID: book.storageBookID)
        let name = try await sourceName(book.sourceID)
        var directory = directories[book] ?? Directory(detail: nil, chapters: [], tocURL: nil, isComplete: false)
        if let cached = try await cachedDirectory(book, directory: directory) {
            directory.chapters = cached.chapters
            directory.tocURL = cached.chapterListURL
            directory.isComplete = true
        }
        if !directory.chapters.isEmpty || !forceRefresh {
            let snapshot = try await makeSnapshot(book, directory: directory, sourceName: name, text: inputs.text,
                                                  failures: inputs.failures, reading: reading)
            guard catalogRevisions[book] == revision else { return }
            publish(snapshot)
        }
        guard forceRefresh || !directory.isComplete else { return }
        if directory.tocURL == nil {
            let (detail, _) = try await fetchDetail.execute(sourceID: book.sourceID, detailURL: book.detailURL,
                                                            book: bookContext(book, directory: directory, reading: reading))
            directory.detail = detail
            directory.tocURL = preferredChapterListURL(for: detail, fallback: book.detailURL)
        }
        let toc = trimmedNonEmptyString(directory.tocURL) ?? book.detailURL
        let (chapters, report) = try await fetchCatalog.execute(
            sourceID: book.sourceID, chapterListURL: toc, forceRefresh: forceRefresh,
            bookContext: bookContext(book, directory: directory, reading: reading)
        )
        guard report.success else {
            throw ComicCatalogError.unavailable(reason: report.message ?? "")
        }
        try Task.checkCancellation()
        guard catalogRevisions[book] == revision else { return }
        directory.chapters = chapters
        directory.tocURL = toc
        directory.isComplete = true
        let snapshot = try await makeSnapshot(book, directory: directory, sourceName: name, text: inputs.text,
                                              failures: inputs.failures, reading: reading)
        guard catalogRevisions[book] == revision else { return }
        publish(snapshot)
    }

    private func readScopedInputs(sourceID: String?) async throws
        -> (text: [SQLiteCacheRepository.DownloadPayload], failures: [SQLiteDownloadStateRepository.Failure]) {
        async let textRows = cache.downloadPayloads(sourceID: sourceID)
        async let failureRows = stateRepository.failures()
        let text = try await textRows
        let failures = try await failureRows
        return (text, failures)
    }

    private func sourceName(_ sourceID: String) async throws -> String {
        try await sources.resolveBookSource(alias: sourceID)?.normalized.sourceName ?? sourceID
    }

    private func fallbackTitle(_ address: String) -> String {
        let raw = URL(string: address)?.lastPathComponent ?? address
        return trimmedNonEmptyString(raw) ?? address
    }

    private func cachedDirectory(_ book: DownloadManagementBook, directory: Directory) async throws -> ChapterListCacheEntry? {
        let summary = try await cache.fetchBookshelfCatalogSummary(bookID: book.storageBookID)
        for url in [directory.tocURL, summary?.cacheChapterListURL, book.detailURL].compactMap({ $0 }) {
            if let cached = try await cache.fetchChapterList(sourceID: book.sourceID, chapterListURL: url),
               !cached.chapters.isEmpty,
               cached.chapters.allSatisfy({ $0.sourceID == book.sourceID }) {
                return cached
            }
        }
        return nil
    }

    private func identity(_ url: String) -> String {
        normalizedChapterURLMatchText(URLNormalizer().repairOverEscapedPercentEncoding(url))
    }

    /// 目录外的孤儿条目（清单残留/失败记录）按 URL 哈希取互不冲突的远端下标，
    /// 避免多个孤儿话共用 bookID#0 任务键互相覆盖进度。
    private static func orphanChapterIndex(_ url: String) -> Int {
        1_000_000_000 + (Int(ComicImageCacheKey.hex(url).prefix(8), radix: 16) ?? 0)
    }

    private func isInUse(_ book: DownloadManagementBook) -> Bool {
        visibleReaders.values.contains { reader in
            guard book.kind == reader.kind else { return false }
            if book.storageBookID == reader.bookID { return true }
            guard book.kind == .novel, ReadingDataHealth.sourceID(from: reader.bookID) == book.sourceID else { return false }
            return normalizedChapterURLMatchText(ReadingDataHealth.detailURL(from: reader.bookID)) == book.owner
        }
    }

    private func matches(_ payload: SQLiteCacheRepository.DownloadPayload, book: DownloadManagementBook) -> Bool {
        payload.sourceID == book.sourceID && (normalizedChapterURLMatchText(payload.bookURL) == book.owner
                                               || payload.bookURL == book.storageBookID)
    }

    private func bookContext(_ book: DownloadManagementBook, directory: Directory, reading: ReadingProgressEntry?) -> [String: String] {
        let toc = directory.tocURL ?? book.detailURL
        var context = ["bookUrl": book.detailURL, "url": book.detailURL, "bookName": book.title,
                       "name": book.title, "title": book.title, "tocUrl": toc, "chapterListUrl": toc]
        context["author"] = reading?.author
        if let detail = directory.detail { context = SourceProbeBookContext.catalog(context, detail: detail, chapterListURL: toc) }
        return context
    }

    private func makeSnapshot(_ book: DownloadManagementBook, directory: Directory?, sourceName: String,
                              text: [SQLiteCacheRepository.DownloadPayload],
                              failures: [SQLiteDownloadStateRepository.Failure],
                              reading: ReadingProgressEntry?, includeDirectory: Bool = true,
                              verifyPages: Bool = true) async throws -> Snapshot {
        var directory = directory ?? Directory(detail: nil, chapters: [], tocURL: nil, isComplete: false)
        var chapters: [ChapterItem] = []
        var seen = Set<String>()
        for chapter in ReaderCatalogOrder.normalize(directory.chapters) where chapter.sourceID == book.sourceID && !chapter.isVolume {
            let key = identity(chapter.url)
            if !key.isEmpty, seen.insert(key).inserted { chapters.append(chapter) }
        }
        directory.chapters = chapters
        var comicContext: ComicLaunchContext?
        var comicRows: [String: (manifest: ComicChapterManifest, pages: ComicPages)] = [:]
        let novel = book.kind == .novel
            ? Dictionary(grouping: text.filter { matches($0, book: book) }) { identity($0.chapterURL) }
            : [:]
        if book.kind == .comic {
            let context = ComicLaunchContext(
                bookID: book.storageBookID, title: book.title,
                author: directory.detail?.author ?? reading?.author,
                coverURL: directory.detail?.cover ?? reading?.coverURL,
                sourceID: book.sourceID, bookURL: book.detailURL, tocURL: directory.tocURL,
                chapters: chapters.map { ComicChapterDescriptor(chapter: $0, bookURL: book.detailURL, tocURL: directory.tocURL) }
            )
            guard let bundle = try? await assembly.sourceBundle(context: context, bookContext: comicBookContext(context: context)) else {
                // 书源已删除或不可解析：无法构造缓存键，条目暂时不可核验。
                return Snapshot(book: book, directory: directory, sourceName: sourceName, comicContext: nil, entries: [])
            }
            comicContext = context
            for manifest in try await manifestRepository.downloadManifests(sourceID: book.sourceID, bookID: book.storageBookID) {
                try Task.checkCancellation()
                let requests = manifest.pages.map {
                    ComicImageLoadRequest.make(page: $0, manifest: manifest, bundle: bundle,
                                               maxPixelDimension: 2048, priority: nil)
                }
                var pages = ComicPages()
                if verifyPages {
                    for request in requests {
                        try Task.checkCancellation()
                        pages.pages.append((request, await pipeline.downloadDiskPage(request)))
                    }
                } else {
                    // 全局列表：同一书只枚举一次分片目录。
                    let shard = ComicImageCache.bookShard(sourceID: manifest.sourceID, bookID: manifest.bookID)
                    let disks = await pipeline.downloadDiskPages(requests, bookShard: shard)
                    pages.pages.reserveCapacity(requests.count)
                    for (request, disk) in zip(requests, disks) {
                        pages.pages.append((request: request, disk: disk))
                    }
                }
                pages.isRunning = await offline.isRunning(bookID: manifest.bookID, chapterIndex: manifest.chapterIndex)
                comicRows[identity(manifest.chapterURL)] = (manifest, pages)
            }
        }
        // 失败记录按作品过滤：同源的其它作品不能串进当前作品的条目。
        let failuresByURL = Dictionary(failures.filter { $0.book == book }.map { (identity($0.chapterURL), $0) },
                                      uniquingKeysWith: { first, _ in first })
        var urls = (includeDirectory ? chapters.map(\.url) : []).map { ($0, identity($0)) }
        var included = Set(urls.map { $0.1 })
        for row in novel.values.compactMap({ $0.first }).sorted(by: { $0.updatedAt > $1.updatedAt }) {
            let key = identity(row.chapterURL)
            if included.insert(key).inserted { urls.append((row.chapterURL, key)) }
        }
        for (key, comic) in comicRows.sorted(by: { $0.value.manifest.chapterIndex < $1.value.manifest.chapterIndex })
        where included.insert(key).inserted {
            urls.append((comic.manifest.chapterURL, key))
        }
        for (key, failure) in failuresByURL where included.insert(key).inserted {
            urls.append((failure.chapterURL, key))
        }
        let titles = Dictionary(chapters.map { (identity($0.url), $0.title) }, uniquingKeysWith: { first, _ in first })
        let entries = urls.map { url, key in
            makeEntry(url: url, id: key, title: titles[key], novel: novel[key] ?? [],
                      comic: comicRows[key], failure: failuresByURL[key])
        }.filter { $0.item.bytes > 0 || $0.item.state != .notDownloaded || titles[$0.item.id] != nil }
        return Snapshot(book: book, directory: directory, sourceName: sourceName, comicContext: comicContext, entries: entries)
    }

    private func makeEntry(url: String, id: String, title: String?,
                           novel: [SQLiteCacheRepository.DownloadPayload],
                           comic: (manifest: ComicChapterManifest, pages: ComicPages)?,
                           failure: SQLiteDownloadStateRepository.Failure?) -> Entry {
        let episode = comic?.pages
        // 同一张图片被多页引用时只按文件计一次，避免占用体积重复累加。
        var countedFiles = Set<String>()
        let files = (episode?.pages ?? []).compactMap { page -> ComicImageCache.DownloadFile? in
            guard countedFiles.insert(page.request.cacheKey.fileKey).inserted else { return nil }
            return page.disk.file
        }
        var keys = Set<String>()
        let bytes = novel.reduce(into: Int64(0)) { total, row in
            if keys.insert(row.storageKey).inserted { total += row.bytes }
        } + files.reduce(0) { $0 + $1.bytes }
        let downloaded = novel.contains { $0.origin == .offline } || episode?.isOffline == true
        let hasOffline = downloaded || files.contains { $0.isOffline }
        let legacy = novel.contains { $0.origin == .legacy } || files.contains { !$0.isTemporary && !$0.isOffline }
        let error = downloaded ? nil : failure?.error
        let state: DownloadManagementItem.State
        if episode?.isRunning == true { state = .running }
        else if downloaded { state = .downloaded }
        else if error != nil { state = .failed }
        else if bytes > 0, let episode, !episode.isComplete { state = .partial }
        else if bytes > 0 { state = legacy ? .legacy : .temporary }
        else { state = .notDownloaded }
        let item = DownloadManagementItem(
            id: id,
            title: title ?? comic?.manifest.title ?? novel.first?.title ?? failure?.chapterTitle ?? fallbackTitle(url),
            bytes: bytes, state: state, error: error,
            canDelete: state == .failed || (bytes > 0 && state != .running),
            canDownload: state != .downloaded && state != .running,
            hasOffline: hasOffline
        )
        let date = ([failure?.updatedAt, novel.map(\.updatedAt).max(), files.map(\.updatedAt).max()].compactMap { $0 }).max() ?? .distantPast
        return Entry(item: item, url: url, updatedAt: date, novel: novel, comic: episode)
    }

    private func publish(_ snapshot: Snapshot) {
        let book = snapshot.book
        directories[book] = snapshot.directory
        snapshots[book] = snapshot
        let protected = isInUse(book) || deleting.contains(book)
        let items = snapshot.entries.map { entry in
            var item = entry.item
            if running[book]?.contains(item.id) == true { item.state = .running }
            else if queued[book]?.contains(item.id) == true { item.state = .queued }
            if protected || item.state == .running || item.state == .queued { item.canDelete = false }
            if deleting.contains(book) || item.state == .running || item.state == .queued { item.canDownload = false }
            return item
        }
        catalogs[book] = DownloadManagementCatalog(items: items, isComplete: snapshot.directory.isComplete)
    }

    private func summary(_ snapshot: Snapshot) -> DownloadManagementSummary {
        var keys = Set<String>()
        let bytes = snapshot.entries.flatMap(\.payloads).reduce(into: Int64(0)) { total, file in
            if keys.insert(file.key).inserted { total += file.bytes }
        }
        let book = snapshot.book
        return DownloadManagementSummary(
            book: book, sourceName: snapshot.sourceName, bytes: bytes,
            updatedAt: snapshot.entries.map(\.updatedAt).max() ?? .distantPast,
            failureCount: snapshot.entries.filter { $0.item.state == .failed }.count,
            downloadedCount: snapshot.entries.filter { $0.item.state == .downloaded }.count,
            canDelete: workers[book] == nil && !deleting.contains(book) && !isInUse(book)
                && snapshot.entries.contains { $0.item.canDelete },
            hasOffline: snapshot.entries.contains { $0.item.hasOffline }
        )
    }

    func start(_ book: DownloadManagementBook, ids: Set<String>) {
        guard workers[book] == nil, !deleting.contains(book), let snapshot = snapshots[book] else { return }
        let entries = snapshot.entries.filter { ids.contains($0.item.id) && $0.item.canDownload }
        guard !entries.isEmpty else { return }
        let book = snapshot.book
        queued[book] = Set(entries.map { $0.item.id })
        jobs[book] = DownloadManagementJob(completed: 0, total: entries.count)
        publish(snapshot)
        workers[book] = Task { [weak self] in
            guard let self else { return }
            await self.run(snapshot: snapshot, entries: entries)
        }
    }

    func stop(_ book: DownloadManagementBook) { workers[book]?.cancel() }

    /// 章节级并发宽度：最多同时下载 5 章/话。小说的同源章节请求并发随之放大（与浏览器对
    /// 单主机默认连接数同量级，个别严格限流的站可能报失败，可逐项重试）；漫画的页面
    /// 请求仍由图片管线按源限流（每源 3 路），章节级并发主要并行清单装配与磁盘核验。
    private static let chapterDownloadWidth = 5

    private func run(snapshot: Snapshot, entries: [Entry]) async {
        let book = snapshot.book
        let chapterKeys = snapshot.directory.chapters.map { identity($0.url) }
        let chapterIndices = Dictionary(uniqueKeysWithValues: chapterKeys.enumerated().map { ($0.element, $0.offset) })
        let reading = try? await progress.fetch(bookID: book.storageBookID)

        await withTaskGroup(of: Void.self) { group in
            var pending = entries.makeIterator()

            func enqueueNext() {
                guard !Task.isCancelled, let entry = pending.next() else { return }
                group.addTask { [weak self] in
                    guard let self else { return }
                    await self.runOne(entry, snapshot: snapshot, chapterIndices: chapterIndices, reading: reading)
                }
            }

            for _ in 0..<Self.chapterDownloadWidth { enqueueNext() }
            for await _ in group { enqueueNext() }
        }

        // Refresh from a non-cancelled task so Stop also reflects already written pages.
        await Task { [weak self] in
            guard let self else { return }
            self.running.removeValue(forKey: book)
            self.queued.removeValue(forKey: book)
            await self.refreshStoredCatalog(book)
            self.workers.removeValue(forKey: book)
            self.jobs.removeValue(forKey: book)
            try? await self.refreshInventory()
        }.value
    }

    /// 任务组子任务：下载单个条目。状态更新都在主Actor，网络与管线等待各自挂起；
    /// 取消时提前返回且不写完成态，由收尾刷新按磁盘真实状态复位该条目。
    private func runOne(_ entry: Entry, snapshot: Snapshot, chapterIndices: [String: Int],
                        reading: ReadingProgressEntry?) async {
        let book = snapshot.book
        let directory = snapshot.directory
        queued[book]?.remove(entry.item.id)
        running[book, default: []].insert(entry.item.id)
        publishRunning(book, id: entry.item.id)
        var problem: String?
        do {
            if let context = snapshot.comicContext {
                let descriptor = chapterIndices[entry.item.id].flatMap {
                    context.chapters.indices.contains($0) ? context.chapters[$0] : nil
                }
                let descriptors = descriptor == nil
                    ? [ComicChapterDescriptor(index: Self.orphanChapterIndex(entry.url), id: entry.item.id,
                                              url: entry.url, title: entry.item.title,
                                              bookURL: book.detailURL, tocURL: directory.tocURL)]
                    : context.chapters
                let prepared = try await assembly.loadChapter(
                    context: context, chapters: descriptors,
                    chapterIndex: descriptor?.index ?? Self.orphanChapterIndex(entry.url)
                )
                await offline.downloadChapter(manifest: prepared.manifest, bundle: prepared.source)
                try Task.checkCancellation()
                let taskState = await offline.progress(bookID: prepared.manifest.bookID,
                                                       chapterIndex: prepared.manifest.chapterIndex)
                if let taskState, taskState.failed > 0 {
                    await offline.retryFailed(manifest: prepared.manifest, bundle: prepared.source)
                }
                guard await offline.isChapterComplete(manifest: prepared.manifest, bundle: prepared.source) else {
                    throw ReaderError.storageFailure("有页面尚未下载完整。")
                }
            } else if book.kind == .comic {
                throw ReaderError.storageFailure("书源不可用，暂时无法下载本章。")
            } else {
                let index = chapterIndices[entry.item.id]
                let cachedOwner = entry.novel.first?.bookURL ?? book.detailURL
                let chapter = index.map { directory.chapters[$0] }
                    ?? ChapterItem(sourceID: book.sourceID, title: entry.item.title, url: entry.url,
                                   bookUrl: cachedOwner, index: 0)
                let next = index.flatMap { directory.chapters.indices.contains($0 + 1) ? directory.chapters[$0 + 1].url : nil }
                var context = bookContext(book, directory: directory, reading: reading)
                chapter.applyChapterURLs(to: &context, fallback: book.detailURL)
                _ = try await fetchContent.cacheForOfflineReading(
                    ReaderChapterCacheRequest(chapter: chapter, nextChapterURL: next, bookContext: context)
                )
            }
            try? await stateRepository.clearFailure(book: book, chapterURL: entry.url)
        } catch {
            guard !(Task.isCancelled || error is CancellationError) else { return }
            problem = error.localizedDescription
            try? await stateRepository.saveFailure(error.localizedDescription, book: book,
                                                   chapterURL: entry.url, chapterTitle: entry.item.title)
        }
        running[book]?.remove(entry.item.id)
        if var job = jobs[book] {
            job.completed += 1
            jobs[book] = job
        }
        publishFinished(book, id: entry.item.id, error: problem)
    }

    private func publishRunning(_ book: DownloadManagementBook, id: String) {
        guard var catalog = catalogs[book], let index = catalog.items.firstIndex(where: { $0.id == id }) else { return }
        catalog.items[index].state = .running
        catalog.items[index].canDownload = false
        catalog.items[index].canDelete = false
        catalogs[book] = catalog
    }

    private func publishFinished(_ book: DownloadManagementBook, id: String, error: String?) {
        guard var catalog = catalogs[book], let index = catalog.items.firstIndex(where: { $0.id == id }) else { return }
        catalog.items[index].state = error == nil ? .downloaded : .failed
        catalog.items[index].error = error
        catalog.items[index].canDownload = error != nil
        catalog.items[index].hasOffline = error == nil || catalog.items[index].hasOffline
        catalogs[book] = catalog
    }

    private func refreshStoredCatalog(_ book: DownloadManagementBook) async {
        guard let inputs = try? await readScopedInputs(sourceID: book.sourceID) else { return }
        let reading = try? await progress.fetch(bookID: book.storageBookID)
        let name = (try? await sourceName(book.sourceID)) ?? book.sourceID
        if let snapshot = try? await makeSnapshot(book, directory: directories[book], sourceName: name,
                                                  text: inputs.text, failures: inputs.failures, reading: reading) {
            publish(snapshot)
        }
    }

    func delete(_ book: DownloadManagementBook, ids: Set<String>) async -> DownloadManagementDeletion {
        let result = await remove(book, ids: ids, temporaryOnly: false)
        try? await refreshInventory()
        return result
    }

    func deleteBooks(_ books: Set<DownloadManagementBook>, temporaryOnly: Bool) async -> DownloadManagementDeletion {
        var result = DownloadManagementDeletion()
        for book in books {
            let deletion = await remove(book, ids: nil, temporaryOnly: temporaryOnly)
            result.freedBytes += deletion.freedBytes
            result.skipped += deletion.skipped
            result.failed += deletion.failed > 0 ? 1 : 0
        }
        try? await refreshInventory()
        return result
    }

    private func remove(_ book: DownloadManagementBook, ids: Set<String>?, temporaryOnly: Bool) async -> DownloadManagementDeletion {
        guard !deleting.contains(book), !isInUse(book), ids != nil || workers[book] == nil else {
            return DownloadManagementDeletion(skipped: 1)
        }
        deleting.insert(book)
        defer {
            deleting.remove(book)
            if let snapshot = snapshots[book] { publish(snapshot) }
        }
        do {
            // Never fetch network content while processing a deletion confirmation.
            let inputs = try await readScopedInputs(sourceID: book.sourceID)
            let reading = try await progress.fetch(bookID: book.storageBookID)
            let name = (try? await sourceName(book.sourceID)) ?? book.sourceID
            let snapshot = try await makeSnapshot(book, directory: directories[book], sourceName: name,
                                                  text: inputs.text, failures: inputs.failures, reading: reading,
                                                  verifyPages: false)
            let wanted = ids ?? Set(snapshot.entries.map(\.item.id))
            var processed = Set<String>()
            var result = DownloadManagementDeletion()

            for entry in snapshot.entries where wanted.contains(entry.item.id) {
                if queued[book]?.contains(entry.item.id) == true || running[book]?.contains(entry.item.id) == true {
                    continue
                }
                // A failure record is the only state of an entry that never wrote a byte.
                // Deleting it must clear the record, or the work stays listed forever.
                if entry.item.bytes == 0 {
                    if entry.item.state == .failed, !temporaryOnly {
                        try? await stateRepository.clearFailure(book: book, chapterURL: entry.url)
                        processed.insert(entry.item.id)
                    }
                    continue
                }
                if let comic = entry.comic {
                    let removable = comic.pages.filter { page in
                        guard let file = page.disk.file else { return false }
                        return !temporaryOnly || file.isTemporary
                    }
                    guard !removable.isEmpty else {
                        // Offline pages are intentionally kept by a temporary-only cleanup.
                        processed.insert(entry.item.id)
                        continue
                    }
                    var freed: Int64 = 0
                    var failed = false
                    for page in removable {
                        do { freed += try await pipeline.removeDownloadDiskPage(page.request, temporaryOnly: temporaryOnly) }
                        catch { failed = true }
                    }
                    result.freedBytes += freed
                    if failed {
                        result.failed += 1
                    } else if freed > 0 {
                        // 0 字节可能是文件已被并发删除；此时不当作已处理，避免误清失败记录。
                        processed.insert(entry.item.id)
                        if !temporaryOnly {
                            try? await stateRepository.clearFailure(book: book, chapterURL: entry.url)
                        }
                    }
                    continue
                }
                if !entry.novel.isEmpty {
                    let payloads = entry.novel.filter { !temporaryOnly || $0.origin == .temporary }
                    guard !payloads.isEmpty else {
                        processed.insert(entry.item.id)
                        continue
                    }
                    let removed = try await cache.removeDownloadPayloads(payloads)
                    result.freedBytes += removed.freedBytes
                    result.failed += removed.fileFailures
                    if !removed.ids.isEmpty || payloads.count < entry.novel.count {
                        processed.insert(entry.item.id)
                        if !temporaryOnly {
                            try? await stateRepository.clearFailure(book: book, chapterURL: entry.url)
                        }
                    }
                }
            }
            result.skipped = ids.map { $0.subtracting(processed).count } ?? 0
            if ids == nil, !temporaryOnly {
                try? await stateRepository.removeFailures(book: book)
            }
            await refreshStoredCatalog(book)
            return result
        } catch {
            return DownloadManagementDeletion(failed: 1)
        }
    }
}
