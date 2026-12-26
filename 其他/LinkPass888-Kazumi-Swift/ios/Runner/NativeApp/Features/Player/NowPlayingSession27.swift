import Foundation

#if canImport(NowPlaying)

import NowPlaying
import Observation

@available(iOS 27.0, *)
@MainActor
final class NowPlayingSessionPublisher: NowPlayingModernPublishing {
    var onFailure: (@MainActor () -> Void)?
    var onActive: (@MainActor () -> Void)?

    private let card = NowPlayingSessionCard()
    private let makeCommands: @MainActor (Bool, Bool) -> [MediaCommand]

    private var session: MediaSession<NowPlayingSessionCard>?
    private var activation: Task<Void, Never>?
    private var terminated = false
    private var nextEnabled: Bool?
    private var previousEnabled: Bool?

    init(makeCommands: @escaping @MainActor (Bool, Bool) -> [MediaCommand]) {
        self.makeCommands = makeCommands
    }

    // MARK: - NowPlayingModernPublishing

    func publish(_ payload: NowPlayingPublishPayload) {
        guard !terminated else { return }

        applyCommandAvailability(next: payload.nextEnabled, previous: payload.previousEnabled)

        if payload.rebuildContent || card.content == nil {
            card.content = Self.makeContent(payload)
            card.commands = makeCommands(nextEnabled ?? true, previousEnabled ?? true)
        }
        card.playbackSnapshot = Self.makeSnapshot(payload)

        startSessionIfNeeded()
    }

    func setCommandAvailability(next: Bool?, previous: Bool?) {
        guard !terminated else { return }
        applyCommandAvailability(next: next, previous: previous)
    }

    private func applyCommandAvailability(next: Bool?, previous: Bool?) {
        guard next != nextEnabled || previous != previousEnabled else { return }
        nextEnabled = next
        previousEnabled = previous
        guard card.content != nil else { return }
        card.commands = makeCommands(next ?? true, previous ?? true)
    }

    func clear() {
        terminated = true
        activation?.cancel()
        activation = nil
        session = nil
        card.content = nil
        card.playbackSnapshot = nil
        card.commands = []
    }

    // MARK: - 内部

    private func startSessionIfNeeded() {
        guard session == nil else { return }

        card.commands = makeCommands(nextEnabled ?? true, previousEnabled ?? true)
        let session = MediaSession(card)
        self.session = session

        guard session.canBecomeApplicationPrimary else {
            fail(reason: "canBecomeApplicationPrimary=false")
            return
        }

        activation = Task { [weak self] in
            do {
                try await session.requestToBecomeApplicationPrimary()
                guard let self, !self.terminated else { return }

                if !session.isSystemPrimary {
                    do {
                        try await session.requestToBecomeSystemPrimary()
                    } catch {
                        guard !self.terminated else { return }
                        KazumiLogBuffer.player(
                            String(localized: "正在播放（iOS 27）：申请系统主会话失败（\(String(describing: error))），保留应用主会话")
                        )
                    }
                }
                guard !self.terminated else { return }
                self.onActive?()
                KazumiLogBuffer.player(
                    String(localized: "正在播放（iOS 27）：主会话状态 application=\(String(describing: session.isApplicationPrimary)) system=\(String(describing: session.isSystemPrimary))")
                )
            } catch {
                guard let self, !self.terminated else { return }
                KazumiLogBuffer.player("正在播放（iOS 27）：申请应用主会话失败（\(error)），退回旧接口")
                self.fail(reason: "requestToBecomeApplicationPrimary failed")
            }
        }
    }

    private func fail(reason: String) {
        guard !terminated else { return }
        terminated = true
        activation?.cancel()
        activation = nil
        session = nil
        card.content = nil
        card.playbackSnapshot = nil
        KazumiLogBuffer.player("正在播放（iOS 27）：新接口不可用（\(reason)）")
        onFailure?()
    }

    private static func makeContent(_ payload: NowPlayingPublishPayload) -> GenericContent {
        GenericContent(
            id: payload.contentID,
            title: payload.title,
            subtitle: payload.subtitle.isEmpty ? nil : payload.subtitle,
            type: .audio,
            duration: payload.duration > 0 ? .finite(payload.duration) : nil,
            artwork: makeArtwork(payload)
        )
    }

    private static func makeArtwork(_ payload: NowPlayingPublishPayload) -> Artwork? {
        guard let data = payload.artworkData else { return nil }
        return Artwork(id: payload.artworkID) { _ in
            try ArtworkRepresentation(data: data)
        }
    }

    private static func makeSnapshot(_ payload: NowPlayingPublishPayload) -> MediaPlaybackSnapshot {
        let state: MediaPlaybackSnapshot.PlaybackState =
            payload.isPlaying
                ? (payload.rate > 0 ? .playing(rate: Float(payload.rate)) : .buffering)
                : .paused
        return MediaPlaybackSnapshot(
            state: state,
            elapsedTime: payload.elapsed,
            timestamp: Date()
        )
    }
}

@available(iOS 27.0, *)
@Observable
@MainActor
private final class NowPlayingSessionCard: MediaSessionRepresentable {
    let id = "kazumi.now-playing.session"
    var content: (any MediaContentRepresentable)?
    var playbackSnapshot: MediaPlaybackSnapshot?
    var commands: [MediaCommand] = []
}

#endif
