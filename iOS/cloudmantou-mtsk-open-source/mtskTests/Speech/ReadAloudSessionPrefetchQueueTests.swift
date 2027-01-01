import Foundation
import Testing
@testable import mtsk

/// PR-20 用例共用的合法音频输出（静音 WAV，可由播放器替身解析时长）。
private enum PR20Audio {
    static func output(_ format: TTSAudioFormat) -> TTSSynthesisOutput {
        .audio(TTSAudioArtifact(
            audioData: TTSRefactorFixtures.silentWAVData(durationSeconds: 0.2),
            format: format,
            duration: 0.2
        ))
    }
}

/// PR-20（R3c）：预取与队列共用的就绪音频有效性判断（代际 + 段标识 + 预期缓存键）。
/// 锁定：队列遇到缺口即截断并只收入连续前缀、补齐后恢复、文件与段预期键一致；
/// 播放器推进回执必须等于下一段段标识（过期/错段回执不推进、走回退重播，正确回执不重播）；
/// 顺序进入已预取下一章时保留的 ready 音频在新章直接入队且不重合成。
@Suite("PR-20 prefetch and playback queue guard", .serialized)
struct ReadAloudSessionPrefetchQueueTests {

    private struct FixtureFailure: Error {}

    private actor SynthesisGate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var activeWaiters = 0

        var waitingCount: Int { activeWaiters }

        func wait() async {
            if isOpen { return }
            activeWaiters += 1
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                waiters.append(continuation)
            }
            activeWaiters -= 1
        }

        func open() {
            isOpen = true
            let pending = waiters
            waiters.removeAll()
            for waiter in pending { waiter.resume() }
        }
    }

    @MainActor
    private final class Harness {
        let tempDefaults: TTSRefactorFixtures.TemporaryUserDefaults
        let cache: TTSRefactorFixtures.TemporaryAudioCache
        let controller: RecordingPlaybackController
        let roleStore: SpeechRoleStore
        let consentStore: CloudTTSConsentStore
        let credentials: TTSRefactorFixtures.InMemoryCredentialStore
        let quota: OfficialListeningQuotaStore
        let gate: PremiumGate
        let provider: ControlledTTSProvider
        let profile: TTSProviderProfile
        let chapters: [ReadAloudChapter]
        let source: ControlledChapterSource
        let session: ReadAloudSessionStore

        init(
            profile: TTSProviderProfile,
            provider: ControlledTTSProvider,
            chapters: [ReadAloudChapter]
        ) throws {
            guard let temp = TTSRefactorFixtures.TemporaryUserDefaults(prefix: "tts-pr20-prefetch") else {
                throw FixtureFailure()
            }
            let cache = TTSRefactorFixtures.makeTemporaryAudioCache()
            let controller = RecordingPlaybackController()
            let roleStore = SpeechRoleStore(defaults: temp.defaults)
            let consentStore = CloudTTSConsentStore(defaults: temp.defaults)
            let credentials = TTSRefactorFixtures.InMemoryCredentialStore()
            let quota = TTSRefactorFixtures.makeQuotaStore(defaults: temp.defaults, secureStore: credentials)
            let gate = TTSRefactorFixtures.makePremiumGate(unlocked: true, defaults: temp.defaults)
            consentStore.grant(for: profile)

            self.tempDefaults = temp
            self.cache = cache
            self.controller = controller
            self.roleStore = roleStore
            self.consentStore = consentStore
            self.credentials = credentials
            self.quota = quota
            self.gate = gate
            self.provider = provider
            self.profile = profile
            self.chapters = chapters
            self.source = ControlledChapterSource(chapters: chapters)
            self.session = ReadAloudSessionStore(
                playbackController: controller,
                playbackOwnership: PlaybackOwnership(notificationCenter: NotificationCenter()),
                roleStore: roleStore,
                officialGateway: OfficialReaderSpeechGateway(
                    loadConfig: { throw OfficialReaderSpeechError.configurationUnavailable },
                    loadAccess: { throw OfficialReaderSpeechError.accessUnavailable },
                    send: { _ in throw URLError(.badURL) }
                ),
                audioCache: cache.cache,
                quotaStore: quota,
                premiumGateProvider: { gate },
                directorFeatureFlagProvider: { .disabled },
                providerFactory: { _ in provider },
                officialServiceConfiguredProvider: { false },
                profilesProvider: { [profile, .defaultSystem] },
                secureStore: credentials,
                consentStore: consentStore
            )
        }

        func cleanup() {
            cache.cleanup()
            tempDefaults.cleanup()
        }
    }

    // MARK: - 固定样例（逐句唯一短句，一句 = 一段）

    private func makeWindowSentences(count: Int) -> [String] {
        (1...count).map { "夜风穿过第\($0)扇窗棂。" }
    }

    private func makeChapter(index: Int, sentences: [String]) -> ReadAloudChapter {
        ReadAloudChapter(
            index: index,
            title: "PR-20 第 \(index + 1) 章",
            text: sentences.joined(),
            sourceID: "pr20-source",
            chapterID: "pr20-ch\(index)",
            chapterURL: "pr20://chapter/\(index)"
        )
    }

    private func makeAudioProfile(voice: String = "fixture-voice-a") -> TTSProviderProfile {
        var profile = TTSProviderProfile.defaultOpenAI
        profile.name = "PR-20 音频语音"
        profile.voice = voice
        return profile
    }

    @MainActor
    private func startSession(
        _ harness: Harness,
        chapterIndex: Int = 0,
        voiceProfile: TTSProviderProfile,
        startUTF16Offset: Int? = nil
    ) {
        let chapter = harness.chapters[chapterIndex]
        harness.session.startFromSource(
            context: TTSRefactorFixtures.BookA.context,
            source: harness.source,
            startChapterIndex: chapterIndex,
            initialTitle: chapter.title,
            initialText: chapter.text,
            startUTF16Offset: startUTF16Offset,
            voiceProfile: voiceProfile,
            singleVoiceOnly: true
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

    @MainActor
    private func waitUntilAsync(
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

    @MainActor
    private func queuedSegmentLists(_ controller: RecordingPlaybackController) -> [[QueuedAudioSegment]] {
        controller.events.compactMap { event in
            if case .syncQueue(let segments) = event { return segments }
            return nil
        }
    }

    @MainActor
    private func lastQueuedSegmentIDs(_ controller: RecordingPlaybackController) -> [String] {
        queuedSegmentLists(controller).last?.map(\.segmentID) ?? []
    }

    @MainActor
    private func playEventCount(_ controller: RecordingPlaybackController) -> Int {
        controller.events.filter { event in
            if case .play = event { return true }
            return false
        }.count
    }

    // MARK: - 用例

    @MainActor
    @Test func prefetchQueueStopsAtFirstGapAndFillsContiguousPrefix() async throws {
        let previousPrefetch = TTSProfileStore.shared.enablePrefetch
        TTSProfileStore.shared.enablePrefetch = true
        defer { TTSProfileStore.shared.enablePrefetch = previousPrefetch }

        let sentences = makeWindowSentences(count: 12)
        let heldMarker = sentences[2]
        let chapters = [
            makeChapter(index: 0, sentences: sentences),
            makeChapter(index: 1, sentences: ["第二章的门轻轻开了一道缝。", "脚步声停在旧书桌旁边。"])
        ]
        let gate = SynthesisGate()
        let provider = ControlledTTSProvider(kind: .openAICompatible, responder: { request in
            if request.text.contains(heldMarker) {
                await gate.wait()
            }
            return PR20Audio.output(request.format)
        })
        let profile = makeAudioProfile()
        let harness = try Harness(profile: profile, provider: provider, chapters: chapters)
        defer { harness.cleanup() }

        startSession(harness, voiceProfile: profile)
        await waitUntil("第一章起播") { harness.session.phase == .playing }
        let ids = harness.session.segments.map(\.id)
        #expect(ids.count == 12)
        let heldIndex = try #require(harness.session.segments.firstIndex(where: { $0.text.contains(heldMarker) }))
        #expect(heldIndex == 2)

        await waitUntil("被挂起的预取进入 Provider") {
            provider.requests.contains(where: { $0.text.contains(heldMarker) })
        }
        await waitUntilAsync("被挂起的预取停在闸门") { await gate.waitingCount == 1 }

        // 缺口落在 heldIndex：队列只能收入缺口之前的连续前缀（第 2 段），不得越过缺口。
        await waitUntil("队列只入队缺口之前的第 2 段") {
            self.lastQueuedSegmentIDs(harness.controller) == [ids[1]]
        }
        let expectedKey = ReadAloudCoordinator.synthesisPlan(
            for: harness.session.segments[1], profile: profile, provider: provider
        ).cacheKey
        let queuesBeforeRelease = self.queuedSegmentLists(harness.controller)
        #expect(queuesBeforeRelease.allSatisfy { Set($0.map(\.segmentID)).isSubset(of: [ids[1]]) })
        let queuedURL = try #require(queuesBeforeRelease.last?.first?.fileURL)
        #expect(queuedURL.lastPathComponent.hasPrefix("\(expectedKey)."))

        // 补齐缺口后整段连续前缀按顺序入队，且预取音频不重复合成。
        await gate.open()
        await waitUntil("缺口补齐后整段连续前缀入队") {
            self.lastQueuedSegmentIDs(harness.controller) == Array(ids[1...6])
        }
        #expect(provider.requests.count == 7)
    }

    @MainActor
    @Test func queuedAdvanceAckRequiresNextSegmentIdentity() async throws {
        let previousPrefetch = TTSProfileStore.shared.enablePrefetch
        TTSProfileStore.shared.enablePrefetch = true
        defer { TTSProfileStore.shared.enablePrefetch = previousPrefetch }

        let sentences = makeWindowSentences(count: 12)
        let chapters = [
            makeChapter(index: 0, sentences: sentences),
            makeChapter(index: 1, sentences: ["第二章的门轻轻开了一道缝。", "脚步声停在旧书桌旁边。"])
        ]
        let provider = ControlledTTSProvider(kind: .openAICompatible, responder: { request in
            PR20Audio.output(request.format)
        })
        let profile = makeAudioProfile()
        let harness = try Harness(profile: profile, provider: provider, chapters: chapters)
        defer { harness.cleanup() }

        startSession(harness, voiceProfile: profile)
        await waitUntil("第一章起播") { harness.session.phase == .playing }
        let ids = harness.session.segments.map(\.id)
        await waitUntil("预取填满后续 6 段队列") {
            self.lastQueuedSegmentIDs(harness.controller) == Array(ids[1...6])
        }

        // 过期回执（当前段自身的标识）：既不推进也不重播。
        let playsBeforeStaleAck = playEventCount(harness.controller)
        harness.controller.emitQueuedAdvance(segmentID: ids[0], time: 0.2)
        await Task.yield()
        #expect(harness.session.currentSegmentIndex == 0 && harness.session.phase == .playing)
        #expect(playEventCount(harness.controller) == playsBeforeStaleAck)

        // 错段回执（后续别的段标识）：不得当作推进，回退重播真正的下一段。
        harness.controller.emitQueuedAdvance(segmentID: ids[2], time: 0.2)
        await waitUntil("错段回执回退到下一段") {
            harness.session.currentSegmentIndex == 1 && harness.session.phase == .playing
        }
        #expect(playEventCount(harness.controller) == playsBeforeStaleAck + 1)
        await waitUntil("回退后按预期键重新入队后续段") {
            self.lastQueuedSegmentIDs(harness.controller).first == ids[2]
        }
        #expect(!self.lastQueuedSegmentIDs(harness.controller).contains(ids[1]))

        // 正确回执（等于下一段标识）：原生推进，不重新播放。
        let playsBeforeValidAck = playEventCount(harness.controller)
        harness.controller.emitQueuedAdvance(segmentID: ids[2], time: 0.2)
        // 推进后的队列重建以 ids[3] 开头；若误走回退重播，play 必在 syncPlaybackQueue 之前发生，
        // 因此等到新队列首段再断言播放次数，可避免异步重播落在断言之后造成假阴性。
        await waitUntil("正确回执后按新当前段重建队列") {
            harness.session.currentSegmentIndex == 2 && harness.session.phase == .playing
                && self.lastQueuedSegmentIDs(harness.controller).first == ids[3]
        }
        #expect(playEventCount(harness.controller) == playsBeforeValidAck)
    }

    @MainActor
    @Test func nextChapterReusesPreservedPrefetchAndEnqueuesSecondSegment() async throws {
        let previousPrefetch = TTSProfileStore.shared.enablePrefetch
        TTSProfileStore.shared.enablePrefetch = true
        defer { TTSProfileStore.shared.enablePrefetch = previousPrefetch }

        let chapterOneSentences = makeWindowSentences(count: 12)
        let chapterTwoSentences = ["第二章的门轻轻开了一道缝。", "脚步声停在旧书桌旁边。"]
        let chapters = [
            makeChapter(index: 0, sentences: chapterOneSentences),
            makeChapter(index: 1, sentences: chapterTwoSentences)
        ]
        let gate = SynthesisGate()
        let provider = ControlledTTSProvider(kind: .openAICompatible, responder: { request in
            if chapterTwoSentences.contains(where: { request.text.contains($0) }) {
                await gate.wait()
            }
            return PR20Audio.output(request.format)
        })
        let profile = makeAudioProfile()
        let harness = try Harness(profile: profile, provider: provider, chapters: chapters)
        defer { harness.cleanup() }

        let offset = try #require(TTSRefactorFixtures.utf16Offset(of: chapterOneSentences[6], in: chapters[0].text))
        startSession(harness, voiceProfile: profile, startUTF16Offset: offset)
        await waitUntil("从第一章后半段起播") {
            harness.session.phase == .playing && harness.session.currentChapterIndex == 0
                && harness.session.currentSegmentIndex == 6
        }
        await waitUntil("下一章两段预取进入 Provider") {
            chapterTwoSentences.allSatisfy { marker in
                provider.requests.contains(where: { $0.text.contains(marker) })
            }
        }
        await waitUntilAsync("下一章两段预取停在闸门") { await gate.waitingCount == 2 }
        let pendingHandles = await harness.session.debugPrefetchCompletionHandles()
        #expect(pendingHandles.count >= 2)

        // 放行并等待所有在途预取收尾（含主线程就绪回调落表）。
        await gate.open()
        for handle in pendingHandles {
            await handle.waitForCompletion()
        }
        // 下一章两段的回调已按钉住键写入内存 ready 表（不是只落磁盘缓存）。
        let readyForNextChapter = Set(harness.session.debugReadySegmentIDs().filter { $0.hasPrefix("1_") })
        #expect(readyForNextChapter.count == 2)

        // 阻断新章二次预取（enablePrefetch=false）：若 beginChapter 未按保留键留下 ready 条目，
        // 协调器的磁盘缓存命中分支无法再回调填表，第二段不会进入队列（去掉保留逻辑该用例必失败）。
        let queueEventCountBeforeTransition = queuedSegmentLists(harness.controller).count
        TTSProfileStore.shared.enablePrefetch = false
        harness.session.nextChapter()
        await waitUntil("第二章起播") {
            harness.session.currentChapterIndex == 1 && harness.session.phase == .playing
        }
        let newIDs = harness.session.segments.map(\.id)
        #expect(newIDs.count == 2)
        #expect(Set(newIDs) == readyForNextChapter)
        // 观察切章后的首次队列事件：直接就是新章第二段，而不是靠后续预取/缓存回填。
        await waitUntil("保留的第二段就绪音频在新章首次入队") {
            let queues = self.queuedSegmentLists(harness.controller)
            return queues.count > queueEventCountBeforeTransition
                && queues[queueEventCountBeforeTransition].map(\.segmentID) == [newIDs[1]]
        }
        // 切章后内存 ready 表仍保留新章两段（第二段只能来自跨章保留）。
        #expect(harness.session.debugReadySegmentIDs().isSuperset(of: Set(newIDs)))
        // 每个下一章分段仍只请求 1 次（保留预取被直接复用，不重新合成）。
        #expect(chapterTwoSentences.allSatisfy { marker in
            provider.requests.filter { $0.text.contains(marker) }.count == 1
        })
    }
}
