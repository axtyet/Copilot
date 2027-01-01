import Foundation
import Testing
@testable import mtsk

/// PR-19（R3b）：续播写入链——快照 / 排队 / 等待完成分开后的行为锁定。
/// 覆盖：一次事件只捕获一次快照、串行链先保存后同步、停止不覆盖更新的阅读位置、
/// 停止后进后台只等待不新增写入、全量重置取消挂起 debounce 且不新增写入、
/// debounce 走注入等待且到点只落盘一次、删书等待在途写入并墓碑化。
@Suite("PR-19 ReadAloudSessionStore resume write chain", .serialized)
struct ReadAloudSessionResumeWriteTests {
    private struct FixtureFailure: Error {}

    private actor SyncRecorder {
        private(set) var entries: [ReadAloudProgressEntry] = []
        func record(_ entry: ReadAloudProgressEntry) { entries.append(entry) }
        var count: Int { entries.count }
        var last: ReadAloudProgressEntry? { entries.last }
    }

    /// 手动放行的 debounce 等待：记录请求的等待时长，直到 `open()` 才返回。
    private actor DebounceGate {
        private(set) var intervals: [TimeInterval] = []
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func sleep(_ seconds: TimeInterval) async {
            intervals.append(seconds)
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                waiters.append(continuation)
            }
        }
        func open() {
            let pending = waiters
            waiters.removeAll()
            for waiter in pending { waiter.resume() }
        }
        var sleepCount: Int { intervals.count }
    }

    private actor CompletionFlag {
        private(set) var isCompleted = false
        func markCompleted() { isCompleted = true }
    }

    /// 每次读取递增 1 秒的墙钟：一次事件若捕获两次快照，保存与同步的 updatedAt 会相差 1 秒。
    private func makeTickingClock() -> () -> Date {
        var calls = 0
        return {
            calls += 1
            return Date(timeIntervalSince1970: 1_800_000_000 + Double(calls))
        }
    }

    @MainActor
    private final class Harness {
        let tempDefaults: TTSRefactorFixtures.TemporaryUserDefaults
        let cache: TTSRefactorFixtures.TemporaryAudioCache
        let source: ControlledChapterSource
        let session: ReadAloudSessionStore

        init(
            wallClockProvider: @escaping () -> Date = { Date() },
            uptimeProvider: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
            resumeSaveSleep: @escaping @Sendable (TimeInterval) async -> Void = ReadAloudSessionStore.liveResumeSaveSleep
        ) throws {
            guard let temp = TTSRefactorFixtures.TemporaryUserDefaults(prefix: "tts-pr19-session") else { throw FixtureFailure() }
            let cache = TTSRefactorFixtures.makeTemporaryAudioCache()
            let credentials = TTSRefactorFixtures.InMemoryCredentialStore()
            let roleStore = SpeechRoleStore(defaults: temp.defaults)
            let consentStore = CloudTTSConsentStore(defaults: temp.defaults)
            let quota = TTSRefactorFixtures.makeQuotaStore(defaults: temp.defaults, secureStore: credentials)
            let gate = TTSRefactorFixtures.makePremiumGate(unlocked: true, defaults: temp.defaults)
            let provider = ControlledTTSProvider(kind: .openAICompatible, responder: { request in
                .audio(TTSAudioArtifact(audioData: TTSRefactorFixtures.silentWAVData(durationSeconds: 0.2), format: request.format, duration: 0.2))
            })
            self.tempDefaults = temp
            self.cache = cache
            self.source = ControlledChapterSource(chapters: TTSRefactorFixtures.BookA.chapters)
            self.session = ReadAloudSessionStore(
                playbackController: RecordingPlaybackController(),
                playbackOwnership: PlaybackOwnership(notificationCenter: NotificationCenter()),
                roleStore: roleStore,
                officialGateway: OfficialReaderSpeechGateway(
                    loadConfig: { throw OfficialReaderSpeechError.configurationUnavailable },
                    loadAccess: { throw OfficialReaderSpeechError.accessUnavailable },
                    send: { _ in throw URLError(.badURL) }
                ),
                audioCache: cache.cache, quotaStore: quota, premiumGateProvider: { gate },
                uptimeProvider: uptimeProvider, wallClockProvider: wallClockProvider,
                timerScheduler: { _, _ in ReadAloudTimerHandle {} }, resumeSaveSleep: resumeSaveSleep,
                directorFeatureFlagProvider: { .disabled }, providerFactory: { _ in provider },
                officialServiceConfiguredProvider: { false }, profilesProvider: { [.defaultSystem] },
                secureStore: credentials, consentStore: consentStore
            )
        }

        func cleanup() { cache.cleanup(); tempDefaults.cleanup() }
    }

    // MARK: - 辅助

    @MainActor
    private func configure(_ harness: Harness, repository: InMemoryReadAloudProgressRepository, recorder: SyncRecorder) {
        harness.session.configureResumePersistence(
            progressRepository: repository,
            syncReadingProgress: { entry in await recorder.record(entry) }
        )
    }

    /// 从末章（只有一句）以系统语音起播，避免预取或异步合成干扰写入时序。
    @MainActor
    private func startSession(_ harness: Harness) {
        let chapter = TTSRefactorFixtures.BookA.chapters[2]
        harness.session.startFromSource(
            context: TTSRefactorFixtures.BookA.context,
            source: harness.source,
            startChapterIndex: 2,
            initialTitle: chapter.title,
            initialText: chapter.text,
            startUTF16Offset: nil,
            voiceProfile: .defaultSystem,
            singleVoiceOnly: true
        )
    }

    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 5.0,
        _ description: String,
        condition: @MainActor () async -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        Issue.record("等待超时：\(description)")
    }

    private func saveEntries(_ repository: InMemoryReadAloudProgressRepository) async -> [ReadAloudProgressEntry] {
        let events = await repository.events
        return events.compactMap { event in
            if case .save(let entry) = event { return entry }
            return nil
        }
    }

    // MARK: - 暂停：一次快照，先保存后同步

    @MainActor
    @Test func pauseCapturesOneSnapshotAndSavesBeforeSync() async throws {
        let clock = makeTickingClock()
        let gate = DebounceGate()
        let harness = try Harness(wallClockProvider: clock, resumeSaveSleep: { await gate.sleep($0) })
        defer { harness.cleanup() }
        let repository = InMemoryReadAloudProgressRepository()
        let recorder = SyncRecorder()
        configure(harness, repository: repository, recorder: recorder)

        startSession(harness)
        await waitUntil("系统语音起播") { harness.session.phase == .playing }
        await waitUntil("首存落盘") { await saveEntries(repository).count >= 1 }
        let savesBefore = await saveEntries(repository).count
        let syncsBefore = await recorder.count

        await repository.blockSaves()
        harness.session.pause()
        await waitUntil("暂停快照进入串行链") { await saveEntries(repository).count == savesBefore + 1 }
        // 串行链：保存尚未完成时，阅读进度同步不得先执行。
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(await recorder.count == syncsBefore)

        await repository.unblockSaves()
        await waitUntil("暂停后的阅读进度同步") { await recorder.count == syncsBefore + 1 }
        let saved = try #require(await saveEntries(repository).last)
        let synced = try #require(await recorder.last)
        // 保存与同步必须是同一份快照（旧实现二次捕获时，递增墙钟会让 updatedAt 相差 1 秒）。
        #expect(saved.updatedAt == synced.updatedAt)
        #expect(saved.textOffset == synced.textOffset)
        #expect(saved.cueID == synced.cueID)
        await gate.open()
    }

    // MARK: - 播放中停止：保存+同步一次，后台只等待不新增写入

    @MainActor
    @Test func stopWhilePlayingSavesAndSyncsOnceThenBackgroundOnlyWaits() async throws {
        let clock = makeTickingClock()
        let gate = DebounceGate()
        let harness = try Harness(wallClockProvider: clock, resumeSaveSleep: { await gate.sleep($0) })
        defer { harness.cleanup() }
        let repository = InMemoryReadAloudProgressRepository()
        let recorder = SyncRecorder()
        configure(harness, repository: repository, recorder: recorder)

        startSession(harness)
        await waitUntil("系统语音起播") { harness.session.phase == .playing }
        await waitUntil("首存落盘") { await saveEntries(repository).count >= 1 }
        let savesBefore = await saveEntries(repository).count
        let syncsBefore = await recorder.count

        await repository.blockSaves()
        harness.session.stop()
        #expect(harness.session.phase == .idle)
        #expect(harness.session.currentResumeProgress == nil)
        await waitUntil("停止快照进入串行链") { await saveEntries(repository).count == savesBefore + 1 }
        #expect(await recorder.count == syncsBefore)

        let flag = CompletionFlag()
        let background = Task { @MainActor in
            await harness.session.persistPositionForBackground()
            await flag.markCompleted()
        }
        try? await Task.sleep(nanoseconds: 100_000_000)
        // 已排队的停止保存尚未落盘，后台等待不得提前结束。
        #expect(await flag.isCompleted == false)

        await repository.unblockSaves()
        await background.value
        #expect(await flag.isCompleted)
        // 后台只等完已排队写入：不再新增保存，也不拿停止后的状态再同步阅读进度。
        #expect(await saveEntries(repository).count == savesBefore + 1)
        #expect(await recorder.count == syncsBefore + 1)
        let saved = try #require(await saveEntries(repository).last)
        let synced = try #require(await recorder.last)
        #expect(saved.updatedAt == synced.updatedAt)
        #expect(saved.textOffset == synced.textOffset)
        await gate.open()
    }

    // MARK: - debounce 注入 + 全量重置

    @MainActor
    @Test func debounceUsesInjectedSleepAndAppResetCancelsPendingWrite() async throws {
        var now: TimeInterval = 100
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let gate = DebounceGate()
        let harness = try Harness(
            wallClockProvider: { clock },
            uptimeProvider: { now },
            resumeSaveSleep: { await gate.sleep($0) }
        )
        defer { harness.cleanup() }
        let repository = InMemoryReadAloudProgressRepository()
        let recorder = SyncRecorder()
        configure(harness, repository: repository, recorder: recorder)

        startSession(harness)
        await waitUntil("系统语音起播") { harness.session.phase == .playing }
        await harness.session.flushReadAloudProgress()
        let saves = await saveEntries(repository).count
        let syncs = await recorder.count

        // 距上次成功落盘不足检查点间隔：只排 debounce，不立即写入。
        let sleepsBeforeSchedule = await gate.sleepCount
        now = 101
        harness.session.scheduleReadAloudProgressSave()
        await waitUntil("debounce 等待已挂起") { await gate.sleepCount > sleepsBeforeSchedule }
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(await saveEntries(repository).count == saves)

        // 放行注入的等待：到点按当下快照落盘一次，并同步阅读进度（播放中）。
        // 保存与同步在同一串行链上先后执行，必须等两者都完成再断言，不能把“开始保存”当作“同步已完成”。
        clock = Date(timeIntervalSince1970: 1_800_000_999)
        let sleepsBeforeRelease = await gate.sleepCount
        await gate.open()
        await waitUntil("debounce 到点落盘并同步") {
            let savedCount = await saveEntries(repository).count
            let syncedCount = await recorder.count
            return savedCount == saves + 1 && syncedCount == syncs + 1
        }
        let intervals = await gate.intervals
        #expect(!intervals.isEmpty && intervals.allSatisfy { $0 == ReadAloudSessionStore.resumeSaveDebounceInterval })
        #expect(await saveEntries(repository).count == saves + 1)
        #expect(await recorder.count == syncs + 1)
        let saved = try #require(await saveEntries(repository).last)
        #expect(saved.updatedAt == clock)

        // 全量重置：挂起中的 debounce 被取消；重置后进后台也不新增任何保存或同步。
        now = 102
        harness.session.scheduleReadAloudProgressSave()
        await waitUntil("重置前的 debounce 等待已挂起") { await gate.sleepCount > sleepsBeforeRelease }
        let savesBeforeReset = await saveEntries(repository).count
        let syncsBeforeReset = await recorder.count
        harness.session.discardForAppReset()
        await gate.open()
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(await saveEntries(repository).count == savesBeforeReset)
        #expect(await recorder.count == syncsBeforeReset)

        await harness.session.persistPositionForBackground()
        #expect(await saveEntries(repository).count == savesBeforeReset)
        #expect(await recorder.count == syncsBeforeReset)
    }

    // MARK: - 删书：等待在途写入，返回后不再生成快照

    @MainActor
    @Test func abandonResumeWaitsForInFlightWriteAndDropsLaterSnapshots() async throws {
        let gate = DebounceGate()
        let harness = try Harness(resumeSaveSleep: { await gate.sleep($0) })
        defer { harness.cleanup() }
        let repository = InMemoryReadAloudProgressRepository()
        let recorder = SyncRecorder()
        configure(harness, repository: repository, recorder: recorder)

        startSession(harness)
        await waitUntil("系统语音起播") { harness.session.phase == .playing }
        await waitUntil("首存落盘") { await saveEntries(repository).count >= 1 }
        let saves = await saveEntries(repository).count
        let syncs = await recorder.count

        await repository.blockSaves()
        harness.session.pause()
        await waitUntil("暂停快照进入串行链") { await saveEntries(repository).count == saves + 1 }

        let flag = CompletionFlag()
        let deletion = Task { @MainActor in
            await harness.session.abandonResume(for: TTSRefactorFixtures.BookA.bookID)
            await flag.markCompleted()
        }
        try? await Task.sleep(nanoseconds: 100_000_000)
        // 在途写入未完成时，删除隔离不得返回。
        #expect(await flag.isCompleted == false)

        await repository.unblockSaves()
        await deletion.value
        #expect(await flag.isCompleted)
        // 返回后位置已失效并进入内存墓碑：不再生成任何新快照或写入。
        #expect(harness.session.currentResumeProgress == nil)
        await harness.session.persistPositionForBackground()
        #expect(await saveEntries(repository).count == saves + 1)
        #expect(await recorder.count == syncs + 1)
        await gate.open()
    }
}
