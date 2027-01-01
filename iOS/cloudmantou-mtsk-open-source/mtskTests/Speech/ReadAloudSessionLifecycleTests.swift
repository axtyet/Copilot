import Foundation
import Testing
import UIKit
@testable import mtsk

/// PR-21（R3d）：官方配额计费节拍/耗尽、睡眠定时边界、后台保活决策与“播放活跃”展示口径。
/// 只断言行为等价与边界，不改既有断言。
@Suite("PR-21 ReadAloudSessionStore quota, sleep timer and background keep-alive", .serialized)
struct ReadAloudSessionLifecycleTests {

    private struct FixtureFailure: Error {}

    /// 后台标志盒：驱动注入的 `BackgroundPlaybackKeepAlive` 判断是否在后台。
    private final class BackgroundFlag {
        var isInBackground = false
    }

    @MainActor
    private final class Harness {
        let temp: TTSRefactorFixtures.TemporaryUserDefaults
        let cache: TTSRefactorFixtures.TemporaryAudioCache
        let controller = RecordingPlaybackController()
        let source: ControlledChapterSource
        let quota: OfficialListeningQuotaStore
        let keepAlive: BackgroundPlaybackKeepAlive
        let background: BackgroundFlag
        let chapters: [ReadAloudChapter]
        let session: ReadAloudSessionStore
        private let previousPrefetch: Bool

        init(
            profile: TTSProviderProfile,
            provider: ControlledTTSProvider,
            chapters: [ReadAloudChapter],
            unlocked: Bool = true,
            officialConfigured: Bool = false,
            uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        ) throws {
            guard let temp = TTSRefactorFixtures.TemporaryUserDefaults(prefix: "tts-pr21-lifecycle") else {
                throw FixtureFailure()
            }
            let cache = TTSRefactorFixtures.makeTemporaryAudioCache()
            let roleStore = SpeechRoleStore(defaults: temp.defaults)
            let consent = CloudTTSConsentStore(defaults: temp.defaults)
            let credentials = TTSRefactorFixtures.InMemoryCredentialStore()
            let quota = TTSRefactorFixtures.makeQuotaStore(defaults: temp.defaults, secureStore: credentials)
            let gate = TTSRefactorFixtures.makePremiumGate(unlocked: unlocked, defaults: temp.defaults)
            let background = BackgroundFlag()
            let keepAlive = BackgroundPlaybackKeepAlive(
                isBackground: { background.isInBackground },
                beginTask: { _, _ in UIBackgroundTaskIdentifier(rawValue: 21) },
                endTask: { _ in }
            )
            consent.grant(for: profile)
            let officialConfig: OfficialReaderSpeechConfig?
            if officialConfigured {
                officialConfig = try Self.officialConfig()
            } else {
                officialConfig = nil
            }
            self.temp = temp
            self.cache = cache
            self.source = ControlledChapterSource(chapters: chapters)
            self.quota = quota
            self.keepAlive = keepAlive
            self.background = background
            self.chapters = chapters
            previousPrefetch = TTSProfileStore.shared.enablePrefetch
            TTSProfileStore.shared.enablePrefetch = false
            session = ReadAloudSessionStore(
                playbackController: controller,
                playbackOwnership: PlaybackOwnership(notificationCenter: NotificationCenter()),
                backgroundKeepAlive: keepAlive,
                roleStore: roleStore,
                officialGateway: OfficialReaderSpeechGateway(
                    loadConfig: {
                        if let officialConfig { return officialConfig }
                        throw OfficialReaderSpeechError.configurationUnavailable
                    },
                    loadAccess: { throw OfficialReaderSpeechError.accessUnavailable },
                    send: { _ in throw URLError(.badURL) }
                ),
                audioCache: cache.cache,
                quotaStore: quota,
                premiumGateProvider: { gate },
                uptimeProvider: uptime,
                timerScheduler: { _, _ in ReadAloudTimerHandle(cancel: {}) },
                directorFeatureFlagProvider: { .disabled },
                providerFactory: { _ in provider },
                officialServiceConfiguredProvider: { officialConfigured },
                profilesProvider: { [profile, .defaultSystem] },
                secureStore: credentials,
                consentStore: consent
            )
        }

        func cleanup() {
            TTSProfileStore.shared.enablePrefetch = previousPrefetch
            cache.cleanup()
            temp.cleanup()
        }

        private static func officialConfig() throws -> OfficialReaderSpeechConfig {
            let catalog = OfficialReaderSpeechCatalog(
                version: 1, displayName: "官方模型", officialServiceEnabled: true,
                models: .init(speakerRecognition: ["mimo-v2.6-flash"], speechSynthesis: "mimo-v2.5-tts"),
                defaultVoice: "茉莉",
                voices: [.init(id: "茉莉", language: "zh", gender: "female", castingHint: nil)]
            )
            return try OfficialReaderSpeechConfig(
                rolesEndpoint: OfficialReaderSpeechConfig.defaultBaseURL,
                ttsEndpoint: OfficialReaderSpeechConfig.defaultBaseURL,
                catalog: catalog, rolesModel: "mimo-v2.6-flash", ttsModel: "mimo-v2.5-tts"
            )
        }
    }

    // MARK: - 构造辅助

    private func makeProvider(kind: TTSProviderKind = .mimo, duration: TimeInterval = 0.2) -> ControlledTTSProvider {
        ControlledTTSProvider(kind: kind, responder: { request in
            .audio(TTSAudioArtifact(
                audioData: TTSRefactorFixtures.silentWAVData(durationSeconds: duration),
                format: request.format, duration: duration
            ))
        })
    }

    private func makeChapter(index: Int, text: String) -> ReadAloudChapter {
        ReadAloudChapter(
            index: index, title: "PR-21 第 \(index + 1) 章", text: text,
            sourceID: "pr21-source", chapterID: "pr21-ch\(index)", chapterURL: "pr21://chapter/\(index)"
        )
    }

    @MainActor
    private func startSession(
        _ harness: Harness,
        profile: TTSProviderProfile,
        chapterIndex: Int = 0,
        initialText: String? = nil
    ) {
        let chapter = harness.chapters[chapterIndex]
        harness.session.startFromSource(
            context: TTSRefactorFixtures.BookA.context,
            source: harness.source,
            startChapterIndex: chapterIndex,
            initialTitle: chapter.title,
            initialText: initialText,
            voiceProfile: profile,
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

    // MARK: - 用例

    @MainActor
    @Test func officialQuotaBillsOnlyWhilePlayingWithClampedTickAndStopsOnExhaustion() async throws {
        var uptime: TimeInterval = 100
        let profile = OfficialTTSConfig.profile
        let harness = try Harness(
            profile: profile, provider: makeProvider(), chapters: [makeChapter(index: 0, text: "第一句只用于计费节拍验证。")],
            unlocked: false, officialConfigured: true, uptime: { uptime }
        )
        defer { harness.cleanup() }

        startSession(harness, profile: profile, initialText: harness.chapters[0].text)
        await waitUntil("官方音频起播") { harness.session.phase == .playing }
        #expect(harness.session.currentSpeechProfile.isOfficial)

        // 起算于 100：103 的 tick 只计 3s。
        uptime = 103
        harness.session.debugProcessProgressTick()
        #expect(abs(harness.quota.usedSecondsToday - 3) < 0.001)

        // 单次间隔 17s 只计上限 5s：停顿/漏 tick 不补记。
        uptime = 120
        harness.session.debugProcessProgressTick()
        #expect(abs(harness.quota.usedSecondsToday - 8) < 0.001)

        // 暂停：离播立即结算剩余增量并清起点；暂停期间 tick 不计费。
        uptime = 122
        harness.session.pause()
        #expect(abs(harness.quota.usedSecondsToday - 10) < 0.001)
        uptime = 140
        harness.session.debugProcessProgressTick()
        #expect(abs(harness.quota.usedSecondsToday - 10) < 0.001)

        // 恢复：重新起算，只计恢复后的增量。
        harness.session.resume()
        await waitUntil("恢复播放") { harness.session.phase == .playing }
        uptime = 141
        harness.session.debugProcessProgressTick()
        #expect(abs(harness.quota.usedSecondsToday - 11) < 0.001)

        // 余额只剩 2s：下一次 tick 计满即耗尽 → 停播并标记额度耗尽。
        harness.quota.recordListening(seconds: harness.quota.remainingSeconds() - 2)
        uptime = 143
        harness.session.debugProcessProgressTick()
        #expect(harness.quota.isExhausted())
        #expect(harness.session.phase.isFailed)
        #expect(harness.session.failureCategory == .quotaExhausted)
        // 耗尽后继续 tick 不重复计费、不复活。
        uptime = 150
        harness.session.debugProcessProgressTick()
        #expect(harness.session.phase.isFailed)
        #expect(harness.quota.remainingSeconds() == 0)
    }

    @MainActor
    @Test func sleepTimerStopsAtCueSegmentAndChapterBoundaries() async throws {
        let chapters = [
            makeChapter(index: 0, text: "第一句先读。第二句后读。"),
            makeChapter(index: 1, text: "第二章只有这一句话。")
        ]
        let harness = try Harness(profile: .defaultSystem, provider: makeProvider(), chapters: chapters)
        defer { harness.cleanup() }

        startSession(harness, profile: .defaultSystem, initialText: chapters[0].text)
        await waitUntil("系统语音起播") { harness.session.phase == .playing }
        let cues = try #require(harness.session.segments.first?.cues)
        #expect(cues.count == 2)

        // ① 播完当前句：锚定设置时刻的 Cue，锚点离开即停。
        harness.session.setSleepTimer(.endOfSegment)
        #expect(harness.session.sleepTimerOption == .endOfSegment)
        #expect(harness.session.sleepTimerRemainingSeconds == nil)
        harness.controller.emitSystemSpeechRange(cues[1].sourceUTF16Range)
        #expect(harness.session.phase == .idle)
        #expect(harness.session.currentChapterIndex == 0)

        // ② 播完当前章：逐句读完到章末，自动续章前停播，不切换章节。
        startSession(harness, profile: .defaultSystem, initialText: chapters[0].text)
        await waitUntil("系统语音再次起播") { harness.session.phase == .playing }
        harness.session.setSleepTimer(.endOfChapter)
        harness.controller.emitFinished()
        await waitUntil("第一句播完继续第二句") { harness.session.phase == .playing && harness.session.currentCue?.id == cues[1].id }
        harness.controller.emitFinished()
        #expect(harness.session.phase == .idle)
        #expect(harness.session.currentChapterIndex == 0)

        // ③ 手动切章不受“播完当前章”影响：仍进入下一章起播。
        harness.session.nextChapter()
        await waitUntil("手动下一章进入第 2 章") {
            harness.session.currentChapterIndex == 1 && harness.session.phase == .playing
        }
    }

    @MainActor
    @Test func backgroundGapSustainFollowsPlaybackPhaseAndAudioTail() async throws {
        let chapters = [
            makeChapter(index: 0, text: "第一章用于后台保活验证。"),
            makeChapter(index: 1, text: "第二章用于后台保活验证。")
        ]
        var profile = TTSProviderProfile.defaultOpenAI
        profile.name = "PR-21 音频语音"
        profile.voice = "pr21-voice"
        let harness = try Harness(
            profile: profile, provider: makeProvider(kind: .openAICompatible, duration: 5.0), chapters: chapters
        )
        defer { harness.cleanup() }

        // 准备间隙：缺起始正文经 source 加载并挂起，phase 停在 .preparing；后台应立即申请保活。
        harness.background.isInBackground = true
        harness.source.hold(0)
        startSession(harness, profile: profile)
        await waitUntil("停在 preparing 等章节") { harness.session.phase == .preparing }
        #expect(harness.keepAlive.isHolding)
        #expect(harness.keepAlive.beginCount == 1)
        #expect(harness.session.isMiniPillActivelyPlaying)

        // 放行后起播：出声中且距段尾远 → 交还后台任务。
        harness.source.release(0)
        await waitUntil("音频起播") { harness.session.phase == .playing && harness.session.currentChapterIndex == 0 }
        #expect(!harness.keepAlive.isHolding)
        #expect(harness.keepAlive.endCount == 1)
        #expect(harness.session.isMiniPillActivelyPlaying)

        // 进入段尾提前量内 → 申请一次；重复 tick 不叠加。
        harness.controller.seek(to: 4.2)
        harness.session.debugProcessProgressTick()
        #expect(harness.keepAlive.isHolding)
        #expect(harness.keepAlive.beginCount == 2)
        harness.session.debugProcessProgressTick()
        #expect(harness.keepAlive.beginCount == 2)

        // 离开提前量（seek 回前段）→ 交还任务。
        harness.controller.seek(to: 0.2)
        harness.session.debugProcessProgressTick()
        #expect(!harness.keepAlive.isHolding)
        #expect(harness.keepAlive.endCount == 2)

        // 段尾持有中暂停 → 交还（暂停态不占后台额度）。
        harness.controller.seek(to: 4.2)
        harness.session.debugProcessProgressTick()
        #expect(harness.keepAlive.isHolding)
        harness.session.pause()
        #expect(harness.session.phase == .paused)
        #expect(!harness.keepAlive.isHolding)
        #expect(!harness.session.isMiniPillActivelyPlaying)

        // 恢复后在后台段尾再持有；回到前台刷新 → 交还残留任务。
        harness.session.resume()
        await waitUntil("恢复播放") { harness.session.phase == .playing }
        #expect(harness.keepAlive.isHolding)
        harness.background.isInBackground = false
        harness.session.noteEnteredBackgroundForPlayback()
        #expect(!harness.keepAlive.isHolding)
        harness.session.stop()
    }
}
