import Foundation
import Testing
@testable import mtsk

/// R0 行为基线（起点决策与位置选择）：对应 T01，以及 T07 中与配额数值边界相关的部分。
/// 固定样例与测试替身复用 PR-00（`TTSRefactorFixtures` / `TTSRefactorTestDoubles`）。
@Suite("R0 ReadAloud start decision baseline")
struct ReadAloudStartDecisionBaselineTests {

    /// 只用于“读库失败”场景的仓库替身：`InMemoryReadAloudProgressRepository` 不支持注入读失败。
    /// 其余读写语义与内存仓库一致，只记录是否发生写入。
    private actor FetchFailingRepository: ReadAloudProgressRepositoryProtocol {
        struct FetchFailure: Error {}

        private var stored: [String: ReadAloudProgressEntry] = [:]
        private(set) var fetchCount = 0
        private(set) var saveCount = 0
        private(set) var retireCount = 0

        func seed(_ entry: ReadAloudProgressEntry) {
            stored[entry.bookID] = entry
        }

        func storedEntry(for bookID: String) -> ReadAloudProgressEntry? {
            stored[bookID]
        }

        func fetch(bookID: String) async throws -> ReadAloudProgressEntry? {
            fetchCount += 1
            throw FetchFailure()
        }

        func save(_ entry: ReadAloudProgressEntry) async throws {
            saveCount += 1
            stored[entry.bookID] = entry
        }

        func remove(bookID: String) async throws {
            stored.removeValue(forKey: bookID)
        }

        func retire(bookID: String) async throws {
            retireCount += 1
            stored.removeValue(forKey: bookID)
        }

        func revive(bookID: String) async throws {}
    }

    private static func failingGateway() -> OfficialReaderSpeechGateway {
        OfficialReaderSpeechGateway(
            loadConfig: { throw OfficialReaderSpeechError.configurationUnavailable },
            loadAccess: { throw OfficialReaderSpeechError.accessUnavailable },
            send: { _ in throw URLError(.badURL) }
        )
    }

    // MARK: - 会话装配

    @MainActor
    private func makeSystemSession(
        defaults: UserDefaults,
        cache: TTSAudioCache,
        provider: ControlledTTSProvider
    ) -> (session: ReadAloudSessionStore, controller: RecordingPlaybackController) {
        let controller = RecordingPlaybackController()
        let credentials = TTSRefactorFixtures.InMemoryCredentialStore()
        let session = ReadAloudSessionStore(
            playbackController: controller,
            playbackOwnership: PlaybackOwnership(notificationCenter: NotificationCenter()),
            roleStore: SpeechRoleStore(defaults: defaults),
            officialGateway: Self.failingGateway(),
            audioCache: cache,
            quotaStore: TTSRefactorFixtures.makeQuotaStore(defaults: defaults, secureStore: credentials),
            premiumGateProvider: { nil },
            providerFactory: { _ in provider },
            officialServiceConfiguredProvider: { false },
            profilesProvider: { [TTSProviderProfile.defaultSystem] },
            secureStore: credentials,
            consentStore: CloudTTSConsentStore(defaults: defaults)
        )
        return (session, controller)
    }

    @MainActor
    private func startSystemReading(session: ReadAloudSessionStore, bookID: String) {
        let chapter = TTSRefactorFixtures.BookA.chapters[0]
        session.startFromSource(
            context: ReadAloudBookContext(
                bookID: bookID,
                bookTitle: TTSRefactorFixtures.BookA.title,
                author: TTSRefactorFixtures.BookA.author,
                coverURL: ""
            ),
            source: ControlledChapterSource(chapters: [chapter]),
            startChapterIndex: chapter.index,
            initialTitle: chapter.title,
            initialText: chapter.text,
            voiceProfile: .defaultSystem
        )
    }

    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 5.0,
        _ description: String,
        condition: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        Issue.record("等待超时：\(description)")
    }

    // MARK: - T01：纯决策表

    @Test func startDeciderDecisionTable() {
        // 同书正在播放：不重建
        #expect(ReadAloudStartDecider.decide(
            isPlaying: true, sessionBookID: "A", currentBookID: "A",
            hasSegments: true, phase: .playing, hasStoredProgress: true
        ) == .none)

        // 别的书在播：按是否有听书历史决定
        #expect(ReadAloudStartDecider.decide(
            isPlaying: true, sessionBookID: "A", currentBookID: "B",
            hasSegments: true, phase: .playing, hasStoredProgress: true
        ) == .resumeStored)
        #expect(ReadAloudStartDecider.decide(
            isPlaying: true, sessionBookID: "A", currentBookID: "B",
            hasSegments: true, phase: .playing, hasStoredProgress: false
        ) == .fromCurrentLocation)

        // 同书暂停 / 失败且有内容：原地恢复
        #expect(ReadAloudStartDecider.decide(
            isPlaying: false, sessionBookID: "A", currentBookID: "A",
            hasSegments: true, phase: .paused, hasStoredProgress: true
        ) == .resumePaused)
        #expect(ReadAloudStartDecider.decide(
            isPlaying: false, sessionBookID: "A", currentBookID: "A",
            hasSegments: true, phase: .failed("x"), hasStoredProgress: true
        ) == .resumePaused)

        // 同书但没有内容：不能 resumePaused，退回存储/当前位置
        #expect(ReadAloudStartDecider.decide(
            isPlaying: false, sessionBookID: "A", currentBookID: "A",
            hasSegments: false, phase: .paused, hasStoredProgress: true
        ) == .resumeStored)
        #expect(ReadAloudStartDecider.decide(
            isPlaying: false, sessionBookID: "A", currentBookID: "A",
            hasSegments: false, phase: .paused, hasStoredProgress: false
        ) == .fromCurrentLocation)

        // 无会话：有历史继续听，无历史从当前位置
        #expect(ReadAloudStartDecider.decide(
            isPlaying: false, sessionBookID: nil, currentBookID: "A",
            hasSegments: false, phase: .idle, hasStoredProgress: true
        ) == .resumeStored)
        #expect(ReadAloudStartDecider.decide(
            isPlaying: false, sessionBookID: nil, currentBookID: "A",
            hasSegments: false, phase: .idle, hasStoredProgress: false
        ) == .fromCurrentLocation)
    }

    // MARK: - T01：同书在播 / 暂停不读库

    @MainActor
    @Test func sameBookPlayingAndPausedResolveWithoutReadingRepository() async throws {
        let defaults = try #require(TTSRefactorFixtures.TemporaryUserDefaults(prefix: "r0-start"))
        defer { defaults.cleanup() }
        let temporaryCache = TTSRefactorFixtures.makeTemporaryAudioCache()
        defer { temporaryCache.cleanup() }

        let provider = ControlledTTSProvider(kind: .system)
        let (session, _) = makeSystemSession(
            defaults: defaults.defaults,
            cache: temporaryCache.cache,
            provider: provider
        )
        let repository = InMemoryReadAloudProgressRepository()

        startSystemReading(session: session, bookID: TTSRefactorFixtures.BookA.bookID)
        await waitUntil("系统语音起播") { session.phase == .playing }
        #expect(session.isPlaying)

        let playingPlan = try await ReadAloudStartResolver.plan(
            currentBookID: TTSRefactorFixtures.BookA.bookID,
            session: session,
            repository: repository
        )
        #expect(playingPlan.decision == .none)
        #expect(playingPlan.resume == nil)
        let eventsWhilePlaying = await repository.events
        #expect(eventsWhilePlaying.isEmpty)

        session.pause()
        #expect(session.phase == .paused)

        let pausedPlan = try await ReadAloudStartResolver.plan(
            currentBookID: TTSRefactorFixtures.BookA.bookID,
            session: session,
            repository: repository
        )
        #expect(pausedPlan.decision == .resumePaused)
        #expect(pausedPlan.resume == nil)
        let eventsWhilePaused = await repository.events
        #expect(eventsWhilePaused.isEmpty)
    }

    // MARK: - T01：读库失败必须抛错且不写进度

    @MainActor
    @Test func repositoryFetchFailureThrowsAndDoesNotOverwriteProgress() async throws {
        let defaults = try #require(TTSRefactorFixtures.TemporaryUserDefaults(prefix: "r0-start"))
        defer { defaults.cleanup() }
        let temporaryCache = TTSRefactorFixtures.makeTemporaryAudioCache()
        defer { temporaryCache.cleanup() }

        let provider = ControlledTTSProvider(kind: .system)
        let (session, _) = makeSystemSession(
            defaults: defaults.defaults,
            cache: temporaryCache.cache,
            provider: provider
        )
        let repository = FetchFailingRepository()
        await repository.seed(ReadAloudProgressEntry(
            bookID: TTSRefactorFixtures.BookA.bookID,
            chapterIndex: 3,
            textOffset: 120
        ))

        var threw = false
        do {
            _ = try await ReadAloudStartResolver.plan(
                currentBookID: TTSRefactorFixtures.BookA.bookID,
                session: session,
                repository: repository
            )
        } catch is FetchFailingRepository.FetchFailure {
            threw = true
        }
        #expect(threw)

        let fetchCount = await repository.fetchCount
        let saveCount = await repository.saveCount
        let retireCount = await repository.retireCount
        let stored = await repository.storedEntry(for: TTSRefactorFixtures.BookA.bookID)
        // 读库失败不得降级成“从当前位置开始”，也不得覆盖已有听书历史。
        #expect(fetchCount == 1)
        #expect(saveCount == 0)
        #expect(retireCount == 0)
        #expect(stored?.chapterIndex == 3)
        #expect(session.phase == .idle)
        #expect(session.segments.isEmpty)
    }

    // MARK: - T01：有历史 → 继续听；无历史 → 当前位置

    @MainActor
    @Test func storedProgressResumesAndMissingProgressStartsFromCurrentLocation() async throws {
        let defaults = try #require(TTSRefactorFixtures.TemporaryUserDefaults(prefix: "r0-start"))
        defer { defaults.cleanup() }
        let temporaryCache = TTSRefactorFixtures.makeTemporaryAudioCache()
        defer { temporaryCache.cleanup() }

        let provider = ControlledTTSProvider(kind: .system)
        let (session, _) = makeSystemSession(
            defaults: defaults.defaults,
            cache: temporaryCache.cache,
            provider: provider
        )
        let repository = InMemoryReadAloudProgressRepository()

        let emptyPlan = try await ReadAloudStartResolver.plan(
            currentBookID: TTSRefactorFixtures.BookA.bookID,
            session: session,
            repository: repository
        )
        #expect(emptyPlan.decision == .fromCurrentLocation)
        #expect(emptyPlan.resume == nil)

        let stored = ReadAloudProgressEntry(
            bookID: TTSRefactorFixtures.BookA.bookID,
            chapterIndex: 2,
            textOffset: 42
        )
        try await repository.save(stored)
        let storedPlan = try await ReadAloudStartResolver.plan(
            currentBookID: TTSRefactorFixtures.BookA.bookID,
            session: session,
            repository: repository
        )
        #expect(storedPlan.decision == .resumeStored)
        #expect(storedPlan.resume == stored)
    }

    // MARK: - 位置冲突偏好

    @Test func positionChoiceFollowsPreference() {
        let candidate = ReadAloudProgressEntry(bookID: "A", chapterIndex: 1, textOffset: 10)

        for decision in [ReadAloudStartDecision.resumeStored, .resumePaused] {
            let plan = ReadAloudStartPlan(decision: decision, resume: candidate)
            #expect(ReadAloudPositionChoiceResolver.outcome(
                plan: plan, candidateResume: candidate, needsChoice: true, preference: .ask
            ) == .ask)
            #expect(ReadAloudPositionChoiceResolver.outcome(
                plan: plan, candidateResume: candidate, needsChoice: true, preference: .lastListened
            ) == .proceedStored)
            #expect(ReadAloudPositionChoiceResolver.outcome(
                plan: plan, candidateResume: candidate, needsChoice: true, preference: .currentReading
            ) == .startFromCurrent)
            // 无冲突时不打扰用户
            #expect(ReadAloudPositionChoiceResolver.outcome(
                plan: plan, candidateResume: candidate, needsChoice: false, preference: .ask
            ) == .proceedStored)
        }

        // 无候选恢复进度或不是恢复类决策：直接继续
        let fromCurrent = ReadAloudStartPlan(decision: .fromCurrentLocation, resume: nil)
        #expect(ReadAloudPositionChoiceResolver.outcome(
            plan: fromCurrent, candidateResume: candidate, needsChoice: true, preference: .ask
        ) == .proceedStored)
        let resumeWithoutCandidate = ReadAloudStartPlan(decision: .resumeStored, resume: nil)
        #expect(ReadAloudPositionChoiceResolver.outcome(
            plan: resumeWithoutCandidate, candidateResume: nil, needsChoice: true, preference: .ask
        ) == .proceedStored)
    }

    @Test func readingPositionNeedsChoiceBoundaries() {
        // 同章且听书位置落在当前页范围内：无需询问
        #expect(!ReadAloudReadingPosition.needsChoice(
            listeningChapter: 2, listeningOffset: 100, readingChapter: 2, readingOffset: 100, pageLength: 50
        ))
        #expect(!ReadAloudReadingPosition.needsChoice(
            listeningChapter: 2, listeningOffset: 149, readingChapter: 2, readingOffset: 100, pageLength: 50
        ))
        // 页起点之前或页尾之后：需要询问
        #expect(ReadAloudReadingPosition.needsChoice(
            listeningChapter: 2, listeningOffset: 99, readingChapter: 2, readingOffset: 100, pageLength: 50
        ))
        #expect(ReadAloudReadingPosition.needsChoice(
            listeningChapter: 2, listeningOffset: 150, readingChapter: 2, readingOffset: 100, pageLength: 50
        ))
        // 不同章节：需要询问
        #expect(ReadAloudReadingPosition.needsChoice(
            listeningChapter: 1, listeningOffset: 120, readingChapter: 2, readingOffset: 100, pageLength: 50
        ))
    }

    // MARK: - T07：官方试听配额数值边界

    @MainActor
    @Test func quotaPrefetchLimitBoundaries() throws {
        let defaults = try #require(TTSRefactorFixtures.TemporaryUserDefaults(prefix: "r0-quota"))
        defer { defaults.cleanup() }
        let credentials = TTSRefactorFixtures.InMemoryCredentialStore()
        let store = TTSRefactorFixtures.makeQuotaStore(defaults: defaults.defaults, secureStore: credentials)

        func consume(toRemaining remaining: TimeInterval) {
            let delta = store.remainingSeconds() - remaining
            store.recordListening(seconds: max(delta, 0))
            #expect(abs(store.remainingSeconds() - remaining) < 0.001)
        }

        consume(toRemaining: 1800)
        #expect(store.recommendedPrefetchSegmentLimit(unlimited: false, defaultLimit: 6) == 6)
        consume(toRemaining: 180)
        #expect(store.recommendedPrefetchSegmentLimit(unlimited: false, defaultLimit: 6) == 6)
        consume(toRemaining: 179)
        #expect(store.recommendedPrefetchSegmentLimit(unlimited: false, defaultLimit: 6) == 2)
        consume(toRemaining: 60)
        #expect(store.recommendedPrefetchSegmentLimit(unlimited: false, defaultLimit: 6) == 2)
        consume(toRemaining: 59)
        #expect(store.recommendedPrefetchSegmentLimit(unlimited: false, defaultLimit: 6) == 1)
        consume(toRemaining: 0)
        #expect(store.isExhausted())
        #expect(store.recommendedPrefetchSegmentLimit(unlimited: false, defaultLimit: 6) == 0)
        // Pro / 不限时长不受剩余额度影响
        #expect(store.recommendedPrefetchSegmentLimit(unlimited: true, defaultLimit: 6) == 6)
    }
}
