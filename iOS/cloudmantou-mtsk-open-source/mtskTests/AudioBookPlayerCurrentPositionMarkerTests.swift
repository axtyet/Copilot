import AVFoundation
import Foundation
import XCTest
@testable import mtsk

/// PR #177 评审回归：两个「当前位置」入口必须读取当前 readyToPlay 条目的即时时长与位置，
/// 并在续播 seek、加载、缓冲、失败等未就绪窗口内拒绝保存。
@MainActor
final class AudioBookPlayerCurrentPositionMarkerTests: XCTestCase {

    func testSameChapterRefreshDoesNotSaveUntilNewItemRestoresPosition() throws {
        let context = try makeContext(intro: 15, outro: 5)
        defer { context.cleanUp() }

        // 旧条目已就绪，ViewModel 缓存了 500 秒时长。
        context.snapshotBox.snapshot = Self.snapshot(
            itemStatus: .readyToPlay,
            playerStatus: .readyToPlay,
            timeControlStatus: .paused,
            duration: 500,
            position: 200
        )
        context.viewModel.applyCurrentItemSnapshot(context.snapshotBox.snapshot!)
        XCTAssertEqual(context.viewModel.duration, 500)
        XCTAssertTrue(context.viewModel.canSetSkipFromCurrentPosition)

        // 同章重取流：旧 duration 仍在，新条目尚未 readyToPlay，且续播位置尚未恢复。
        context.snapshotBox.snapshot = Self.snapshot(
            itemStatus: .unknown,
            playerStatus: .unknown,
            timeControlStatus: .waitingToPlayAtSpecifiedRate,
            duration: 0,
            position: 0
        )
        context.viewModel.pendingResumeTime = 200
        context.viewModel.refreshCurrentPositionMarkerAvailability()
        XCTAssertEqual(context.viewModel.duration, 500)
        XCTAssertFalse(context.viewModel.canSetSkipFromCurrentPosition)

        context.viewModel.setIntroFromCurrentPosition()
        context.viewModel.setOutroFromCurrentPosition()
        XCTAssertEqual(context.savedSettings, .init(intro: 15, outro: 5))

        // 新条目 readyToPlay，实际时长为 400 秒，但初始 seek 还没完成，
        // 仍不能用位置 0 或旧时长 500 秒覆盖旧配置。
        context.snapshotBox.snapshot = Self.snapshot(
            itemStatus: .readyToPlay,
            playerStatus: .readyToPlay,
            timeControlStatus: .paused,
            duration: 400,
            position: 0
        )
        context.viewModel.applyCurrentItemSnapshot(context.snapshotBox.snapshot!)
        context.viewModel.pendingResumeTime = nil
        context.viewModel.isRestoringPosition = true
        context.viewModel.refreshCurrentPositionMarkerAvailability()
        XCTAssertEqual(context.viewModel.duration, 400)
        XCTAssertFalse(context.viewModel.canSetSkipFromCurrentPosition)

        context.viewModel.setIntroFromCurrentPosition()
        context.viewModel.setOutroFromCurrentPosition()
        XCTAssertEqual(context.savedSettings, .init(intro: 15, outro: 5))

        // 恢复到实际 200 秒后，暂停与播放都按当前条目的 400 秒时长与 200 秒位置计算。
        context.viewModel.isRestoringPosition = false
        context.snapshotBox.snapshot = Self.snapshot(
            itemStatus: .readyToPlay,
            playerStatus: .readyToPlay,
            timeControlStatus: .paused,
            duration: 400,
            position: 200
        )
        context.viewModel.refreshCurrentPositionMarkerAvailability()
        XCTAssertTrue(context.viewModel.canSetSkipFromCurrentPosition)
        context.viewModel.setIntroFromCurrentPosition()
        XCTAssertEqual(context.savedSettings, .init(intro: 200, outro: 5))

        context.snapshotBox.snapshot = Self.snapshot(
            itemStatus: .readyToPlay,
            playerStatus: .readyToPlay,
            timeControlStatus: .playing,
            duration: 400,
            position: 200
        )
        context.viewModel.refreshCurrentPositionMarkerAvailability()
        XCTAssertTrue(context.viewModel.canSetSkipFromCurrentPosition)
        context.viewModel.setOutroFromCurrentPosition()
        XCTAssertEqual(context.savedSettings, .init(intro: 200, outro: 200))
        XCTAssertEqual(context.viewModel.duration, 400)
    }

    func testClickRevalidatesWhenMenuStateBecameStale() throws {
        let context = try makeContext(intro: 15, outro: 5)
        defer { context.cleanUp() }

        context.snapshotBox.snapshot = Self.snapshot(
            itemStatus: .readyToPlay,
            playerStatus: .readyToPlay,
            timeControlStatus: .paused,
            duration: 500,
            position: 200
        )
        context.viewModel.refreshCurrentPositionMarkerAvailability()
        XCTAssertTrue(context.viewModel.canSetSkipFromCurrentPosition)

        // 菜单已显示为可用；点击前条目被替换且尚未就绪，不再信任菜单显示时的旧判定。
        context.snapshotBox.snapshot = Self.snapshot(
            itemStatus: .unknown,
            playerStatus: .unknown,
            timeControlStatus: .paused,
            duration: 500,
            position: 0
        )
        context.viewModel.setIntroFromCurrentPosition()
        context.viewModel.setOutroFromCurrentPosition()

        XCTAssertFalse(context.viewModel.canSetSkipFromCurrentPosition)
        XCTAssertEqual(context.savedSettings, .init(intro: 15, outro: 5))
    }

    func testPendingResumeRejectsReadyItemBeforePositionIsRestored() throws {
        let context = try makeContext(intro: 15, outro: 5)
        defer { context.cleanUp() }

        context.snapshotBox.snapshot = Self.snapshot(
            itemStatus: .readyToPlay,
            playerStatus: .readyToPlay,
            timeControlStatus: .paused,
            duration: 400,
            position: 0
        )
        context.viewModel.pendingResumeTime = 200
        context.viewModel.refreshCurrentPositionMarkerAvailability()

        XCTAssertFalse(context.viewModel.canSetSkipFromCurrentPosition)
        context.viewModel.setIntroFromCurrentPosition()
        context.viewModel.setOutroFromCurrentPosition()
        XCTAssertEqual(context.savedSettings, .init(intro: 15, outro: 5))
    }

    func testMarkerRejectsEveryUnreadyOrInvalidItemState() throws {
        let context = try makeContext(intro: 15, outro: 5)
        defer { context.cleanUp() }

        context.snapshotBox.snapshot = Self.snapshot(
            itemStatus: .readyToPlay,
            playerStatus: .readyToPlay,
            timeControlStatus: .paused,
            duration: 500,
            position: 200
        )
        context.viewModel.applyCurrentItemSnapshot(context.snapshotBox.snapshot!)
        XCTAssertEqual(context.viewModel.duration, 500)

        let rejected: [(String, AudioBookCurrentItemSnapshot?)] = [
            ("无 player / 当前条目", nil),
            ("currentTime 为 0 但 item 未 readyToPlay", Self.snapshot(
                itemStatus: .unknown, playerStatus: .unknown, timeControlStatus: .paused,
                duration: 500, position: 0)),
            ("item 加载失败", Self.snapshot(
                itemStatus: .failed, playerStatus: .readyToPlay, timeControlStatus: .paused,
                duration: 500, position: 200)),
            ("player 未就绪", Self.snapshot(
                itemStatus: .readyToPlay, playerStatus: .unknown, timeControlStatus: .paused,
                duration: 500, position: 200)),
            ("player 加载失败", Self.snapshot(
                itemStatus: .readyToPlay, playerStatus: .failed, timeControlStatus: .paused,
                duration: 500, position: 200)),
            ("等待缓冲", Self.snapshot(
                itemStatus: .readyToPlay, playerStatus: .readyToPlay,
                timeControlStatus: .waitingToPlayAtSpecifiedRate, duration: 500, position: 200)),
            ("播放缓冲为空", Self.snapshot(
                itemStatus: .readyToPlay, playerStatus: .readyToPlay, timeControlStatus: .paused,
                duration: 500, position: 200, isPlaybackBufferEmpty: true)),
            ("时长为 0", Self.snapshot(
                itemStatus: .readyToPlay, playerStatus: .readyToPlay, timeControlStatus: .paused,
                duration: 0, position: 0)),
            ("时长非有限值", Self.snapshot(
                itemStatus: .readyToPlay, playerStatus: .readyToPlay, timeControlStatus: .paused,
                duration: .infinity, position: 200)),
            ("位置非有限值", Self.snapshot(
                itemStatus: .readyToPlay, playerStatus: .readyToPlay, timeControlStatus: .paused,
                duration: 500, position: .nan)),
            ("位置为负数", Self.snapshot(
                itemStatus: .readyToPlay, playerStatus: .readyToPlay, timeControlStatus: .paused,
                duration: 500, position: -1))
        ]

        for (name, snapshot) in rejected {
            context.snapshotBox.snapshot = snapshot
            context.viewModel.refreshCurrentPositionMarkerAvailability()
            XCTAssertFalse(context.viewModel.canSetSkipFromCurrentPosition, name)

            context.viewModel.setIntroFromCurrentPosition()
            context.viewModel.setOutroFromCurrentPosition()
            XCTAssertEqual(context.savedSettings, .init(intro: 15, outro: 5), name)
        }

        // 位置 0 本身有效；只有条目未 readyToPlay 等状态才应拒绝。
        context.snapshotBox.snapshot = Self.snapshot(
            itemStatus: .readyToPlay,
            playerStatus: .readyToPlay,
            timeControlStatus: .paused,
            duration: 500,
            position: 0
        )
        context.viewModel.refreshCurrentPositionMarkerAvailability()
        XCTAssertTrue(context.viewModel.canSetSkipFromCurrentPosition)
    }

    func testLoadingChapterRejectsMarkerAndKeepsSavedSettings() async throws {
        let entered = expectation(description: "chapter content request entered")
        let context = try makeContext(
            intro: 15,
            outro: 5,
            runner: MarkerActionRunner {
                entered.fulfill()
                try await Task.sleep(nanoseconds: 10_000_000_000)
                throw ReaderError.networkFailure("等待测试结束")
            }
        )
        defer { context.removeDefaults() }
        let viewModel = context.viewModel
        context.snapshotBox.snapshot = Self.snapshot(
            itemStatus: .readyToPlay,
            playerStatus: .readyToPlay,
            timeControlStatus: .paused,
            duration: 500,
            position: 200
        )

        let startTask = Task { await viewModel.start() }
        await fulfillment(of: [entered], timeout: 2)

        XCTAssertTrue(viewModel.isLoadingURL)
        viewModel.refreshCurrentPositionMarkerAvailability()
        XCTAssertFalse(viewModel.canSetSkipFromCurrentPosition)
        viewModel.setIntroFromCurrentPosition()
        viewModel.setOutroFromCurrentPosition()
        XCTAssertEqual(context.savedSettings, .init(intro: 15, outro: 5))

        viewModel.leave()
        await startTask.value
    }

    func testLoadFailureRejectsMarkerAndKeepsSavedSettings() async throws {
        let context = try makeContext(
            intro: 15,
            outro: 5,
            runner: MarkerActionRunner {
                throw ReaderError.networkFailure("加载失败")
            }
        )
        defer { context.cleanUp() }
        let viewModel = context.viewModel
        context.snapshotBox.snapshot = Self.snapshot(
            itemStatus: .readyToPlay,
            playerStatus: .readyToPlay,
            timeControlStatus: .paused,
            duration: 500,
            position: 200
        )

        await viewModel.start()

        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertFalse(viewModel.canSetSkipFromCurrentPosition)
        viewModel.setIntroFromCurrentPosition()
        viewModel.setOutroFromCurrentPosition()
        XCTAssertEqual(context.savedSettings, .init(intro: 15, outro: 5))
    }

    // MARK: - Helpers

    private struct Context {
        let suiteName: String
        let defaults: UserDefaults
        let bookID: String
        let snapshotBox: CurrentItemSnapshotBox
        let viewModel: AudioBookPlayerViewModel

        var savedSettings: AudioChapterSkipPolicy.Settings {
            AudioChapterSkipPolicy.load(bookID: bookID, defaults: defaults)
        }

        @MainActor
        func cleanUp() {
            viewModel.leave()
            removeDefaults()
        }

        func removeDefaults() {
            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    private final class CurrentItemSnapshotBox {
        var snapshot: AudioBookCurrentItemSnapshot?
    }

    private func makeContext(
        intro: Double,
        outro: Double,
        runner: MarkerActionRunner = MarkerActionRunner {
            throw ReaderError.networkFailure("unused")
        }
    ) throws -> Context {
        let suiteName = "AudioBookPlayerCurrentPositionMarkerTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let bookID = "source-a::book-a"
        AudioChapterSkipPolicy.save(.init(intro: intro, outro: outro), bookID: bookID, defaults: defaults)

        let snapshotBox = CurrentItemSnapshotBox()
        let viewModel = makeViewModel(
            suiteName: suiteName,
            defaults: defaults,
            bookID: bookID,
            snapshotBox: snapshotBox,
            runner: runner
        )
        return Context(
            suiteName: suiteName,
            defaults: defaults,
            bookID: bookID,
            snapshotBox: snapshotBox,
            viewModel: viewModel
        )
    }

    private func makeViewModel(
        suiteName: String,
        defaults: UserDefaults,
        bookID: String,
        snapshotBox: CurrentItemSnapshotBox,
        runner: MarkerActionRunner
    ) -> AudioBookPlayerViewModel {
        let chapter = ChapterItem(
            sourceID: "source-a",
            title: "第1回",
            url: "https://example.com/audio/1",
            index: 0
        )
        let fetchContent = FetchChapterContentUseCase(
            environment: .current,
            sourceRepository: MarkerSourceRepository(source: Self.makeStoredSource(alias: chapter.sourceID)),
            cacheRepository: MarkerCacheRepository(),
            runner: runner,
            contentCleaner: ContentCleaner()
        )
        let saveProgress = SaveReadingProgressUseCase(
            progressRepository: MarkerProgressRepository(),
            coverStore: CoverStore()
        )
        return AudioBookPlayerViewModel(
            bookID: bookID,
            bookTitle: "有声书",
            chapter: chapter,
            chapters: [chapter],
            fetchChapterContentUseCase: fetchContent,
            saveReadingProgressUseCase: saveProgress,
            progressRepository: nil,
            isPersistedBookshelfEntry: false,
            currentItemSnapshotProvider: { [weak snapshotBox] in snapshotBox?.snapshot },
            defaults: defaults,
            playbackOwnership: PlaybackOwnership(notificationCenter: NotificationCenter())
        )
    }

    private static func snapshot(
        itemStatus: AVPlayerItem.Status,
        playerStatus: AVPlayer.Status,
        timeControlStatus: AVPlayer.TimeControlStatus,
        duration: TimeInterval,
        position: TimeInterval,
        isPlaybackBufferEmpty: Bool = false
    ) -> AudioBookCurrentItemSnapshot {
        AudioBookCurrentItemSnapshot(
            itemStatus: itemStatus,
            playerStatus: playerStatus,
            timeControlStatus: timeControlStatus,
            duration: duration,
            position: position,
            isPlaybackBufferEmpty: isPlaybackBufferEmpty
        )
    }

    private static func makeStoredSource(alias: String) -> StoredSource {
        let action = SourceAction(
            actionID: "chapterContent", parserID: "Legado", host: nil, httpHeaders: nil,
            validConfig: nil, responseFormatType: "html", responseDecryptType: nil, jsParser: nil,
            requestInfo: "", list: nil, bookName: nil, title: nil, detailUrl: nil, url: nil,
            author: nil, cover: nil, desc: nil, cat: nil, status: nil, lastChapterTitle: nil,
            updateTime: nil, chapterListUrl: nil, content: nil, nextPageUrl: nil, moreKeys: nil
        )
        let normalizedAction = NormalizedSourceAction(
            actionID: "chapterContent", parserID: "Legado", host: "", httpHeaders: [:],
            validConfig: nil, responseFormatType: "html", responseDecryptType: nil, jsParser: nil,
            requestInfo: "", list: nil, bookName: nil, title: nil, detailUrl: nil, url: nil,
            author: nil, cover: nil, desc: nil, cat: nil, status: nil, lastChapterTitle: nil,
            updateTime: nil, chapterListUrl: nil, content: nil, nextPageUrl: nil, moreKeys: [:]
        )
        let bookSource = BookSource(
            sourceName: "听书测试源", sourceUrl: "https://audio-test.example", sourceGroup: nil,
            sourceType: "audio", enable: 1, weight: "0", miniAppVersion: nil,
            lastModifyTime: nil, httpHeaders: nil, searchBook: action, bookDetail: action,
            chapterList: action, chapterContent: action, bookWorld: nil, legadoSource: nil,
            loginUrl: nil
        )
        let normalized = NormalizedBookSource(
            alias: alias, sourceName: "听书测试源", sourceUrl: "https://audio-test.example",
            sourceType: "audio", isEnabled: true, weight: 0, miniAppVersion: nil,
            lastModifyTime: nil, httpHeaders: [:], searchBook: normalizedAction,
            bookDetail: normalizedAction, chapterList: normalizedAction,
            chapterContent: normalizedAction, bookWorld: [:], ruleEngine: "legado",
            legadoSource: nil
        )
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return StoredSource(
            alias: alias,
            rawJSON: "{}",
            importedAt: now,
            updatedAt: now,
            source: bookSource,
            normalized: normalized
        )
    }
}

private struct MarkerActionRunner: SourceActionRunning {
    let chapterContent: @Sendable () async throws -> (ChapterContentModel, SourceRunReport)

    func runSearch(
        source: NormalizedBookSource,
        keyword: String,
        page: Int
    ) async throws -> ([SearchBookItem], SourceRunReport) {
        throw ReaderError.storageFailure("unused")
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
        throw ReaderError.storageFailure("unused")
    }

    func runBookDetail(
        source: NormalizedBookSource,
        inputURL: String,
        book: [String: String]
    ) async throws -> (BookDetailModel, SourceRunReport) {
        throw ReaderError.storageFailure("unused")
    }

    func runChapterList(
        source: NormalizedBookSource,
        inputURL: String,
        book: [String: String],
        runPreUpdateJs: Bool
    ) async throws -> ([ChapterItem], SourceRunReport) {
        throw ReaderError.storageFailure("unused")
    }

    func runChapterContent(
        source: NormalizedBookSource,
        inputURL: String,
        maxPageCount: Int,
        nextChapterURL: String?,
        chapterTitle: String?,
        book: [String: String]
    ) async throws -> (ChapterContentModel, SourceRunReport) {
        try await chapterContent()
    }

    func runChapterReviews(
        source: NormalizedBookSource,
        chapterURL: String,
        title: String?,
        nextChapterURL: String?
    ) async throws -> ([LegadoChapterReviewItem], SourceRunReport) {
        throw ReaderError.storageFailure("unused")
    }
}

private actor MarkerSourceRepository: SourceRepositoryProtocol {
    let source: StoredSource

    init(source: StoredSource) {
        self.source = source
    }

    func upsert(_ storedSource: StoredSource) async throws -> Bool { true }
    func fetchAll() async throws -> [StoredSource] { [source] }
    func fetchEnabled() async throws -> [StoredSource] { [source] }
    func fetchEnabledForExecution() async throws -> [StoredSource] { [source] }
    func fetchSource(alias: String) async throws -> StoredSource? { alias == source.alias ? source : nil }
    func resolveExecutionSource(alias: String) async throws -> StoredSource? { alias == source.alias ? source : nil }
    func disableSource(_ alias: String) async throws {}
    func deleteSource(_ alias: String) async throws {}
}

private actor MarkerCacheRepository: CacheRepositoryProtocol {
    func fetch(sourceID: String, chapterURL: String) async throws -> ChapterCacheEntry? { nil }
    func cachedChapterIDs(sourceID: String, chapterIDs: [String]) async throws -> Set<String> { [] }
    func save(_ entry: ChapterCacheEntry) async throws {}
    func remove(sourceID: String, chapterURL: String) async throws {}
    func fetchChapterList(sourceID: String, chapterListURL: String) async throws -> ChapterListCacheEntry? { nil }
    func saveChapterList(_ entry: ChapterListCacheEntry) async throws {}
    func saveChapterList(_ entry: ChapterListCacheEntry, expectingRawJSON: String?) async throws {}
}

private actor MarkerProgressRepository: ProgressRepositoryProtocol {
    private var entries: [ReadingProgressEntry] = []

    func fetch(bookID: String) async throws -> ReadingProgressEntry? {
        entries.last { $0.bookID == bookID }
    }

    func fetchAll(limit: Int) async throws -> [ReadingProgressEntry] {
        Array(entries.prefix(limit))
    }

    func save(_ entry: ReadingProgressEntry) async throws {
        entries.append(entry)
    }

    func remove(bookID: String) async throws {
        entries.removeAll { $0.bookID == bookID }
    }

    func count() async throws -> Int {
        entries.count
    }
}
