import Foundation
import XCTest
@testable import mtsk

final class WebDAVBackgroundSyncOutcomeTests: XCTestCase {
    private static let lastAutoSyncAtKey = "webdav.lastAutoSyncAt"
    private static let testConfiguration = WebDAVBackupConfiguration(
        endpoint: "https://webdav.example.com/backups/",
        username: "tester",
        password: "secret"
    )

    func testBackgroundTaskCompletionMapping() {
        XCTAssertTrue(MeViewModel.WebDAVAutoSyncOutcome.uploaded.backgroundTaskSucceeded)
        XCTAssertTrue(MeViewModel.WebDAVAutoSyncOutcome.skipped.backgroundTaskSucceeded)
        XCTAssertFalse(MeViewModel.WebDAVAutoSyncOutcome.failed.backgroundTaskSucceeded)
    }

    @MainActor
    func testAutoSyncCancelledDuringPruneRecordsTimestampAndReportsFailure() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)
        let uploadCounter = UploadCounter()
        let pruneEntered = AsyncSignal()

        let fixture = try await makeFixture(
            now: { fixedNow },
            webDAVOperations: MeViewModel.WebDAVOperations(
                upload: { _, filename, _ in
                    await uploadCounter.increment()
                    return WebDAVBackupUploadResult(
                        finalURL: Self.remoteBackupURL(filename: filename),
                        statusCode: 201
                    )
                },
                listBackups: { _ in
                    await pruneEntered.signal()
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                    return []
                },
                delete: { _, _ in
                    XCTFail("Delete should not be invoked when prune is cancelled during listing")
                }
            )
        )
        defer { fixture.cleanup() }

        let syncTask = Task { @MainActor in
            await fixture.viewModel.performWebDAVAutoSyncIfNeeded(
                configuration: Self.testConfiguration,
                enabled: true,
                intervalHours: 6
            )
        }

        await pruneEntered.wait()
        XCTAssertEqual(
            fixture.defaults.double(forKey: Self.lastAutoSyncAtKey),
            fixedNow.timeIntervalSince1970,
            accuracy: 0.001
        )

        syncTask.cancel()
        let outcome = await syncTask.value

        XCTAssertEqual(outcome, .failed)
        XCTAssertFalse(outcome.backgroundTaskSucceeded)
        XCTAssertEqual(
            fixture.defaults.double(forKey: Self.lastAutoSyncAtKey),
            fixedNow.timeIntervalSince1970,
            accuracy: 0.001
        )
        let uploadsAfterFirstRun = await uploadCounter.count
        XCTAssertEqual(uploadsAfterFirstRun, 1)

        // Immediately invoking auto-sync again within intervalHours must skip without duplicate PUT.
        let nextOutcome = await fixture.viewModel.performWebDAVAutoSyncIfNeeded(
            configuration: Self.testConfiguration,
            enabled: true,
            intervalHours: 6
        )
        XCTAssertEqual(nextOutcome, .skipped)
        XCTAssertTrue(nextOutcome.backgroundTaskSucceeded)
        let uploadsAfterSecondRun = await uploadCounter.count
        XCTAssertEqual(uploadsAfterSecondRun, 1)
    }

    @MainActor
    func testAutoSyncPutFailureDoesNotUpdateTimestampAndReportsFailure() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)
        let uploadCounter = UploadCounter()

        let fixture = try await makeFixture(
            now: { fixedNow },
            webDAVOperations: MeViewModel.WebDAVOperations(
                upload: { _, _, _ in
                    await uploadCounter.increment()
                    throw WebDAVBackupError.uploadFailed(500, "Internal Server Error")
                },
                listBackups: { _ in [] },
                delete: { _, _ in }
            )
        )
        defer { fixture.cleanup() }

        let outcome = await fixture.viewModel.performWebDAVAutoSyncIfNeeded(
            configuration: Self.testConfiguration,
            enabled: true,
            intervalHours: 6
        )

        XCTAssertEqual(outcome, .failed)
        XCTAssertFalse(outcome.backgroundTaskSucceeded)
        XCTAssertNil(fixture.defaults.object(forKey: Self.lastAutoSyncAtKey))
        let uploads = await uploadCounter.count
        XCTAssertEqual(uploads, 1)
    }

    @MainActor
    func testManualUploadDoesNotModifyLastAutoSyncTimestamp() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)
        let uploadCounter = UploadCounter()

        let fixture = try await makeFixture(
            now: { fixedNow },
            webDAVOperations: MeViewModel.WebDAVOperations(
                upload: { _, filename, _ in
                    await uploadCounter.increment()
                    return WebDAVBackupUploadResult(
                        finalURL: Self.remoteBackupURL(filename: filename),
                        statusCode: 201
                    )
                },
                listBackups: { _ in [] },
                delete: { _, _ in }
            )
        )
        defer { fixture.cleanup() }

        let firstUploadSucceeded = await fixture.viewModel.uploadBackupToWebDAV(
            configuration: Self.testConfiguration
        )
        XCTAssertTrue(firstUploadSucceeded)
        XCTAssertNil(fixture.defaults.object(forKey: Self.lastAutoSyncAtKey))

        let previousTimestamp: Double = 1_700_000_000
        fixture.defaults.set(previousTimestamp, forKey: Self.lastAutoSyncAtKey)

        let secondUploadSucceeded = await fixture.viewModel.uploadBackupToWebDAV(
            configuration: Self.testConfiguration
        )
        XCTAssertTrue(secondUploadSucceeded)
        XCTAssertEqual(
            fixture.defaults.double(forKey: Self.lastAutoSyncAtKey),
            previousTimestamp,
            accuracy: 0.001
        )
        let uploads = await uploadCounter.count
        XCTAssertEqual(uploads, 2)
    }

    @MainActor
    func testAutoSyncWithinIntervalAfterSuccessfulUploadSkipsSecondUpload() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)
        let uploadCounter = UploadCounter()

        let fixture = try await makeFixture(
            now: { fixedNow },
            webDAVOperations: MeViewModel.WebDAVOperations(
                upload: { _, filename, _ in
                    await uploadCounter.increment()
                    return WebDAVBackupUploadResult(
                        finalURL: Self.remoteBackupURL(filename: filename),
                        statusCode: 201
                    )
                },
                listBackups: { _ in [] },
                delete: { _, _ in }
            )
        )
        defer { fixture.cleanup() }

        let firstOutcome = await fixture.viewModel.performWebDAVAutoSyncIfNeeded(
            configuration: Self.testConfiguration,
            enabled: true,
            intervalHours: 6
        )
        XCTAssertEqual(firstOutcome, .uploaded)
        XCTAssertTrue(firstOutcome.backgroundTaskSucceeded)
        XCTAssertEqual(
            fixture.defaults.double(forKey: Self.lastAutoSyncAtKey),
            fixedNow.timeIntervalSince1970,
            accuracy: 0.001
        )
        let uploadsAfterFirst = await uploadCounter.count
        XCTAssertEqual(uploadsAfterFirst, 1)

        let secondOutcome = await fixture.viewModel.performWebDAVAutoSyncIfNeeded(
            configuration: Self.testConfiguration,
            enabled: true,
            intervalHours: 6
        )
        XCTAssertEqual(secondOutcome, .skipped)
        XCTAssertTrue(secondOutcome.backgroundTaskSucceeded)
        let uploadsAfterSecond = await uploadCounter.count
        XCTAssertEqual(uploadsAfterSecond, 1)
    }

    @MainActor
    func testAutoSyncAfterServerSwitchNeverSendsPriorServerPassword() async throws {
        defer { MockWebDAVURLProtocol.reset() }
        let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)
        let backend = InMemoryWebDAVSecretBackend()
        let vault = WebDAVCredentialVault(backend: backend)
        let serverA = "https://server-a.example.com/dav/"
        let serverB = "https://server-b.example.com/dav/"
        vault.save(password: "temp-secret-A", for: serverA, username: "alice")

        var form = WebDAVCredentialFormState()
        form.loadInitial(endpoint: serverA, username: "alice", vault: vault)
        XCTAssertEqual(form.password, "temp-secret-A")

        // Paste Server B in one shot, enter an unconfirmed draft password, and toggle auto-sync.
        XCTAssertTrue(form.handleEndpointChange(serverB, username: "alice", vault: vault))
        XCTAssertEqual(form.password, "")
        form.updatePassword("unconfirmed-draft-B", endpoint: serverB, username: "alice")
        form.handleAutoSyncToggle()
        XCTAssertEqual(vault.password(for: serverB, username: "alice"), "")

        let recorder = MockRequestRecorder()
        MockWebDAVURLProtocol.setHandler { request in
            _ = recorder.record(
                method: request.httpMethod ?? "",
                url: request.url?.absoluteString ?? "",
                hasAuth: request.value(forHTTPHeaderField: "Authorization") != nil,
                authorizationHeader: request.value(forHTTPHeaderField: "Authorization")
            )
            return (201, Data())
        }

        let mockConfig = URLSessionConfiguration.ephemeral
        mockConfig.protocolClasses = [MockWebDAVURLProtocol.self]
        let mockClient = WebDAVBackupClient(session: URLSession(configuration: mockConfig))
        let fixture = try await makeFixture(
            now: { fixedNow },
            webDAVOperations: MeViewModel.WebDAVOperations(
                upload: { data, filename, config in
                    try await mockClient.upload(data: data, suggestedFilename: filename, configuration: config)
                },
                listBackups: { config in
                    try await mockClient.listBackups(configuration: config)
                },
                delete: { file, config in
                    try await mockClient.delete(file: file, configuration: config)
                }
            )
        )
        defer { fixture.cleanup() }

        // Background sync reads persisted credentials for Server B + alice (must be empty, never Server A's).
        let bgConfig = WebDAVBackupConfiguration(
            endpoint: serverB,
            username: "alice",
            password: vault.password(for: serverB, username: "alice")
        )
        XCTAssertEqual(bgConfig.password, "")
        let outcome = await fixture.viewModel.performWebDAVAutoSyncIfNeeded(
            configuration: bgConfig,
            enabled: true,
            intervalHours: 6
        )
        XCTAssertEqual(outcome, .failed)
        XCTAssertTrue(recorder.snapshot().isEmpty, "Target Server B must never receive any request with Server A's password")
    }

    @MainActor
    func testBackupExportsCompleteShelfAndHistoryWithSeparateBookData() async throws {
        let bookID = "source::https://example.com/book/1"
        let date = Date(timeIntervalSince1970: 1_760_000_000)
        let fixture = try await makeFixture(now: { date }, webDAVOperations: MeViewModel.WebDAVOperations(
            upload: { _, _, _ in throw URLError(.unsupportedURL) },
            listBackups: { _ in [] },
            delete: { _, _ in XCTFail("本地导出不应清理远端文件") }
        ))
        defer { fixture.cleanup() }
        let extras = SQLiteBookExtraRepository(database: fixture.database)
        try await extras.save(BookExtraEntry(bookID: bookID, customIntro: "保留书籍资料"))
        try await insertBackupProgressFixtures(
            in: fixture.database, count: 10_001, updatedAt: date.addingTimeInterval(60)
        )

        let model = fixture.viewModel
        let historyFile = try await model.exportBackupData(category: .readingHistory)
        let history = try MeViewModel.inspectBackup(from: historyFile.data, expectedCategory: .readingHistory).package
        XCTAssertEqual(history.readingProgress.count, 10_001)
        XCTAssertTrue(history.readingProgress.allSatisfy { !$0.isInBookshelf })
        XCTAssertNil(history.bookData)

        // 唯一一本在架书比所有历史记录都早。依次验证总数 10,001、10,000、9,999。
        let shelfCategories: [BackupContentCategory?] = [nil, .bookshelf]
        for historyCount in [10_000, 9_999, 9_998] {
            try await fixture.database.execute(
                "DELETE FROM reading_progress WHERE id = ?;",
                bindings: [.text("backup-fixture-\(historyCount + 1)")]
            )
            for category in shelfCategories {
                let file = try await model.exportBackupData(category: category)
                let package = try MeViewModel.inspectBackup(from: file.data, expectedCategory: category).package
                XCTAssertEqual(package.category, category)
                XCTAssertEqual(package.readingProgress.map(\.bookID), [bookID])
                XCTAssertEqual(package.bookData?.bookExtras.map(\.bookID), [bookID])
                XCTAssertEqual(package.bookData?.bookExtras.first?.customIntro, "保留书籍资料")
            }
        }
    }

    @MainActor
    func testExcessShelfRecordsFailBeforeUploadOrRetentionCleanup() async throws {
        let date = Date(timeIntervalSince1970: 1_760_000_000)
        let fixture = try await makeFixture(now: { date }, webDAVOperations: MeViewModel.WebDAVOperations(
            upload: { _, _, _ in
                XCTFail("超限备份不应上传")
                throw URLError(.unsupportedURL)
            },
            listBackups: { _ in
                XCTFail("超限备份不应进入清理流程")
                return []
            },
            delete: { _, _ in XCTFail("超限备份不应删除历史备份") }
        ))
        defer { fixture.cleanup() }
        // 测试库内已有一本书，再加入上限数量的在架记录。
        try await insertBackupProgressFixtures(
            in: fixture.database, count: BackupConstants.maxProgressCount, inBookshelf: true, updatedAt: date
        )
        let uploaded = await fixture.viewModel.uploadBackupToWebDAV(configuration: Self.testConfiguration)
        XCTAssertFalse(uploaded)
        XCTAssertTrue(fixture.viewModel.actionMessage?.contains("过多阅读记录") == true)
        XCTAssertNil(fixture.defaults.object(forKey: BackupConstants.lastBackupAtKey))
    }

    @MainActor
    func testWebDAVUploadHoldsSharedBusyStateAcrossUploadAndPruneAndBlocksConcurrentOperations() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)
        let uploadEntered = AsyncSignal()
        let releaseUpload = AsyncSignal()
        let pruneEntered = AsyncSignal()
        let releasePrune = AsyncSignal()
        let uploadCounter = UploadCounter()
        let deleteCounter = UploadCounter()
        let downloadCounter = UploadCounter()
        let existingRemote = WebDAVBackupRemoteFile(
            name: "mtsk-backup-20250101-000000.mtskbackup",
            url: Self.remoteBackupURL(filename: "mtsk-backup-20250101-000000.mtskbackup"),
            size: 128,
            modifiedAt: fixedNow.addingTimeInterval(-3600)
        )

        let fixture = try await makeFixture(
            now: { fixedNow },
            webDAVOperations: MeViewModel.WebDAVOperations(
                upload: { _, filename, _ in
                    await uploadCounter.increment()
                    await uploadEntered.signal()
                    await releaseUpload.wait()
                    return WebDAVBackupUploadResult(
                        finalURL: Self.remoteBackupURL(filename: filename),
                        statusCode: 201
                    )
                },
                listBackups: { _ in
                    await pruneEntered.signal()
                    await releasePrune.wait()
                    return []
                },
                delete: { _, _ in
                    await deleteCounter.increment()
                },
                download: { _, _ in
                    await downloadCounter.increment()
                    return Data()
                }
            )
        )
        defer { fixture.cleanup() }

        let firstUploadTask = Task { @MainActor in
            await fixture.viewModel.uploadBackupToWebDAV(configuration: Self.testConfiguration)
        }

        // 上传进行中：共享忙碌态必须仍为 true，且详情页/自动同步触发的并发操作全部被拒绝。
        await uploadEntered.wait()
        XCTAssertTrue(fixture.viewModel.isSyncingBackup)
        XCTAssertTrue(fixture.viewModel.isUploadingWebDAVBackup)

        let duplicateDuringUpload = await fixture.viewModel.uploadBackupToWebDAV(configuration: Self.testConfiguration)
        XCTAssertFalse(duplicateDuringUpload)
        let deleteDuringUpload = await fixture.viewModel.deleteWebDAVBackup(existingRemote, configuration: Self.testConfiguration)
        XCTAssertFalse(deleteDuringUpload)
        await fixture.viewModel.previewWebDAVBackup(existingRemote, configuration: Self.testConfiguration)
        XCTAssertNil(fixture.viewModel.webDAVRestoreSession)
        let autoDuringUpload = await fixture.viewModel.performWebDAVAutoSyncIfNeeded(
            configuration: Self.testConfiguration,
            enabled: true,
            intervalHours: 6
        )
        XCTAssertEqual(autoDuringUpload, .failed)

        let uploadsDuringUpload = await uploadCounter.count
        let deletesDuringUpload = await deleteCounter.count
        let downloadsDuringUpload = await downloadCounter.count
        XCTAssertEqual(uploadsDuringUpload, 1)
        XCTAssertEqual(deletesDuringUpload, 0)
        XCTAssertEqual(downloadsDuringUpload, 0)

        // 上传完成进入旧备份清理阶段：共享忙碌态不可提前复位，仍需拒绝并发写入/删除。
        await releaseUpload.signal()
        await pruneEntered.wait()
        XCTAssertTrue(fixture.viewModel.isSyncingBackup)
        XCTAssertTrue(fixture.viewModel.isUploadingWebDAVBackup)

        let duplicateDuringPrune = await fixture.viewModel.uploadBackupToWebDAV(configuration: Self.testConfiguration)
        XCTAssertFalse(duplicateDuringPrune)
        let deleteDuringPrune = await fixture.viewModel.deleteWebDAVBackup(existingRemote, configuration: Self.testConfiguration)
        XCTAssertFalse(deleteDuringPrune)

        // 全流程结束后，共享忙碌态正确复位，且没有发生重复上传或误删。
        await releasePrune.signal()
        let firstUploadSucceeded = await firstUploadTask.value
        XCTAssertTrue(firstUploadSucceeded)
        XCTAssertFalse(fixture.viewModel.isSyncingBackup)
        XCTAssertFalse(fixture.viewModel.isUploadingWebDAVBackup)

        let finalUploads = await uploadCounter.count
        let finalDeletes = await deleteCounter.count
        let finalDownloads = await downloadCounter.count
        XCTAssertEqual(finalUploads, 1)
        XCTAssertEqual(finalDeletes, 0)
        XCTAssertEqual(finalDownloads, 0)
    }

    // MARK: - Helpers

    private static func remoteBackupURL(filename: String) -> URL {
        URL(string: "https://webdav.example.com/backups/\(filename)")
            ?? URL(string: "https://webdav.example.com/backups/mtsk-backup.mtskbackup")!
    }

    @MainActor
    private struct TestFixture {
        let database: Database
        let viewModel: MeViewModel
        let defaults: UserDefaults
        let cleanup: () -> Void
    }

    @MainActor
    private func makeFixture(
        now: @escaping () -> Date,
        webDAVOperations: MeViewModel.WebDAVOperations
    ) async throws -> TestFixture {
        let token = UUID().uuidString
        let suiteName = "webdav-bg-sync-\(token)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)

        let dbFilename = "webdav-bg-sync-\(token).sqlite"
        let appSupportDirectory = try XCTUnwrap(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ).appendingPathComponent("mtsk", isDirectory: true)
        let coverDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("webdav-bg-sync-covers-\(token)", isDirectory: true)

        let database = Database(filename: dbFilename)
        let sourceRepository = SQLiteSourceRepository(database: database)
        let cacheRepository = SQLiteCacheRepository(database: database)
        let progressRepository = SQLiteProgressRepository(database: database)
        let coverStore = CoverStore(directoryURL: coverDirectory)

        // Seed one bookshelf entry so local backup data is non-empty and auto-sync proceeds to PUT.
        let seededDate = now()
        try await progressRepository.save(
            ReadingProgressEntry(
                bookID: "source::https://example.com/book/1",
                bookTitle: "Sample Book",
                author: "Sample Author",
                coverURL: "",
                coverLocalPath: "",
                chapterURL: "https://example.com/book/1/chapter-1",
                chapterTitle: "Chapter 1",
                offset: 0,
                createdAt: seededDate,
                updatedAt: seededDate,
                isInBookshelf: true
            )
        )

        let entitlementStore = EntitlementStore(
            client: UnlockedPremiumStoreClient(),
            buildPolicy: .storeKit
        )
        await entitlementStore.refreshEntitlements()
        let premiumGate = PremiumGate(entitlements: entitlementStore, defaults: defaults)

        let runner = UnusedSourceActionRunner()
        let viewModel = MeViewModel(
            sourceRepository: sourceRepository,
            cacheRepository: cacheRepository,
            progressRepository: progressRepository,
            coverStore: coverStore,
            fetchSearchHistoryUseCase: FetchSearchHistoryUseCase(defaults: defaults),
            saveSearchHistoryUseCase: SaveSearchHistoryUseCase(defaults: defaults),
            fetchBookDetailUseCase: FetchBookDetailUseCase(
                sourceRepository: sourceRepository,
                runner: runner
            ),
            fetchChapterListUseCase: FetchChapterListUseCase(
                sourceRepository: sourceRepository,
                cacheRepository: cacheRepository,
                runner: runner
            ),
            fetchChapterContentUseCase: FetchChapterContentUseCase(
                environment: .current,
                sourceRepository: sourceRepository,
                cacheRepository: cacheRepository,
                runner: runner,
                contentCleaner: ContentCleaner()
            ),
            userDefaults: defaults,
            bookDataStore: BackupBookDataStore(
                comicProgress: SQLiteComicReadingProgressRepository(database: database),
                bookmarks: SQLiteBookmarkRepository(database: database),
                bookExtras: SQLiteBookExtraRepository(database: database)
            ),
            premiumGate: premiumGate,
            webDAVOperations: webDAVOperations,
            now: now
        )

        let cleanup = {
            defaults.removePersistentDomain(forName: suiteName)
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(
                    at: appSupportDirectory.appendingPathComponent(dbFilename + suffix)
                )
            }
            try? FileManager.default.removeItem(at: coverDirectory)
        }

        return TestFixture(database: database, viewModel: viewModel, defaults: defaults, cleanup: cleanup)
    }
}

private actor UploadCounter {
    private(set) var count = 0

    func increment() {
        count += 1
    }
}

private actor AsyncSignal {
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        signaled = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }

    func wait() async {
        if signaled { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}

private struct UnlockedPremiumStoreClient: PremiumStoreClient {
    func loadProducts(ids: [String]) async throws -> [PremiumProductInfo] { [] }

    func currentEntitlements() async -> [PremiumTransactionSnapshot] {
        [PremiumTransactionSnapshot(productID: PremiumProduct.proLifetime.rawValue)]
    }

    func purchase(productID: String) async throws -> PremiumPurchaseOutcome { .cancelled }

    func sync() async throws {}

    func transactionUpdates() -> AsyncStream<PremiumTransactionDelivery> {
        AsyncStream { $0.finish() }
    }
}

private struct UnusedSourceActionRunner: SourceActionRunning {
    private static func unusedError() -> Error {
        ReaderError.storageFailure("unused in WebDAV sync test")
    }

    func runSearch(
        source: NormalizedBookSource,
        keyword: String,
        page: Int
    ) async throws -> ([SearchBookItem], SourceRunReport) {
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
        throw Self.unusedError()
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

final class WebDAVBackupClientTests: XCTestCase {
    private static let jianguoyunNotFoundXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="no"?><d:error xmlns:d="DAV:" xmlns:s="http://ns.jianguoyun.com"><s:exception>ObjectNotFound</s:exception><s:message>The resource of this location does not exist</s:message></d:error>
    """

    override func tearDown() {
        MockWebDAVURLProtocol.reset()
        super.tearDown()
    }

    func testResolveDirectoryHandlesJianguoyunRootAndCustomPaths() {
        let davSlash = WebDAVBackupClient.resolveDirectory(from: "https://dav.jianguoyun.com/dav/")
        XCTAssertEqual(davSlash?.url.absoluteString, "https://dav.jianguoyun.com/dav/mtsk/")
        XCTAssertEqual(davSlash?.usedDefaultJianguoyunSubdirectory, true)

        let davNoSlash = WebDAVBackupClient.resolveDirectory(from: "https://dav.jianguoyun.com/dav")
        XCTAssertEqual(davNoSlash?.url.absoluteString, "https://dav.jianguoyun.com/dav/mtsk/")
        XCTAssertEqual(davNoSlash?.usedDefaultJianguoyunSubdirectory, true)

        let hostRoot = WebDAVBackupClient.resolveDirectory(from: "https://dav.jianguoyun.com/")
        XCTAssertEqual(hostRoot?.url.absoluteString, "https://dav.jianguoyun.com/dav/mtsk/")
        XCTAssertEqual(hostRoot?.usedDefaultJianguoyunSubdirectory, true)

        let custom = WebDAVBackupClient.resolveDirectory(from: "https://dav.jianguoyun.com/dav/MyBackups")
        XCTAssertEqual(custom?.url.absoluteString, "https://dav.jianguoyun.com/dav/MyBackups/")
        XCTAssertEqual(custom?.usedDefaultJianguoyunSubdirectory, false)

        let chinese = WebDAVBackupClient.resolveDirectory(from: "https://dav.jianguoyun.com/dav/我的坚果云/备份")
        XCTAssertNotNil(chinese)
        XCTAssertEqual(chinese?.usedDefaultJianguoyunSubdirectory, false)
        XCTAssertTrue(chinese?.url.absoluteString.hasSuffix("/") == true)

        let generic = WebDAVBackupClient.resolveDirectory(from: "https://webdav.example.com/backups")
        XCTAssertEqual(generic?.url.absoluteString, "https://webdav.example.com/backups/")
        XCTAssertEqual(generic?.usedDefaultJianguoyunSubdirectory, false)

        XCTAssertNil(WebDAVBackupClient.resolveDirectory(from: ""))
        XCTAssertNil(WebDAVBackupClient.resolveDirectory(from: "not-a-url"))
        XCTAssertNil(WebDAVBackupClient.resolveDirectory(from: "ftp://example.com/dav/"))
        XCTAssertFalse(
            WebDAVBackupConfiguration(endpoint: "not-a-url", username: "", password: "").isUsable
        )
    }

    func testUploadToJianguoyunRootCreatesDirectoryViaMKCOLAndRetriesPut() async throws {
        let recorder = MockRequestRecorder()

        MockWebDAVURLProtocol.setHandler { request in
            let method = request.httpMethod ?? ""
            let urlString = request.url?.absoluteString ?? ""
            let hasAuth = (request.value(forHTTPHeaderField: "Authorization") ?? "").hasPrefix("Basic ")
            let callIndex = recorder.record(method: method, url: urlString, hasAuth: hasAuth)

            switch callIndex {
            case 1:
                return (404, Data(Self.jianguoyunNotFoundXML.utf8))
            case 2:
                return (201, Data())
            case 3:
                return (201, Data())
            default:
                XCTFail("Unexpected request #\(callIndex): \(method) \(urlString)")
                return (500, Data())
            }
        }

        let client = WebDAVBackupClient(session: makeMockSession())
        let config = WebDAVBackupConfiguration(
            endpoint: "https://dav.jianguoyun.com/dav/",
            username: "user@example.com",
            password: "app-password"
        )
        let result = try await client.upload(
            data: Data("{\"version\":2}".utf8),
            suggestedFilename: "mtsk-backup-20261214-111200.mtskbackup",
            configuration: config
        )

        let recordedRequests = recorder.snapshot()
        XCTAssertEqual(
            result.finalURL.absoluteString,
            "https://dav.jianguoyun.com/dav/mtsk/mtsk-backup-20261214-111200.mtskbackup"
        )
        XCTAssertEqual(result.statusCode, 201)
        XCTAssertEqual(recordedRequests.map(\.method), ["PUT", "MKCOL", "PUT"])
        XCTAssertEqual(recordedRequests.map(\.url), [
            "https://dav.jianguoyun.com/dav/mtsk/mtsk-backup-20261214-111200.mtskbackup",
            "https://dav.jianguoyun.com/dav/mtsk/",
            "https://dav.jianguoyun.com/dav/mtsk/mtsk-backup-20261214-111200.mtskbackup"
        ])
        XCTAssertTrue(recordedRequests.allSatisfy(\.hasAuth))
    }

    func testUploadToMissingNestedDirectoryCreatesParentsBottomUpAndRetriesPut() async throws {
        let recorder = MockRequestRecorder()

        MockWebDAVURLProtocol.setHandler { request in
            let method = request.httpMethod ?? ""
            let urlString = request.url?.absoluteString ?? ""
            let callIndex = recorder.record(method: method, url: urlString, hasAuth: true)

            switch callIndex {
            case 1:
                return (404, Data(Self.jianguoyunNotFoundXML.utf8))
            case 2:
                return (409, Data())
            case 3:
                return (201, Data())
            case 4:
                return (201, Data())
            case 5:
                return (201, Data())
            default:
                XCTFail("Unexpected request #\(callIndex): \(method) \(urlString)")
                return (500, Data())
            }
        }

        let client = WebDAVBackupClient(session: makeMockSession())
        let config = WebDAVBackupConfiguration(
            endpoint: "https://dav.jianguoyun.com/dav/ReaderBackups/mtsk/",
            username: "user@example.com",
            password: "app-password"
        )
        let result = try await client.upload(
            data: Data("{\"version\":2}".utf8),
            suggestedFilename: "mtsk-backup.mtskbackup",
            configuration: config
        )

        let recordedRequests = recorder.snapshot()
        XCTAssertEqual(result.statusCode, 201)
        XCTAssertEqual(recordedRequests.map(\.method), ["PUT", "MKCOL", "MKCOL", "MKCOL", "PUT"])
        XCTAssertEqual(recordedRequests.map(\.url), [
            "https://dav.jianguoyun.com/dav/ReaderBackups/mtsk/mtsk-backup.mtskbackup",
            "https://dav.jianguoyun.com/dav/ReaderBackups/mtsk/",
            "https://dav.jianguoyun.com/dav/ReaderBackups/",
            "https://dav.jianguoyun.com/dav/ReaderBackups/mtsk/",
            "https://dav.jianguoyun.com/dav/ReaderBackups/mtsk/mtsk-backup.mtskbackup"
        ])
    }

    func testListBackupsOnJianguoyunRootTreatsMissingDefaultFolderAsEmpty() async throws {
        let recorder = MockRequestRecorder()
        MockWebDAVURLProtocol.setHandler { request in
            _ = recorder.record(
                method: request.httpMethod ?? "",
                url: request.url?.absoluteString ?? "",
                hasAuth: true
            )
            return (404, Data(Self.jianguoyunNotFoundXML.utf8))
        }

        let client = WebDAVBackupClient(session: makeMockSession())
        let config = WebDAVBackupConfiguration(
            endpoint: "https://dav.jianguoyun.com/dav/",
            username: "user@example.com",
            password: "app-password"
        )
        let files = try await client.listBackups(configuration: config)

        XCTAssertEqual(recorder.snapshot().first?.url, "https://dav.jianguoyun.com/dav/mtsk/")
        XCTAssertTrue(files.isEmpty)
    }

    func testConciseErrorBodyExtractsJianguoyunXMLError() {
        let concise = WebDAVBackupClient.conciseErrorBody(Self.jianguoyunNotFoundXML)
        XCTAssertEqual(concise, "ObjectNotFound: The resource of this location does not exist")
        XCTAssertEqual(
            WebDAVBackupClient.conciseErrorBody("Internal Server Error"),
            "Internal Server Error"
        )
    }

    func testUploadRejectsMissingPasswordWhenUsernameIsProvided() async {
        let client = WebDAVBackupClient(session: makeMockSession())
        let config = WebDAVBackupConfiguration(
            endpoint: "https://dav.jianguoyun.com/dav/",
            username: "user@example.com",
            password: "   \n"
        )

        do {
            _ = try await client.upload(
                data: Data("{}".utf8),
                suggestedFilename: "mtsk-backup.mtskbackup",
                configuration: config
            )
            XCTFail("Expected missingPassword error")
        } catch let error as WebDAVBackupError {
            if case .missingPassword = error {
                // Expected
            } else {
                XCTFail("Unexpected WebDAVBackupError: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testUploadTrimsJianguoyunPasswordWhitespaceInBasicAuthHeader() async throws {
        let recorder = MockRequestRecorder()
        let expectedToken = Data("user@example.com:app-password".utf8).base64EncodedString()
        let expectedHeader = "Basic \(expectedToken)"

        MockWebDAVURLProtocol.setHandler { request in
            let matchesExpectedAuth = request.value(forHTTPHeaderField: "Authorization") == expectedHeader
            _ = recorder.record(
                method: request.httpMethod ?? "",
                url: request.url?.absoluteString ?? "",
                hasAuth: matchesExpectedAuth
            )
            return (201, Data())
        }

        let client = WebDAVBackupClient(session: makeMockSession())
        let config = WebDAVBackupConfiguration(
            endpoint: "https://dav.jianguoyun.com/dav/",
            username: " user@example.com ",
            password: " app-password \n"
        )
        let result = try await client.upload(
            data: Data("{}".utf8),
            suggestedFilename: "mtsk-backup.mtskbackup",
            configuration: config
        )

        XCTAssertEqual(result.statusCode, 201)
        XCTAssertEqual(recorder.snapshot().first?.hasAuth, true)
    }

    @MainActor
    func testRestoringWebDAVAccountCannotClaimPreviousAccountsLegacyCredential() throws {
        let name = "webdav-legacy-scope-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let endpoint = "https://dav.example.invalid/backup/"
        defaults.set(endpoint, forKey: "webdav.endpoint")
        defaults.set("original", forKey: "webdav.username")

        try MeViewModel.applyBackupSettings(
            [BackupSettingRecord(key: "webdav.username", kind: .string, value: "restored")],
            userDefaults: defaults
        )

        XCTAssertEqual(defaults.string(forKey: "webdav.username"), "restored")
        XCTAssertFalse(WebDAVCredentialStore.canMigrateLegacyPassword(for: endpoint, username: "restored", defaults: defaults))
        XCTAssertTrue(WebDAVCredentialStore.canMigrateLegacyPassword(for: endpoint, username: "original", defaults: defaults))
    }

    func testBasicAuthenticationChallengeMustMatchConfiguredServerAndDirectory() throws {
        let endpoint = try XCTUnwrap(URL(string: "https://dav.example.invalid:8443/backup/"))
        let policy = try XCTUnwrap(WebDAVURLTrustPolicy(endpoint: endpoint))
        let authorization = NSURLAuthenticationMethodHTTPBasic
        let server = URLProtectionSpace(host: "dav.example.invalid", port: 8443, protocol: "https",
                                        realm: nil, authenticationMethod: authorization)
        let otherServer = URLProtectionSpace(host: "other.example.invalid", port: 8443, protocol: "https",
                                             realm: nil, authenticationMethod: authorization)
        let otherPort = URLProtectionSpace(host: "dav.example.invalid", port: 443, protocol: "https",
                                           realm: nil, authenticationMethod: authorization)
        let proxy = URLProtectionSpace(proxyHost: "dav.example.invalid", port: 8443, type: NSURLProtectionSpaceHTTPSProxy,
                                       realm: nil, authenticationMethod: authorization)
        let outsideDirectory = try XCTUnwrap(URL(string: "https://dav.example.invalid:8443/other/"))

        XCTAssertTrue(policy.allowsBasicAuthentication(in: server, requestURL: endpoint))
        XCTAssertFalse(policy.allowsBasicAuthentication(in: otherServer, requestURL: endpoint))
        XCTAssertFalse(policy.allowsBasicAuthentication(in: otherPort, requestURL: endpoint))
        XCTAssertFalse(policy.allowsBasicAuthentication(in: proxy, requestURL: endpoint))
        XCTAssertFalse(policy.allowsBasicAuthentication(in: server, requestURL: outsideDirectory))
    }

    func testURLTrustPolicyAllowsCollectionForCreationOnlyWithinConfiguredPrefix() throws {
        let root = try XCTUnwrap(URL(string: "https://dav.jianguoyun.com/dav/ReaderBackups/mtsk/"))
        let policy = try XCTUnwrap(WebDAVURLTrustPolicy(endpoint: root))

        XCTAssertTrue(policy.allowsCollectionForCreation(try XCTUnwrap(URL(string: "https://dav.jianguoyun.com/dav/ReaderBackups/"))))
        XCTAssertTrue(policy.allowsCollectionForCreation(try XCTUnwrap(URL(string: "https://dav.jianguoyun.com/dav/ReaderBackups/mtsk/"))))
        XCTAssertFalse(policy.allowsCollectionForCreation(try XCTUnwrap(URL(string: "https://dav.jianguoyun.com/"))))
        XCTAssertFalse(policy.allowsCollectionForCreation(try XCTUnwrap(URL(string: "https://dav.jianguoyun.com/dav/Other/"))))
        XCTAssertFalse(policy.allowsCollectionForCreation(try XCTUnwrap(URL(string: "https://dav.jianguoyun.com/dav/ReaderBackups/mtsk/child/"))))
        XCTAssertFalse(policy.allowsCollectionForCreation(try XCTUnwrap(URL(string: "https://evil.example.com/dav/ReaderBackups/"))))
    }

    // MARK: - Credential Isolation & Legacy Fallback

    func testPastingNewServerURLClearsPriorPasswordAndNeverSendsOldCredentialToTargetB() async {
        let backend = InMemoryWebDAVSecretBackend()
        let vault = WebDAVCredentialVault(backend: backend)
        let serverA = "https://server-a.example.com/dav/"
        let serverB = "https://server-b.example.com/dav/"
        vault.save(password: "temp-secret-A", for: serverA, username: "alice")

        var state = WebDAVCredentialFormState()
        state.loadInitial(endpoint: serverA, username: "alice", vault: vault)
        XCTAssertEqual(state.password, "temp-secret-A")

        // Even before onChange runs, configuration/displayedPassword for Server B refuses Server A's secret.
        XCTAssertEqual(state.displayedPassword(endpoint: serverB, username: "alice"), "")
        XCTAssertEqual(state.configuration(endpoint: serverB, username: "alice").password, "")

        // Full-string paste from Server A -> Server B (never passing through empty).
        let changed = state.handleEndpointChange(serverB, username: "alice", vault: vault)
        XCTAssertTrue(changed)
        XCTAssertEqual(state.password, "")
        XCTAssertFalse(state.isConfirmedSaved)

        let recorder = MockRequestRecorder()
        MockWebDAVURLProtocol.setHandler { request in
            _ = recorder.record(
                method: request.httpMethod ?? "",
                url: request.url?.absoluteString ?? "",
                hasAuth: request.value(forHTTPHeaderField: "Authorization") != nil,
                authorizationHeader: request.value(forHTTPHeaderField: "Authorization")
            )
            return (201, Data())
        }

        let client = WebDAVBackupClient(session: makeMockSession())
        let serverBConfig = state.configuration(endpoint: serverB, username: "alice")
        XCTAssertEqual(serverBConfig.password, "")

        do {
            _ = try await client.listBackups(configuration: serverBConfig)
            XCTFail("Expected missingPassword error when listing Server B without entering Server B password")
        } catch let error as WebDAVBackupError {
            if case .missingPassword = error {
                // Expected
            } else {
                XCTFail("Unexpected WebDAVBackupError: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await client.upload(
                data: Data("{}".utf8),
                suggestedFilename: "mtsk-backup.mtskbackup",
                configuration: serverBConfig
            )
            XCTFail("Expected missingPassword error when uploading to Server B without entering Server B password")
        } catch let error as WebDAVBackupError {
            if case .missingPassword = error {
                // Expected
            } else {
                XCTFail("Unexpected WebDAVBackupError: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertTrue(recorder.snapshot().isEmpty, "Server B must receive zero requests containing Server A's password")
        XCTAssertEqual(vault.password(for: serverB, username: "alice"), "")
        XCTAssertEqual(vault.password(for: serverA, username: "alice"), "temp-secret-A")
    }

    func testSameHostSubdirectoryChangeClearsPasswordWhileEquivalentDirectoryFormsReuseIt() async throws {
        let backend = InMemoryWebDAVSecretBackend()
        let vault = WebDAVCredentialVault(backend: backend)
        let jianguoyunRoot = "https://dav.jianguoyun.com/dav"
        let jianguoyunCanonical = "https://dav.jianguoyun.com/dav/mtsk/"
        let jianguoyunUppercaseDefaultPort = "HTTPS://DAV.JIANGUOYUN.COM:443/dav/mtsk"
        let jianguoyunOtherSubdir = "https://dav.jianguoyun.com/dav/other-folder/"
        vault.save(password: "temp-jianguo-pass", for: jianguoyunRoot, username: "alice@example.com")

        var state = WebDAVCredentialFormState()
        state.loadInitial(endpoint: jianguoyunRoot, username: "alice@example.com", vault: vault)
        XCTAssertEqual(state.password, "temp-jianguo-pass")

        // Confirmed-equivalent directory forms for the SAME server + account keep the password.
        XCTAssertFalse(state.handleEndpointChange(jianguoyunCanonical, username: "alice@example.com", vault: vault))
        XCTAssertEqual(state.password, "temp-jianguo-pass")
        XCTAssertFalse(state.handleEndpointChange(jianguoyunUppercaseDefaultPort, username: "alice@example.com", vault: vault))
        XCTAssertEqual(state.password, "temp-jianguo-pass")

        // Same host, different subdirectory is NOT equivalent -> clears password.
        XCTAssertTrue(state.handleEndpointChange(jianguoyunOtherSubdir, username: "alice@example.com", vault: vault))
        XCTAssertEqual(state.password, "")

        let recorder = MockRequestRecorder()
        MockWebDAVURLProtocol.setHandler { request in
            _ = recorder.record(
                method: request.httpMethod ?? "",
                url: request.url?.absoluteString ?? "",
                hasAuth: request.value(forHTTPHeaderField: "Authorization") != nil,
                authorizationHeader: request.value(forHTTPHeaderField: "Authorization")
            )
            return (201, Data())
        }

        let client = WebDAVBackupClient(session: makeMockSession())
        do {
            _ = try await client.upload(
                data: Data("{}".utf8),
                suggestedFilename: "mtsk-backup.mtskbackup",
                configuration: state.configuration(endpoint: jianguoyunOtherSubdir, username: "alice@example.com")
            )
            XCTFail("Expected missingPassword error for different subdirectory on same host")
        } catch WebDAVBackupError.missingPassword {
            // Expected
        }
        XCTAssertTrue(recorder.snapshot().isEmpty)

        // Generic multi-tenant host: /dav/alice/ -> /dav/bob/ also isolates credentials.
        let tenantA = "https://cloud.example.com/dav/alice/"
        let tenantB = "https://cloud.example.com/dav/bob/"
        vault.save(password: "tenant-A-pass", for: tenantA, username: "shared-user")
        state.loadInitial(endpoint: tenantA, username: "shared-user", vault: vault)
        XCTAssertEqual(state.password, "tenant-A-pass")
        XCTAssertTrue(state.handleEndpointChange(tenantB, username: "shared-user", vault: vault))
        XCTAssertEqual(state.password, "")
        XCTAssertEqual(vault.password(for: tenantB, username: "shared-user"), "")
    }

    func testSwitchingUsernameIsolatesAccountsAndMigratesLegacyEndpointOnlyEntrySafely() async throws {
        let backend = InMemoryWebDAVSecretBackend()
        let vault = WebDAVCredentialVault(backend: backend)
        let endpoint = "https://dav.jianguoyun.com/dav/"
        let canonical = "https://dav.jianguoyun.com/dav/mtsk/"

        // Seed ONLY legacy endpoint-only Keychain entries (no v2 account-scoped entry yet).
        backend.write("legacy-alice-secret", accountKey: endpoint)
        backend.write("legacy-alice-secret", accountKey: canonical)

        // Backward-compatible initial load claims legacy secret for alice and migrates it to v2.
        var state = WebDAVCredentialFormState()
        state.loadInitial(endpoint: endpoint, username: "alice", vault: vault)
        XCTAssertEqual(state.password, "legacy-alice-secret")
        XCTAssertNil(backend.read(accountKey: endpoint))
        XCTAssertNil(backend.read(accountKey: canonical))

        // Switching username to bob on the same server must clear password and never inherit alice's secret.
        XCTAssertTrue(state.handleUsernameChange("bob", endpoint: endpoint, vault: vault))
        XCTAssertEqual(state.password, "")
        XCTAssertEqual(vault.password(for: endpoint, username: "bob"), "")

        let recorder = MockRequestRecorder()
        MockWebDAVURLProtocol.setHandler { request in
            _ = recorder.record(
                method: request.httpMethod ?? "",
                url: request.url?.absoluteString ?? "",
                hasAuth: request.value(forHTTPHeaderField: "Authorization") != nil,
                authorizationHeader: request.value(forHTTPHeaderField: "Authorization")
            )
            return (201, Data())
        }

        let client = WebDAVBackupClient(session: makeMockSession())
        do {
            _ = try await client.upload(
                data: Data("{}".utf8),
                suggestedFilename: "mtsk-backup.mtskbackup",
                configuration: state.configuration(endpoint: endpoint, username: "bob")
            )
            XCTFail("Expected missingPassword error for switched username bob")
        } catch WebDAVBackupError.missingPassword {
            // Expected
        }
        XCTAssertTrue(recorder.snapshot().isEmpty)

        // Saving bob's own confirmed password keeps alice and bob completely isolated.
        state.updatePassword("bob-own-secret", endpoint: endpoint, username: "bob")
        let bobConfig = state.configuration(endpoint: endpoint, username: "bob")
        _ = try await client.upload(
            data: Data("{}".utf8),
            suggestedFilename: "mtsk-backup.mtskbackup",
            configuration: bobConfig
        )
        state.commitConfirmedPassword(for: bobConfig, vault: vault)

        let expectedBobAuth = "Basic \(Data("bob:bob-own-secret".utf8).base64EncodedString())"
        let forbiddenAliceAuth = "Basic \(Data("alice:legacy-alice-secret".utf8).base64EncodedString())"
        let recorded = recorder.snapshot()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.authorizationHeader, expectedBobAuth)
        XCTAssertNotEqual(recorded.first?.authorizationHeader, forbiddenAliceAuth)

        // Switching back to alice restores alice's own migrated secret; switching to charlie clears to empty.
        XCTAssertTrue(state.handleUsernameChange("alice", endpoint: endpoint, vault: vault))
        XCTAssertEqual(state.password, "legacy-alice-secret")
        XCTAssertTrue(state.handleUsernameChange("charlie", endpoint: endpoint, vault: vault))
        XCTAssertEqual(state.password, "")
    }

    func testAutoSyncToggleAndFailedAuthDoNotPersistUnconfirmedCredentials() async throws {
        let backend = InMemoryWebDAVSecretBackend()
        let vault = WebDAVCredentialVault(backend: backend)
        let serverA = "https://server-a.example.com/dav/"
        let serverB = "https://server-b.example.com/dav/"
        vault.save(password: "temp-secret-A", for: serverA, username: "alice")

        var state = WebDAVCredentialFormState()
        state.loadInitial(endpoint: serverA, username: "alice", vault: vault)
        XCTAssertEqual(state.password, "temp-secret-A")

        // Switch to Server B and toggle auto-sync -> must NOT save Server A's password under Server B.
        XCTAssertTrue(state.handleEndpointChange(serverB, username: "alice", vault: vault))
        state.handleAutoSyncToggle()
        XCTAssertEqual(vault.password(for: serverB, username: "alice"), "")

        // Enter unconfirmed draft password for Server B and toggle auto-sync -> still NOT saved.
        state.updatePassword("draft-unconfirmed-B", endpoint: serverB, username: "alice")
        state.handleAutoSyncToggle()
        XCTAssertEqual(vault.password(for: serverB, username: "alice"), "")
        XCTAssertFalse(state.isConfirmedSaved)

        let recorder = MockRequestRecorder()
        let serverAAuth = "Basic \(Data("alice:temp-secret-A".utf8).base64EncodedString())"
        MockWebDAVURLProtocol.setHandler { request in
            let auth = request.value(forHTTPHeaderField: "Authorization")
            let callIndex = recorder.record(
                method: request.httpMethod ?? "",
                url: request.url?.absoluteString ?? "",
                hasAuth: auth != nil,
                authorizationHeader: auth
            )
            return callIndex == 1 ? (401, Data("Unauthorized".utf8)) : (201, Data())
        }

        let client = WebDAVBackupClient(session: makeMockSession())

        // Failed 401 attempt must NOT persist the rejected password.
        do {
            _ = try await client.upload(
                data: Data("{}".utf8),
                suggestedFilename: "mtsk-backup.mtskbackup",
                configuration: state.configuration(endpoint: serverB, username: "alice")
            )
            XCTFail("Expected 401 uploadFailed")
        } catch WebDAVBackupError.uploadFailed(let status, _) {
            XCTAssertEqual(status, 401)
        }
        XCTAssertEqual(vault.password(for: serverB, username: "alice"), "")

        // Confirmed 201 attempt persists Server B's own password without affecting Server A.
        state.updatePassword("confirmed-secret-B", endpoint: serverB, username: "alice")
        let confirmedConfig = state.configuration(endpoint: serverB, username: "alice")
        let uploadResult = try await client.upload(
            data: Data("{}".utf8),
            suggestedFilename: "mtsk-backup.mtskbackup",
            configuration: confirmedConfig
        )
        XCTAssertEqual(uploadResult.statusCode, 201)
        state.commitConfirmedPassword(for: confirmedConfig, vault: vault)

        XCTAssertTrue(state.isConfirmedSaved)
        XCTAssertEqual(vault.password(for: serverB, username: "alice"), "confirmed-secret-B")
        XCTAssertEqual(vault.password(for: serverA, username: "alice"), "temp-secret-A")

        // Verify Server B NEVER received Server A's Authorization header in any request.
        let recorded = recorder.snapshot()
        XCTAssertEqual(recorded.count, 2)
        XCTAssertTrue(recorded.allSatisfy { $0.authorizationHeader != serverAAuth })
        XCTAssertEqual(
            recorded.last?.authorizationHeader,
            "Basic \(Data("alice:confirmed-secret-B".utf8).base64EncodedString())"
        )

        // Switching to anonymous Server C (empty username) sends NO Authorization header at all.
        let serverC = "https://anon-c.example.com/dav/"
        XCTAssertTrue(state.handleEndpointChange(serverC, username: "", vault: vault))
        XCTAssertEqual(state.password, "")
        let anonResult = try await client.upload(
            data: Data("{}".utf8),
            suggestedFilename: "mtsk-backup.mtskbackup",
            configuration: state.configuration(endpoint: serverC, username: "")
        )
        XCTAssertEqual(anonResult.statusCode, 201)
        XCTAssertNil(recorder.snapshot().last?.authorizationHeader)
    }

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockWebDAVURLProtocol.self]
        return URLSession(configuration: config)
    }
}

private final class MockWebDAVURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, Data)

    private static let lock = NSLock()
    private static var handler: Handler?

    static func setHandler(_ newHandler: @escaping Handler) {
        lock.lock()
        handler = newHandler
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        handler = nil
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.lock.lock()
        let currentHandler = Self.handler
        Self.lock.unlock()

        guard let currentHandler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        do {
            let (statusCode, body) = try currentHandler(request)
            let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty {
                client?.urlProtocol(self, didLoad: body)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class InMemoryWebDAVSecretBackend: WebDAVSecretBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func read(accountKey: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[accountKey]
    }

    @discardableResult
    func write(_ password: String, accountKey: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if password.isEmpty {
            storage.removeValue(forKey: accountKey)
        } else {
            storage[accountKey] = password
        }
        return true
    }

    func delete(accountKey: String) {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: accountKey)
    }
}

private final class MockRequestRecorder: @unchecked Sendable {
    struct Entry {
        let method: String
        let url: String
        let hasAuth: Bool
        let authorizationHeader: String?
    }

    private let lock = NSLock()
    private var entries: [Entry] = []

    func record(
        method: String,
        url: String,
        hasAuth: Bool,
        authorizationHeader: String? = nil
    ) -> Int {
        lock.lock()
        entries.append(
            Entry(
                method: method,
                url: url,
                hasAuth: hasAuth,
                authorizationHeader: authorizationHeader
            )
        )
        let count = entries.count
        lock.unlock()
        return count
    }

    func snapshot() -> [Entry] {
        lock.lock()
        let copy = entries
        lock.unlock()
        return copy
    }
}
