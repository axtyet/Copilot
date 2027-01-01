import Foundation
import Testing
@testable import mtsk

/// R0 行为基线（合成协调器）：锁定缓存键、缓存命中、在途复用、异常音频回退与代际保留。
/// 对应《实施方案》第 6 节的 T02 / T03 / T06（协调器部分）。
/// 固定样例与测试替身复用 PR-00（`TTSRefactorFixtures` / `TTSRefactorTestDoubles`）。
@Suite("R0 ReadAloudCoordinator baseline")
struct ReadAloudCoordinatorBaselineTests {

    // MARK: - 测试内时序控制

    /// 让 `ControlledTTSProvider` 的 responder 挂起，用于稳定构造在途、取消与迟到时序。
    private actor SynthesisGate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var activeWaiters = 0

        /// 当前已进入闸门并挂起的 responder 数量，用来确认首个请求确实停在 Provider 内。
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

    /// 标记第二个调用已经启动，供用例确认它已进入调度（不依赖固定睡眠作为证明）。
    private actor StartSignal {
        private var started = false

        func markStarted() {
            started = true
        }

        var hasStarted: Bool { started }
    }

    /// 在 `ControlledTTSProvider` 之上补充导演指令解析的装饰器：
    /// 合成调用、请求记录与响应仍由 `ControlledTTSProvider` 负责。
    private final class DirectorCapableProvider: TTSProvider, @unchecked Sendable {
        let base: ControlledTTSProvider
        let instruction: SpeechResolvedDirectorInstruction?

        init(base: ControlledTTSProvider, instruction: SpeechResolvedDirectorInstruction?) {
            self.base = base
            self.instruction = instruction
        }

        var id: String { base.id }
        var displayName: String { base.displayName }
        var kind: TTSProviderKind { base.kind }
        var capabilities: TTSProviderCapabilities { base.capabilities }
        var credentialSchema: [TTSCredentialDescriptor] { base.credentialSchema }

        func synthesize(_ request: TTSSynthesisRequest) async throws -> TTSSynthesisOutput {
            try await base.synthesize(request)
        }

        func testConnection() async throws {
            try await base.testConnection()
        }

        func voices() async throws -> [TTSVoice] {
            try await base.voices()
        }

        func resolvedDirectorInstruction(
            for context: SpeechDirectorContext,
            model: String?
        ) -> SpeechResolvedDirectorInstruction? {
            instruction
        }
    }

    /// 6 字节非标准音频头，`TTSAudioFormat.sniff` 返回 nil，缓存按配置格式（mp3）落盘。
    private static let opaqueAudioBytes = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06])

    // MARK: - 构造辅助

    private func makeSegment(
        id: String,
        text: String,
        directorContext: SpeechDirectorContext? = nil
    ) -> SpeechSegment {
        SpeechSegment(
            id: id,
            chapterID: "fixture-chapter",
            sourceParagraphIndex: 0,
            sourceUTF16Range: NSRange(location: 0, length: (text as NSString).length),
            text: text,
            directorContext: directorContext
        )
    }

    private func makeProfile(voice: String = "voice-a") -> TTSProviderProfile {
        var profile = TTSProviderProfile.defaultOpenAI
        profile.name = "R0 测试语音"
        profile.voice = voice
        return profile
    }

    private func makeCoordinator(
        cache: TTSAudioCache,
        durationInspector: @escaping @Sendable (TTSAudioArtifact) -> TimeInterval? = { _ in nil }
    ) -> ReadAloudCoordinator {
        ReadAloudCoordinator(
            cache: cache,
            officialGateway: OfficialReaderSpeechGateway(
                loadConfig: { throw OfficialReaderSpeechError.configurationUnavailable },
                loadAccess: { throw OfficialReaderSpeechError.accessUnavailable },
                send: { _ in throw URLError(.badURL) }
            ),
            targetBufferDuration: 30,
            durationInspector: durationInspector,
            providerFactory: { profile in TTSProviderFactory.makeProvider(for: profile, environment: .current) },
            officialServiceConfiguredProvider: { false }
        )
    }

    /// 轮询等待条件成立；超时记录 issue，避免测试静默挂起。
    private func waitUntil(
        timeout: TimeInterval = 5.0,
        _ description: String,
        condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        Issue.record("等待超时：\(description)")
    }

    /// 轮询等待异步条件成立；超时记录 issue，避免测试静默挂起。
    private func waitUntilAsync(
        timeout: TimeInterval = 5.0,
        _ description: String,
        condition: () async -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        Issue.record("等待超时：\(description)")
    }

    // MARK: - 合成计划与缓存键

    @Test func synthesisPlanIsStableAndFollowsVoice() {
        let provider = ControlledTTSProvider()
        let profile = makeProfile(voice: "voice-a")
        let segment = makeSegment(id: "seg-0", text: "第一句话。")

        let first = ReadAloudCoordinator.synthesisPlan(for: segment, profile: profile, provider: provider)
        let second = ReadAloudCoordinator.synthesisPlan(for: segment, profile: profile, provider: provider)
        #expect(first == second)
        #expect(first.request.voice == "voice-a")
        #expect(first.resolvedDirectorInstruction == nil)
        // 生成合成计划不触发任何远程合成。
        #expect(provider.synthesisCount == 0)

        var otherVoice = profile
        otherVoice.voice = "voice-b"
        let switched = ReadAloudCoordinator.synthesisPlan(for: segment, profile: otherVoice, provider: provider)
        #expect(switched.cacheKey != first.cacheKey)
        #expect(switched.request.voice == "voice-b")

        // 同一配置下仅换段落标识、正文相同的合成计划键不变（键由配置与正文决定）。
        let sameTextOtherSegmentID = makeSegment(id: "seg-1", text: "第一句话。")
        let byText = ReadAloudCoordinator.synthesisPlan(for: sameTextOtherSegmentID, profile: profile, provider: provider)
        #expect(byText.cacheKey == first.cacheKey)
    }

    // MARK: - T02：系统语音 / 缓存命中 / 未命中

    @Test func systemProfileNeedsNoRemoteSynthesis() async throws {
        let temporaryCache = TTSRefactorFixtures.makeTemporaryAudioCache()
        defer { temporaryCache.cleanup() }
        let coordinator = makeCoordinator(cache: temporaryCache.cache)
        let provider = ControlledTTSProvider(kind: .system)
        let segment = makeSegment(id: "seg-0", text: "第一句话。")

        let output = try await coordinator.loadPlayableAudio(
            for: segment,
            profile: .defaultSystem,
            provider: provider,
            sessionGeneration: 1
        )
        guard case .system(let text, let voiceIdentifier, _, _) = output else {
            Issue.record("系统语音配置应返回 .system，不应进入文件合成")
            return
        }
        #expect(text == "第一句话。")
        #expect(voiceIdentifier == TTSProviderProfile.defaultSystem.voice)
        #expect(provider.synthesisCount == 0)
    }

    @Test func cacheHitSkipsProviderAndMissCallsOnce() async throws {
        let temporaryCache = TTSRefactorFixtures.makeTemporaryAudioCache()
        defer { temporaryCache.cleanup() }
        let coordinator = makeCoordinator(cache: temporaryCache.cache)
        let provider = ControlledTTSProvider(responder: { request in
            .audio(TTSAudioArtifact(audioData: Self.opaqueAudioBytes, format: request.format))
        })
        let profile = makeProfile(voice: "voice-a")

        // 命中：预先按合成计划键落盘，播放链路直接返回文件 URL，不调用 Provider。
        let cachedSegment = makeSegment(id: "seg-0", text: "第一句话。")
        let cachedPlan = ReadAloudCoordinator.synthesisPlan(for: cachedSegment, profile: profile, provider: provider)
        _ = try temporaryCache.cache.store(data: Self.opaqueAudioBytes, format: .mp3, for: cachedPlan.cacheKey)

        let hit = try await coordinator.loadPlayableAudio(
            for: cachedSegment,
            profile: profile,
            provider: provider,
            sessionGeneration: 1
        )
        guard case .audio(let hitArtifact) = hit else {
            Issue.record("有效缓存命中应直接返回 .audio")
            return
        }
        #expect(hitArtifact.fileURL?.lastPathComponent == "\(cachedPlan.cacheKey).mp3")
        #expect(provider.synthesisCount == 0)

        // 未命中：只发起一次远程合成，并把结果落到同一个计划键。
        let missSegment = makeSegment(id: "seg-1", text: "第二句话。")
        let missPlan = ReadAloudCoordinator.synthesisPlan(for: missSegment, profile: profile, provider: provider)
        let miss = try await coordinator.loadPlayableAudio(
            for: missSegment,
            profile: profile,
            provider: provider,
            sessionGeneration: 1
        )
        guard case .audio(let missArtifact) = miss else {
            Issue.record("未命中应完成一次合成并返回 .audio")
            return
        }
        #expect(provider.synthesisCount == 1)
        #expect(provider.requests.first?.text == "第二句话。")
        #expect(missArtifact.fileURL?.lastPathComponent == "\(missPlan.cacheKey).mp3")
        #expect(temporaryCache.cache.cachedAudioURL(for: missPlan.cacheKey, format: .mp3) != nil)
    }

    // MARK: - T03：在途复用与严重异常音频回退

    @Test func overlappingSameGenerationRequestsShareOneSynthesis() async throws {
        let temporaryCache = TTSRefactorFixtures.makeTemporaryAudioCache()
        defer { temporaryCache.cleanup() }
        let coordinator = makeCoordinator(cache: temporaryCache.cache)
        let gate = SynthesisGate()
        let provider = ControlledTTSProvider(responder: { request in
            await gate.wait()
            return .audio(TTSAudioArtifact(audioData: Self.opaqueAudioBytes, format: request.format))
        })
        let profile = makeProfile(voice: "voice-a")
        let segment = makeSegment(id: "seg-0", text: "第一句话。")
        let plan = ReadAloudCoordinator.synthesisPlan(for: segment, profile: profile, provider: provider)

        let firstTask = Task {
            try await coordinator.loadPlayableAudio(
                for: segment, profile: profile, provider: provider, sessionGeneration: 1
            )
        }
        await waitUntil("首个合成请求进入 Provider") { provider.synthesisCount == 1 }
        await waitUntilAsync("首个合成请求挂起在闸门") {
            let count = await gate.waitingCount
            return count == 1
        }

        let secondStarted = StartSignal()
        let secondTask = Task {
            await secondStarted.markStarted()
            return try await coordinator.loadPlayableAudio(
                for: segment, profile: profile, provider: provider, sessionGeneration: 1
            )
        }
        await waitUntilAsync("第二个调用已启动") {
            let started = await secondStarted.hasStarted
            return started
        }
        // 给第二个调用调度窗口进入协调器的在途检查；闸门未放开，首个任务不会完成。
        // 是否真的命中在途分支由下方 audioData 断言证明：若第二个调用在首个任务落盘后
        // 才进入，resolveAudio 会命中磁盘缓存并返回空 audioData（readCachedData: false），
        // 断言会失败而不是假通过。
        for _ in 0..<50 { await Task.yield() }
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(provider.synthesisCount == 1)
        let gateWaitingCount = await gate.waitingCount
        #expect(gateWaitingCount == 1)
        await gate.open()

        let first = try await firstTask.value
        let second = try await secondTask.value
        #expect(provider.synthesisCount == 1)
        guard case .audio(let firstArtifact) = first, case .audio(let secondArtifact) = second else {
            Issue.record("两个调用都应得到音频结果")
            return
        }
        #expect(firstArtifact.audioData == Self.opaqueAudioBytes)
        #expect(secondArtifact.audioData == Self.opaqueAudioBytes)
        #expect(firstArtifact.fileURL == secondArtifact.fileURL)
        #expect(firstArtifact.fileURL != nil)
        #expect(temporaryCache.cache.cachedAudioURL(for: plan.cacheKey, format: plan.request.format) == firstArtifact.fileURL)
    }

    @Test func severeAnomalyDirectorAudioRetriesBasicOnceAndCachesUnderBasicKey() async throws {
        let temporaryCache = TTSRefactorFixtures.makeTemporaryAudioCache()
        defer { temporaryCache.cleanup() }

        let directorMarker: UInt8 = 0xD1
        let basicMarker: UInt8 = 0xB1
        let baseProvider = ControlledTTSProvider(
            kind: .mimo,
            capabilities: TTSProviderCapabilities(supportsDirectorContext: true),
            responder: { request in
                let marker = request.resolvedDirectorInstruction != nil ? directorMarker : basicMarker
                return .audio(TTSAudioArtifact(
                    audioData: Data([marker, 0x02, 0x03, 0x04, 0x05, 0x06]),
                    format: request.format
                ))
            }
        )
        let provider = DirectorCapableProvider(
            base: baseProvider,
            instruction: SpeechResolvedDirectorInstruction(instruction: "压低声音，缓慢演播")
        )
        // 导演版音频 20 秒（相对正文严重超长），基础版 2 秒（正常）。
        let coordinator = makeCoordinator(cache: temporaryCache.cache) { artifact in
            artifact.audioData.first == directorMarker ? 20.0 : 2.0
        }
        let profile = makeProfile(voice: "voice-a")
        let segment = makeSegment(
            id: "seg-0",
            text: "这是一句足够长的测试台词用来触发严重异常判定。",
            directorContext: SpeechDirectorContext(character: "旁白", isDialogue: false)
        )
        let directorPlan = ReadAloudCoordinator.synthesisPlan(for: segment, profile: profile, provider: provider)
        #expect(directorPlan.resolvedDirectorInstruction != nil)

        let output = try await coordinator.loadPlayableAudio(
            for: segment,
            profile: profile,
            provider: provider,
            sessionGeneration: 1
        )

        // 导演版合成 1 次 + 严重异常后追加基础合成 1 次，不继续重试。
        #expect(baseProvider.synthesisCount == 2)
        #expect(baseProvider.requests.first?.resolvedDirectorInstruction != nil)
        #expect(baseProvider.requests.last?.resolvedDirectorInstruction == nil)
        guard case .audio(let artifact) = output else {
            Issue.record("严重异常后应返回基础合成音频")
            return
        }
        #expect(artifact.audioData.first == basicMarker)

        var basicSegment = segment
        basicSegment.directorContext = nil
        let basicPlan = ReadAloudCoordinator.synthesisPlan(for: basicSegment, profile: profile, provider: provider)
        #expect(artifact.fileURL?.lastPathComponent == "\(basicPlan.cacheKey).mp3")
        #expect(temporaryCache.cache.cachedAudioURL(for: basicPlan.cacheKey, format: .mp3) != nil)
        // 严重异常的导演版音频不落盘。
        #expect(temporaryCache.cache.cachedAudioURL(for: directorPlan.cacheKey, format: .mp3) == nil)

        let stats = await coordinator.debugAnomalyStats()
        #expect(stats.fallbacks == 1)
    }

    // MARK: - T06：代际重置与 preservingKeys

    @Test func resetGenerationKeepsPreservingKeysAndRejectsStaleGeneration() async throws {
        let temporaryCache = TTSRefactorFixtures.makeTemporaryAudioCache()
        defer { temporaryCache.cleanup() }
        let coordinator = makeCoordinator(cache: temporaryCache.cache)
        let gate = SynthesisGate()
        let provider = ControlledTTSProvider(responder: { request in
            await gate.wait()
            return .audio(TTSAudioArtifact(audioData: Self.opaqueAudioBytes, format: request.format))
        })
        let profile = makeProfile(voice: "voice-a")

        let segmentA = makeSegment(id: "seg-a", text: "第一句话。")
        let segmentB = makeSegment(id: "seg-b", text: "第二句话。")
        let keyA = ReadAloudCoordinator.synthesisPlan(for: segmentA, profile: profile, provider: provider).cacheKey
        let keyB = ReadAloudCoordinator.synthesisPlan(for: segmentB, profile: profile, provider: provider).cacheKey
        #expect(keyA != keyB)

        let taskA = Task {
            try await coordinator.loadPlayableAudio(
                for: segmentA, profile: profile, provider: provider, sessionGeneration: 1
            )
        }
        let taskB = Task {
            try await coordinator.loadPlayableAudio(
                for: segmentB, profile: profile, provider: provider, sessionGeneration: 1
            )
        }
        await waitUntil("两个合成请求都在途") { provider.synthesisCount == 2 }

        // 新代际只保留匹配的预取键 A；无关的 B 必须被取消。
        await coordinator.resetGeneration(to: 2, preservingKeys: [keyA])
        await gate.open()

        let outputA = try await taskA.value
        guard case .audio = outputA else {
            Issue.record("被保留的在途任务应正常完成")
            return
        }
        do {
            _ = try await taskB.value
            Issue.record("未保留的在途任务应被取消")
        } catch is CancellationError {
            // expected
        }

        // 旧代际的新调用直接拒绝，不再创建网络请求。
        do {
            _ = try await coordinator.loadPlayableAudio(
                for: segmentA, profile: profile, provider: provider, sessionGeneration: 1
            )
            Issue.record("低于代际下限的调用应被拒绝")
        } catch is CancellationError {
            // expected
        }
        #expect(provider.synthesisCount == 2)
    }

    // MARK: - PR-20：预取保留键升代与迟到回调

    /// 预取回调记录器：在回调闭包内同步追加，保证句柄收尾后即可断言（不依赖额外调度）。
    private final class PrefetchReadyRecorder: @unchecked Sendable {
        struct Entry: Equatable, Sendable {
            let segmentID: String
            let cacheKey: String
            let generation: UInt64
        }

        private let lock = NSLock()
        private var storage: [Entry] = []

        var entries: [Entry] { lock.withLock { storage } }

        func record(segmentID: String, cacheKey: String, generation: UInt64) {
            lock.withLock {
                storage.append(Entry(segmentID: segmentID, cacheKey: cacheKey, generation: generation))
            }
        }
    }

    /// 预取保留键升代后：保留任务回调携带升代后的最新代际（会话可按当前代际接受）；
    /// 被取消任务不回调、不残留预取条目。
    @Test func resetGenerationRaisesPreservedPrefetchGenerationAndDropsCancelledCallback() async throws {
        let temporaryCache = TTSRefactorFixtures.makeTemporaryAudioCache()
        defer { temporaryCache.cleanup() }
        let coordinator = makeCoordinator(cache: temporaryCache.cache)
        let gate = SynthesisGate()
        let provider = ControlledTTSProvider(responder: { request in
            await gate.wait()
            return .audio(TTSAudioArtifact(audioData: Self.opaqueAudioBytes, format: request.format))
        })
        let profile = makeProfile(voice: "voice-a")
        let segmentA = makeSegment(id: "seg-a", text: "预取保留句。")
        let segmentB = makeSegment(id: "seg-b", text: "预取取消句。")
        let keyA = ReadAloudCoordinator.synthesisPlan(for: segmentA, profile: profile, provider: provider).cacheKey

        let recorder = PrefetchReadyRecorder()
        await coordinator.schedulePrefetch(
            segments: [segmentA, segmentB],
            from: -1,
            profile: profile,
            provider: provider,
            sessionGeneration: 1,
            onSegmentReady: { segmentID, cacheKey, _, readyGeneration in
                recorder.record(segmentID: segmentID, cacheKey: cacheKey, generation: readyGeneration)
            }
        )
        await waitUntil("两段预取请求进入 Provider") { provider.synthesisCount == 2 }
        let pendingHandles = await coordinator.debugPrefetchCompletionHandles()
        #expect(pendingHandles.count == 2)

        // 只保留 A 的键：A 条目升代保留，B 条目取消移除。
        await coordinator.resetGeneration(to: 2, preservingKeys: [keyA])
        await gate.open()
        for handle in pendingHandles {
            await handle.waitForCompletion()
        }

        let ready = recorder.entries
        #expect(ready.count == 1)
        #expect(ready.first?.segmentID == "seg-a")
        #expect(ready.first?.cacheKey == keyA)
        #expect(ready.first?.generation == 2)
        let remaining = await coordinator.debugPrefetchCount()
        #expect(remaining == 0)
    }
}
