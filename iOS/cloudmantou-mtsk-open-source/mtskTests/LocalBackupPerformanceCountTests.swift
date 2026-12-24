import Foundation
import XCTest
@testable import mtsk

/// 按书库规模核对查询、索引写入和通知次数。
final class LocalBackupPerformanceCountTests: XCTestCase {
    @MainActor
    func testRestoreQueryAndIndexWriteCountsAcrossLibrarySizes() async throws {
        for count in [0, 1, 100, 1_000] {
            try await verifyCounts(bookCount: count)
        }
    }

    @MainActor
    private func verifyCounts(bookCount: Int) async throws {
        let token = UUID().uuidString
        let suiteName = "LocalBackupPerfCounts.\(token)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalBackupPerf-\(token)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let dbFilename = "perf-counts-\(token).sqlite"
        let appSupportDir = try XCTUnwrap(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ).appendingPathComponent("mtsk", isDirectory: true)
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: appSupportDir.appendingPathComponent(dbFilename + suffix))
            }
        }

        let container = DependencyContainer(databaseFilename: dbFilename)
        let spy = CountingProgressRepository(base: container.progressRepository)
        let indexCounter = AtomicCounter()
        let localPublishCounter = AtomicCounter()
        let localLibrary = LocalBookLibrary(
            rootURL: tempRoot,
            indexWriter: { data, url in
                indexCounter.increment()
                try data.write(to: url, options: .atomic)
            }
        )
        localLibrary.onReadingChange = { localPublishCounter.increment() }

        let baseDate = Date(timeIntervalSince1970: 1_730_000_000)
        var onlineBooks: [BackupShelfBookRecord] = []
        var onlineProgress: [BackupOnlineProgressRecord] = []
        var groupAssignments: [BackupBookGroupAssignment] = []
        var localBooks: [LocalBook] = []
        var localProgress: [BackupLocalProgressRecord] = []

        for i in 0..<bookCount {
            let bookID = "src::book-\(i)"
            onlineBooks.append(BackupShelfBookRecord(
                bookID: bookID, bookTitle: "书\(i)", author: "作者",
                coverURL: "", createdAt: baseDate, updatedAt: baseDate
            ))
            onlineProgress.append(BackupOnlineProgressRecord(
                bookID: bookID, bookTitle: "书\(i)", author: "作者",
                coverURL: "", chapterURL: "https://example.com/\(i)/c1",
                chapterTitle: "第1章", offset: Double(i),
                createdAt: baseDate, updatedAt: baseDate.addingTimeInterval(10),
                locator: nil
            ))
            groupAssignments.append(BackupBookGroupAssignment(scope: .online, bookID: bookID, groupID: "grp-a"))

            let localID = String(format: "%064x", i + 1)
            localBooks.append(LocalBook(
                id: localID, title: "本地书\(i)", author: "作者",
                format: .txt, chapters: [], navigation: [],
                coverPath: nil, importedAt: baseDate,
                chapterIndex: 0, progression: 0, lastReadAt: baseDate
            ))
            groupAssignments.append(BackupBookGroupAssignment(scope: .local, bookID: localID, groupID: "grp-local"))
            localProgress.append(BackupLocalProgressRecord(
                bookID: localID, chapterIndex: 0, progression: 0.5,
                lastReadAt: baseDate.addingTimeInterval(20),
                lastResourcePath: nil, textOffset: 42, comicPageOffset: nil
            ))
        }

        // 预置本地库索引文件，避免首次加载噪音计入恢复写入统计
        if !localBooks.isEmpty {
            let data = try JSONEncoder().encode(localBooks)
            try data.write(to: tempRoot.appendingPathComponent("library.json"), options: .atomic)
        }
        await localLibrary.load()

        let saveSearch = SaveSearchHistoryUseCase(defaults: defaults)
        let writer = LocalBackupModuleWriter(
            sourceRepository: container.sourceRepository,
            progressRepository: spy,
            bookDataStore: container.backupBookDataStore,
            saveSearchHistoryUseCase: saveSearch,
            localLibrary: localLibrary,
            userDefaults: defaults,
            appearanceLibrary: nil
        )

        let shelfNotifyCount = AtomicCounter()
        let shelfObserver = NotificationCenter.default.addObserver(forName: .bookshelfDidChange, object: nil, queue: nil) { _ in
            shelfNotifyCount.increment()
        }
        defer { NotificationCenter.default.removeObserver(shelfObserver) }

        func resetCounters() async {
            await spy.reset()
            indexCounter.reset()
            localPublishCounter.reset()
            shelfNotifyCount.reset()
        }

        func prepare(_ payload: LocalBackupArchivePayload) -> PreparedLocalBackupRestore {
            let normalized = NormalizedLocalBackupData(payload: payload)
            return PreparedLocalBackupRestore(
                fileName: "counts.mtskarchive", exportedAt: baseDate, sourceFormat: .archive,
                descriptors: LocalBackupRestorePlanBuilder.buildDescriptors(for: normalized),
                normalized: normalized
            )
        }

        // 1. 纯设置恢复：在线/本地查询与写入均必须为 0
        await resetCounters()
        var settingsPayload = LocalBackupArchivePayload()
        settingsPayload.searchSettings = [BackupSettingRecord(key: "search_showHis", kind: .bool, value: "false")]
        let settingsPrepared = prepare(settingsPayload)
        _ = await writer.restore(prepared: settingsPrepared, selectedItems: [.searchSettings])
        let sFetch = await spy.fetchAllCount
        let sIDs = await spy.fetchAllBookIDsCount
        XCTAssertEqual(sFetch, 0)
        XCTAssertEqual(sIDs, 0)
        XCTAssertEqual(indexCounter.value, 0)
        XCTAssertEqual(localPublishCounter.value, 0)
        XCTAssertEqual(shelfNotifyCount.value, 0)

        // 2. 仅分组恢复：在线仅走 ID-only 查询（0 次 fetchAll），本地至多写 1 次索引，重复恢复 0 写入
        await resetCounters()
        var groupsPayload = LocalBackupArchivePayload()
        groupsPayload.bookshelfGroups = BackupBookshelfGroupsPayload(customGroupsJSON: nil, assignments: groupAssignments)
        let groupsPrepared = prepare(groupsPayload)
        _ = await writer.restore(prepared: groupsPrepared, selectedItems: [.bookshelfGroups])
        let gFetch = await spy.fetchAllCount
        let gIDs = await spy.fetchAllBookIDsCount
        XCTAssertEqual(gFetch, 0)
        XCTAssertEqual(gIDs, bookCount == 0 ? 0 : 1)
        XCTAssertLessThanOrEqual(indexCounter.value, bookCount == 0 ? 0 : 1)
        XCTAssertLessThanOrEqual(localPublishCounter.value, bookCount == 0 ? 0 : 1)

        await resetCounters()
        _ = await writer.restore(prepared: groupsPrepared, selectedItems: [.bookshelfGroups])
        XCTAssertEqual(indexCounter.value, 0)
        XCTAssertEqual(localPublishCounter.value, 0)

        // 3. 全选在线+本地恢复：fetchAll 至多 1 次，ID-only 为 0 次（复用在线索引），本地进度至多写 1 次
        await resetCounters()
        var fullPayload = LocalBackupArchivePayload()
        fullPayload.bookshelf = BackupBookshelfPayload(onlineBooks: onlineBooks, onlineExtras: [], readingModeOverrideJSON: nil, localMetadata: [])
        fullPayload.bookshelfGroups = BackupBookshelfGroupsPayload(customGroupsJSON: nil, assignments: groupAssignments)
        fullPayload.readingProgress = BackupReadingProgressPayload(online: onlineProgress, comic: [], local: localProgress)
        fullPayload.bookmarks = []
        let fullPrepared = prepare(fullPayload)
        let report = await writer.restore(
            prepared: fullPrepared,
            selectedItems: [.bookshelf, .bookshelfGroups, .readingProgress, .bookmarks]
        )
        let fFetch = await spy.fetchAllCount
        let fIDs = await spy.fetchAllBookIDsCount
        XCTAssertLessThanOrEqual(fFetch, bookCount == 0 ? 0 : 1)
        XCTAssertEqual(fIDs, 0)
        XCTAssertLessThanOrEqual(indexCounter.value, bookCount == 0 ? 0 : 1)
        XCTAssertLessThanOrEqual(shelfNotifyCount.value, bookCount == 0 ? 0 : 1)
        XCTAssertTrue(report.failedItems.isEmpty)
        XCTAssertEqual(localLibrary.books.count, bookCount)
        XCTAssertTrue(localLibrary.books.allSatisfy { $0.progression == 0.5 && $0.textOffset == 42 })
        await resetCounters()
        _ = await writer.restore(prepared: fullPrepared, selectedItems: [.readingProgress])
        XCTAssertEqual(indexCounter.value, 0)
        XCTAssertEqual(localPublishCounter.value, 0)
    }
}

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int {
        lock.lock(); defer { lock.unlock() }
        return storage
    }

    func increment() {
        lock.lock(); storage += 1; lock.unlock()
    }

    func reset() {
        lock.lock(); storage = 0; lock.unlock()
    }
}

private actor CountingProgressRepository: ProgressRepositoryProtocol {
    private let base: any ProgressRepositoryProtocol
    private(set) var fetchAllCount = 0
    private(set) var fetchAllBookIDsCount = 0
    private(set) var countCallCount = 0
    private(set) var saveReplacingNewerCount = 0

    init(base: any ProgressRepositoryProtocol) {
        self.base = base
    }

    func reset() {
        fetchAllCount = 0
        fetchAllBookIDsCount = 0
        countCallCount = 0
        saveReplacingNewerCount = 0
    }

    func fetch(bookID: String) async throws -> ReadingProgressEntry? { try await base.fetch(bookID: bookID) }
    func fetchAll(limit: Int) async throws -> [ReadingProgressEntry] {
        fetchAllCount += 1
        return try await base.fetchAll(limit: limit)
    }
    func fetchBookshelf(limit: Int) async throws -> [ReadingProgressEntry] { try await base.fetchBookshelf(limit: limit) }
    func fetchBookshelfProgress(limit: Int) async throws -> [BookshelfProgressSnapshot] { try await base.fetchBookshelfProgress(limit: limit) }
    func save(_ entry: ReadingProgressEntry) async throws { try await base.save(entry) }
    func saveToBookshelf(_ entry: ReadingProgressEntry, groupID: String?) async throws { try await base.saveToBookshelf(entry, groupID: groupID) }
    func saveReplacingNewer(_ entry: ReadingProgressEntry) async throws {
        saveReplacingNewerCount += 1
        try await base.saveReplacingNewer(entry)
    }
    func remove(bookID: String) async throws { try await base.remove(bookID: bookID) }
    func count() async throws -> Int {
        countCallCount += 1
        return try await base.count()
    }
    func countBookshelf() async throws -> Int { try await base.countBookshelf() }
    func fetchAllBookIDs() async throws -> Set<String> {
        fetchAllBookIDsCount += 1
        return try await base.fetchAllBookIDs()
    }
}
