import SwiftUI

/// A short sample uses the same provider and playback implementation as the book, with its own queue.
@MainActor
final class SpeechVoiceAudition: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var finished = false
    @Published private(set) var error: String?
    private lazy var player = AudioPlaybackController()
    private var task: Task<Void, Never>?
    private var pausedCue: String?
    private var pausedBook: String?
    private var auditioningOfficial = false
    private var officialStartedUptime: TimeInterval?

    func start(profile: TTSProviderProfile, text: String, environment: AppEnvironment) {
        stop()
        do {
            try SpeechAccessPolicy.requireAccess(for: profile)
        } catch {
            self.error = error.localizedDescription
            return
        }
        let session = ReadAloudSessionStore.shared
        if session.phase == .playing {
            pausedBook = session.readAloudBookID
            pausedCue = session.currentCue?.id
            session.pause()
        }
        active = true
        finished = false
        error = nil
        auditioningOfficial = profile.isOfficial && !SpeechAccessPolicy.hasUnlimitedOfficialListening()
        officialStartedUptime = nil
        player.onPlaybackFinished = { [weak self] in
            self?.finished = true
            self?.stop()
        }
        player.onPlaybackError = { [weak self] failure in
            self?.error = failure.localizedDescription
            self?.stop()
        }
        task = Task {
            do {
                if profile.kind == .system { try await player.prepareSystemVoice() }
                let options = profile.synthesisOptions
                let sample = TTSSynthesisRequest(text: String(text.prefix(96)), voice: profile.voice, speed: options.speed,
                    pitch: options.pitch, emotion: options.emotion, language: options.language, format: options.format,
                    sampleRate: options.sampleRate, profileID: profile.id)
                let audio = try await TTSProviderFactory.makeProvider(
                    for: profile,
                    environment: environment
                ).synthesize(sample)
                try Task.checkCancellation()
                try player.play(source: audio)
                if self.auditioningOfficial {
                    self.officialStartedUptime = ProcessInfo.processInfo.systemUptime
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                stop()
            }
        }
    }

    func stop() {
        guard active else { return }
        if auditioningOfficial, let started = officialStartedUptime {
            let elapsed = min(max(ProcessInfo.processInfo.systemUptime - started, 0), 30.0)
            if elapsed > 0 {
                OfficialListeningQuotaStore.shared.recordListening(seconds: elapsed, persistImmediately: true)
            }
        }
        auditioningOfficial = false
        officialStartedUptime = nil
        task?.cancel()
        task = nil
        active = false
        let session = ReadAloudSessionStore.shared
        if session.phase == .idle || session.phase == .ended || session.phase.isFailed {
            player.stop()
        } else {
            player.resetPlayback()
        }
        if let pausedBook, pausedBook == session.readAloudBookID, pausedCue == session.currentCue?.id, session.phase == .paused {
            session.resume()
        }
        pausedBook = nil
        pausedCue = nil
    }

    func reset() {
        stop()
        finished = false
        error = nil
    }
}
