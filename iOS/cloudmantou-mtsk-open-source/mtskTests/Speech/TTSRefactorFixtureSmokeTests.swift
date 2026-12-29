import Foundation
import Testing
@testable import mtsk

@Suite("TTS refactor fixtures and test doubles", .serialized)
struct TTSRefactorFixtureSmokeTests {

    private struct FixturePlaybackFailure: Error {}
    private struct FixtureProgressFailure: Error {}

    private actor CompletionFlag {
        private(set) var value = false
        func mark() { value = true }
    }

    @Test func fixturesProduceStableChaptersAndSegments() throws {
        #expect(TTSRefactorFixtures.BookA.chapters.count == 3)
        #expect(TTSRefactorFixtures.BookB.chapters.count == 1)

        let chapter1 = try #require(TTSRefactorFixtures.BookA.chapters.first)
        let segments = TTSRefactorFixtures.segmentTexts(of: chapter1)
        #expect(segments.count == 10)
        #expect(segments[1] == TTSRefactorFixtures.BookA.chapter1Paragraphs[1])

        let needle = "“今晚的风，比昨天暖一些。”"
        let offset = try #require(TTSRefactorFixtures.utf16Offset(of: needle, in: chapter1.text))
        let located = (chapter1.text as NSString).substring(
            with: NSRange(location: offset, length: (needle as NSString).length)
        )
        #expect(located == needle)

        let chapter2 = TTSRefactorFixtures.BookA.chapters[1]
        #expect(TTSRefactorFixtures.segmentTexts(of: chapter2).count == 2)

        #expect(
            TTSRefactorFixtures.BookB.reusedParagraph
                == TTSRefactorFixtures.BookA.chapter1Paragraphs[1]
        )
        #expect(TTSRefactorFixtures.BookA.bookID != TTSRefactorFixtures.BookB.bookID)
    }

    @Test func silentWAVFixtureHasValidHeader() {
        let data = TTSRefactorFixtures.silentWAVData(durationSeconds: 0.1)
        #expect(data.count > 44)
        #expect(String(data: data.prefix(4), encoding: .ascii) == "RIFF")
        #expect(String(data: data.dropFirst(8).prefix(4), encoding: .ascii) == "WAVE")
    }

    @Test func controlledProviderRecordsRequests() async throws {
        let provider = ControlledTTSProvider(kind: .mimo)
        let request = TTSSynthesisRequest(text: "测试文本", voice: "冰糖", speed: 1.2, profileID: UUID())
        let output = try await provider.synthesize(request)

        guard case .audio(let artifact) = output else {
            Issue.record("默认替身应返回音频")
            return
        }
        #expect(!artifact.audioData.isEmpty)
        #expect(provider.synthesisCount == 1)
        #expect(provider.requests.first?.text == "测试文本")
        #expect(provider.requests.first?.voice == "冰糖")
        try await provider.testConnection()
        #expect(provider.connectionTestCount == 1)
    }

    @Test func controlledChapterSourceHoldsAndReleases() async throws {
        let source = ControlledChapterSource(chapters: TTSRefactorFixtures.BookA.chapters)
        source.hold(1)

        let flag = CompletionFlag()
        let task = Task {
            let chapter = try await source.chapter(at: 1)
            await flag.mark()
            return chapter
        }

        var recorded = false
        for _ in 0..<100 {
            if source.requests.contains(.chapter(index: 1)) {
                recorded = true
                break
            }
            await Task.yield()
        }
        #expect(recorded)

        await Task.yield()
        let finishedBeforeRelease = await flag.value
        #expect(!finishedBeforeRelease)

        source.release(1)
        let chapter = try await task.value
        #expect(chapter?.title == "第二章 门")
        let finishedAfterRelease = await flag.value
        #expect(finishedAfterRelease)

        let next = try await source.nextReadableChapter(after: 0)
        #expect(next?.index == 1)
        let previous = try await source.previousReadableChapter(before: 1)
        #expect(previous?.index == 0)
        let none = try await source.nextReadableChapter(after: 2)
        #expect(none == nil)
    }

    @Test func controlledChapterSourceThrowsInjectedFailure() async {
        let source = ControlledChapterSource(chapters: TTSRefactorFixtures.BookA.chapters)
        source.fail(2, with: FixturePlaybackFailure())
        do {
            _ = try await source.chapter(at: 2)
            Issue.record("注入的失败应被抛出")
        } catch {
            #expect(error is FixturePlaybackFailure)
        }
        #expect(source.requests == [.chapter(index: 2)])
    }

    @Test func progressRepositoryMirrorsTombstoneAndTimestampRules() async throws {
        let repository = InMemoryReadAloudProgressRepository()

        let newer = ReadAloudProgressEntry(
            bookID: "book",
            chapterIndex: 1,
            textOffset: 100,
            updatedAt: Date(timeIntervalSince1970: 200)
        )
        let older = ReadAloudProgressEntry(
            bookID: "book",
            chapterIndex: 0,
            textOffset: 10,
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        let stale = ReadAloudProgressEntry(
            bookID: "book",
            chapterIndex: 0,
            textOffset: 1,
            updatedAt: Date(timeIntervalSince1970: 50)
        )

        try await repository.save(newer)
        try await repository.save(older)
        let afterNewer = await repository.entries["book"]
        #expect(afterNewer?.textOffset == 100)

        try await repository.save(stale)
        let afterStale = await repository.entries["book"]
        #expect(afterStale?.textOffset == 100)

        try await repository.retire(bookID: "book")
        let retiredLatest = ReadAloudProgressEntry(
            bookID: "book",
            chapterIndex: 2,
            textOffset: 999,
            updatedAt: Date(timeIntervalSince1970: 300)
        )
        try await repository.save(retiredLatest)
        let afterRetiredSave = await repository.entries["book"]
        #expect(afterRetiredSave?.textOffset == 100)

        try await repository.revive(bookID: "book")
        try await repository.save(retiredLatest)
        let afterRevive = await repository.entries["book"]
        #expect(afterRevive?.textOffset == 999)

        let events = await repository.events
        #expect(events.filter { $0 == .save(newer) }.count == 1)
        #expect(events.contains(.retire(bookID: "book")))
        #expect(events.contains(.revive(bookID: "book")))
    }

    @Test func progressRepositoryCanFailOnceAndBlockSaves() async throws {
        let repository = InMemoryReadAloudProgressRepository()
        let entry = ReadAloudProgressEntry(
            bookID: "book",
            chapterIndex: 0,
            textOffset: 1,
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        await repository.failNextSave(with: FixtureProgressFailure())
        do {
            try await repository.save(entry)
            Issue.record("第一次保存应失败")
        } catch {
            #expect(error is FixtureProgressFailure)
        }
        try await repository.save(entry)
        let stored = await repository.entries["book"]
        #expect(stored?.textOffset == 1)

        await repository.blockSaves()
        let flag = CompletionFlag()
        let blockedTask = Task {
            try await repository.save(entry)
            await flag.mark()
        }
        await Task.yield()
        let finishedBeforeUnblock = await flag.value
        #expect(!finishedBeforeUnblock)

        await repository.unblockSaves()
        try await blockedTask.value
        let finishedAfterUnblock = await flag.value
        #expect(finishedAfterUnblock)
    }

    @MainActor
    @Test func recordingPlaybackControllerRecordsEventsAndCallbacks() throws {
        let controller = RecordingPlaybackController()

        try controller.play(
            source: .system(text: "你好", voiceIdentifier: "zh-CN", speed: 1.0, pitch: 1.0),
            rate: 1.25,
            systemBaseOffset: 0
        )
        #expect(controller.isPlaying)
        #expect(controller.isSystemSpeech)
        #expect(controller.events.contains(.play(
            source: .system(text: "你好", voiceIdentifier: "zh-CN", speed: 1.0, pitch: 1.0),
            rate: 1.25,
            systemBaseOffset: 0
        )))

        controller.pause()
        #expect(!controller.isPlaying)
        controller.resume()
        #expect(controller.isPlaying)

        let url = URL(fileURLWithPath: "/tmp/fixture.mp3")
        controller.syncQueuedAudioFiles([QueuedAudioSegment(segmentID: "s1", fileURL: url)])
        controller.setRate(1.5)
        controller.seek(to: 12)
        controller.updateNowPlaying(
            title: "书 A",
            author: "测试作者",
            chapterTitle: "第一章",
            coverImage: nil,
            elapsedOverride: nil,
            durationOverride: nil
        )

        #expect(controller.events.contains(.syncQueue([QueuedAudioSegment(segmentID: "s1", fileURL: url)])))
        #expect(controller.events.contains(.setRate(1.5)))
        #expect(controller.events.contains(.seek(12)))
        #expect(controller.events.contains(.updateNowPlaying(title: "书 A", chapterTitle: "第一章")))

        var finished = false
        var failed = false
        var externalPause = false
        controller.onPlaybackFinished = { finished = true }
        controller.onPlaybackError = { _ in failed = true }
        controller.onPlaybackPausedExternally = { externalPause = true }

        controller.emitFinished()
        #expect(finished)
        controller.emitError(FixturePlaybackFailure())
        #expect(failed)
        controller.emitPausedExternally()
        #expect(externalPause)

        controller.sendRemoteCommand(.next)
        #expect(controller.sentRemoteCommands.count == 1)
    }

    @MainActor
    @Test func premiumGatesRespectInjectedEntitlements() throws {
        let temp = try #require(TTSRefactorFixtures.TemporaryUserDefaults(prefix: "tts-refactor-gates"))
        defer { temp.cleanup() }

        let proGate = TTSRefactorFixtures.makePremiumGate(unlocked: true, defaults: temp.defaults)
        let freeGate = TTSRefactorFixtures.makePremiumGate(unlocked: false, defaults: temp.defaults)

        #expect(proGate.allows(.customThirdPartyTTS))
        #expect(proGate.allows(.multiRoleListening))
        #expect(proGate.allows(.officialUnlimitedListening))

        #expect(!freeGate.allows(.customThirdPartyTTS))
        #expect(!freeGate.allows(.multiRoleListening))
        #expect(!freeGate.allows(.officialUnlimitedListening))

        #expect(SpeechAccessPolicy.allowsCustomThirdPartyTTS(gate: proGate))
        #expect(!SpeechAccessPolicy.allowsCustomThirdPartyTTS(gate: freeGate))
        #expect(SpeechAccessPolicy.hasUnlimitedOfficialListening(gate: proGate))
        #expect(!SpeechAccessPolicy.hasUnlimitedOfficialListening(gate: freeGate))
    }

    @MainActor
    @Test func quotaFixtureUsesIsolatedDefaultsAndStartsEmpty() throws {
        let temp = try #require(TTSRefactorFixtures.TemporaryUserDefaults(prefix: "tts-refactor-quota"))
        defer { temp.cleanup() }
        let credentials = TTSRefactorFixtures.InMemoryCredentialStore()

        let quota = TTSRefactorFixtures.makeQuotaStore(
            defaults: temp.defaults,
            secureStore: credentials
        )
        #expect(quota.dailyLimitSeconds == 1800)
        #expect(quota.remainingSeconds() == 1800)
        #expect(!quota.isExhausted())
    }

    @MainActor
    @Test func recordingPlaybackControllerMirrorsInMemoryAudioTransitions() throws {
        let controller = RecordingPlaybackController()
        var states: [Bool] = []
        controller.onPlaybackStateChanged = { states.append($0) }

        // 纯内存 WAV：没有 fileURL，生产 playAudioData 成功后同样持有可 seek 音频。
        let wav = TTSRefactorFixtures.silentWAVData(durationSeconds: 0.2)
        let artifact = TTSAudioArtifact(audioData: wav, format: .wav)
        try controller.play(source: .audio(artifact), rate: 1.0, systemBaseOffset: 0)

        #expect(controller.isPlaying)
        #expect(!controller.isSystemSpeech)
        #expect(controller.supportsTimeSeek)
        #expect(controller.hasSeekableAudio)
        #expect(abs(controller.duration - 0.2) < 0.01)
        #expect(states == [true])

        controller.seek(to: 0.1)
        #expect(abs(controller.currentTime - 0.1) < 0.01)
        controller.seek(to: 99)
        #expect(abs(controller.currentTime - controller.duration) < 0.001)

        // play -> pause -> 重复 pause -> resume -> stop：true/false/true/false 各一次。
        controller.pause()
        controller.pause()
        controller.resume()
        #expect(states == [true, false, true])

        controller.stop()
        #expect(states == [true, false, true, false])
        #expect(!controller.isPlaying)
        #expect(!controller.hasSeekableAudio)
        #expect(controller.duration == 0)
        #expect(controller.currentTime == 0)

        // stop 后没有有效音频：resume 不应假成功，也不应重复回调。
        controller.resume()
        #expect(!controller.isPlaying)
        #expect(states == [true, false, true, false])
    }

    @MainActor
    @Test func recordingPlaybackControllerMirrorsSystemSpeechTransitions() throws {
        let controller = RecordingPlaybackController()
        var states: [Bool] = []
        controller.onPlaybackStateChanged = { states.append($0) }

        try controller.play(
            source: .system(text: "你好", voiceIdentifier: "zh-CN", speed: 1.0, pitch: 1.0),
            rate: 1.25,
            systemBaseOffset: 7
        )
        #expect(controller.isPlaying)
        #expect(controller.isSystemSpeech)
        #expect(!controller.supportsTimeSeek)
        #expect(!controller.hasSeekableAudio)
        #expect(controller.systemSpeechBaseOffset == 7)
        #expect(states == [true])

        // 系统语音没有时间轴，seek 是 no-op。
        controller.seek(to: 3)
        #expect(controller.currentTime == 0)

        controller.pause()
        controller.pause()
        controller.resume()
        #expect(states == [true, false, true])

        controller.emitFinished()
        #expect(states == [true, false, true, false])
        #expect(!controller.isPlaying)
        #expect(!controller.isSystemSpeech)
        #expect(controller.duration == 0)
        #expect(controller.currentTime == 0)

        // 播完后没有可恢复的 utterance，resume 不应把 isPlaying 置回 true。
        controller.resume()
        #expect(!controller.isPlaying)
        #expect(states == [true, false, true, false])
    }
}
