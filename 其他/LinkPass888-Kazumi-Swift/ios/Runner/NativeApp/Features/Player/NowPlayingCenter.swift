import MediaPlayer
import QuartzCore
import UIKit
#if canImport(NowPlaying)
import NowPlaying
#endif

struct NowPlayingPublishPayload {
    var artworkID: String
    var contentID: String
    var title: String
    var subtitle: String
    var duration: Double
    var elapsed: Double
    var isPlaying: Bool
    var rate: Double
    var artworkData: Data?
    var nextEnabled: Bool?
    var previousEnabled: Bool?
    var rebuildContent: Bool
}

@MainActor
protocol NowPlayingModernPublishing: AnyObject {
    var onFailure: (@MainActor () -> Void)? { get set }
    var onActive: (@MainActor () -> Void)? { get set }
    func publish(_ payload: NowPlayingPublishPayload)
    func setCommandAvailability(next: Bool?, previous: Bool?)
    func clear()
}

@MainActor
final class NowPlayingCenter {
    static let shared = NowPlayingCenter()

    static var modernSupported: Bool {
        #if canImport(NowPlaying)
        if #available(iOS 27.0, *) { return true }
        #endif
        return false
    }

    private enum PublishingPath { case idle, modern, legacy }
    private var publishingPath: PublishingPath = .idle

    var usesLegacyRemoteControls: Bool {
        publishingPath == .legacy || (publishingPath == .idle && !Self.modernSupported)
    }

    var diagnosticSummary: String {
        switch publishingPath {
        case .idle:
            return "NowPlaying=idle preferred=\(Self.modernSupported ? "modern" : "legacy")"
        case .modern:
            return "NowPlaying=modern publisher=\(modernPublisher != nil)"
                + " localPublished=\(lastSyncSnapshot != nil) playing=\(commands.isPlaying) rate=\(lastRate)"
        case .legacy:
            let center = MPNowPlayingInfoCenter.default()
            return String(localized: "NowPlaying=legacy 卡片字段=\(String(describing: center.nowPlayingInfo?.count ?? 0))")
                + String(localized: " 状态=\(String(describing: center.playbackState.rawValue))")
        }
    }

    var onPlay: (() -> Void)? {
        get { commands.onPlay }
        set { commands.onPlay = newValue }
    }
    var onPause: (() -> Void)? {
        get { commands.onPause }
        set { commands.onPause = newValue }
    }
    var onNext: (() -> Void)? {
        get { commands.onNext }
        set { commands.onNext = newValue }
    }
    var onPrevious: (() -> Void)? {
        get { commands.onPrevious }
        set { commands.onPrevious = newValue }
    }
    var onSeek: ((Double) -> Void)? {
        get { commands.onSeek }
        set { commands.onSeek = newValue }
    }

    private final class CommandBox: @unchecked Sendable {
        private let lock = NSLock()
        private var play: (() -> Void)?
        private var pause: (() -> Void)?
        private var next: (() -> Void)?
        private var previous: (() -> Void)?
        private var seek: ((Double) -> Void)?
        private var playing = false

        var onPlay: (() -> Void)? {
            get { lock.lock(); defer { lock.unlock() }; return play }
            set { lock.lock(); defer { lock.unlock() }; play = newValue }
        }
        var onPause: (() -> Void)? {
            get { lock.lock(); defer { lock.unlock() }; return pause }
            set { lock.lock(); defer { lock.unlock() }; pause = newValue }
        }
        var onNext: (() -> Void)? {
            get { lock.lock(); defer { lock.unlock() }; return next }
            set { lock.lock(); defer { lock.unlock() }; next = newValue }
        }
        var onPrevious: (() -> Void)? {
            get { lock.lock(); defer { lock.unlock() }; return previous }
            set { lock.lock(); defer { lock.unlock() }; previous = newValue }
        }
        var onSeek: ((Double) -> Void)? {
            get { lock.lock(); defer { lock.unlock() }; return seek }
            set { lock.lock(); defer { lock.unlock() }; seek = newValue }
        }
        var isPlaying: Bool {
            get { lock.lock(); defer { lock.unlock() }; return playing }
            set { lock.lock(); defer { lock.unlock() }; playing = newValue }
        }
    }

    private let commands = CommandBox()

    private struct Info: Equatable {
        var title: String
        var artist: String
        var albumTitle: String
        var artworkURL: String
        var duration: Double
        var episode: Int
        var episodeCount: Int
    }

    private var info: Info?
    private var artworkCache: [String: MPMediaItemArtwork] = [:]
    private var artworkDataCache: [String: Data] = [:]
    private var artworkRecency: [String] = []
    private static let artworkCacheLimit = 8

    private var modernPublisher: (any NowPlayingModernPublishing)?
    private var modernRetryNotBefore: Date?
    private var modernFailureCount = 0
    private static let modernRetryDelay: TimeInterval = 12
    private static let modernMaxFailures = 8
    private var legacyCommandTargets: [(command: MPRemoteCommand, token: Any)] = []
    private var lastRate: Double = 0
    private var lastElapsed: Double = 0
    private var lastState: MPNowPlayingPlaybackState = .stopped

    private struct SyncSnapshot {
        var title: String
        var artist: String
        var duration: Double
        var elapsedTime: Double
        var effectiveRate: Double
        var isPlaying: Bool
        var artworkKey: String
        var timestamp: CFTimeInterval
    }

    private var lastSyncSnapshot: SyncSnapshot?

    private var writeCount = 0
    private var skipCount = 0

    private init() {}

    // MARK: - 遥控指令

    func configureRemoteCommands() {
        guard usesLegacyRemoteControls else { return }
        switchPublishingPath(to: .legacy)
    }

    private func switchPublishingPath(to next: PublishingPath) {
        guard publishingPath != next else { return }
        switch publishingPath {
        case .modern:
            modernPublisher?.onFailure = nil
            modernPublisher?.onActive = nil
            modernPublisher?.clear()
            modernPublisher = nil
        case .legacy:
            clearLegacyPublisher()
        case .idle:
            break
        }
        publishingPath = next
        switch next {
        case .modern:
            if #available(iOS 27.0, *) {
                modernPublisher = makeModernPublisher()
            }
        case .legacy:
            configureLegacyCommands()
            if let info {
                setLegacyCommandAvailability(
                    next: info.episodeCount > 0 ? info.episode < info.episodeCount : nil,
                    previous: info.episodeCount > 0 ? info.episode > 1 : nil
                )
            }
        case .idle:
            break
        }
    }

    private func configureLegacyCommands() {
        guard legacyCommandTargets.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true

        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
        center.seekForwardCommand.isEnabled = false
        center.seekBackwardCommand.isEnabled = false

        legacyCommandTargets = Self.registerCommandHandlers(commands, center: center)
    }

    private func setLegacyCommandAvailability(next: Bool?, previous: Bool?) {
        let center = MPRemoteCommandCenter.shared()
        if let next { center.nextTrackCommand.isEnabled = next }
        if let previous { center.previousTrackCommand.isEnabled = previous }
    }

    private func clearLegacyPublisher() {
        for target in legacyCommandTargets {
            target.command.removeTarget(target.token)
            target.command.isEnabled = false
        }
        legacyCommandTargets.removeAll()
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
        lastState = .stopped
        PlayerAudioSession.endRemoteControlEventsIfNeeded()
    }

    private nonisolated static func registerCommandHandlers(
        _ box: CommandBox,
        center: MPRemoteCommandCenter
    ) -> [(command: MPRemoteCommand, token: Any)] {
        let play = center.playCommand.addTarget { _ in
            guard box.onPlay != nil else { return .commandFailed }
            Task { @MainActor in box.onPlay?() }
            return .success
        }

        let pause = center.pauseCommand.addTarget { _ in
            guard box.onPause != nil else { return .commandFailed }
            Task { @MainActor in box.onPause?() }
            return .success
        }

        let toggle = center.togglePlayPauseCommand.addTarget { _ in
            guard box.onPlay != nil || box.onPause != nil else { return .commandFailed }
            Task { @MainActor in
                if box.isPlaying { box.onPause?() } else { box.onPlay?() }
            }
            return .success
        }

        let next = center.nextTrackCommand.addTarget { _ in
            KazumiLogBuffer.player("遥控：收到下一集")
            guard box.onNext != nil else {
                KazumiLogBuffer.player("遥控：下一集没有回调（播放页没接上）")
                return .commandFailed
            }
            Task { @MainActor in box.onNext?() }
            return .success
        }

        let previous = center.previousTrackCommand.addTarget { _ in
            KazumiLogBuffer.player("遥控：收到上一集")
            guard box.onPrevious != nil else {
                KazumiLogBuffer.player("遥控：上一集没有回调（播放页没接上）")
                return .commandFailed
            }
            Task { @MainActor in box.onPrevious?() }
            return .success
        }

        let seek = center.changePlaybackPositionCommand.addTarget { event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent,
                  box.onSeek != nil
            else { return .commandFailed }
            let target = event.positionTime
            Task { @MainActor in box.onSeek?(target) }
            return .success
        }
        return [
            (center.playCommand, play),
            (center.pauseCommand, pause),
            (center.togglePlayPauseCommand, toggle),
            (center.nextTrackCommand, next),
            (center.previousTrackCommand, previous),
            (center.changePlaybackPositionCommand, seek),
        ]
    }

    // MARK: - 更新

    func update(
        title: String,
        episode: Int,
        episodeTitle: String?,
        artworkURL: String?,
        duration: Double,
        elapsed: Double,
        isPlaying: Bool,
        rate: Double = 1,
        episodeCount: Int = 0
    ) {
        configureRemoteCommands()

        let artist = episodeTitle.map { String(localized: "第 \(String(describing: episode)) 集 · \(String(describing: $0))") } ?? String(localized: "第 \(String(describing: episode)) 集")
        let next = Info(
            title: title,
            artist: artist,
            albumTitle: "",
            artworkURL: artworkURL ?? "",
            duration: max(duration, 0),
            episode: episode,
            episodeCount: max(episodeCount, 0)
        )

        let isNewItem = info != next
        info = next

        let nextEnabled: Bool? = episodeCount > 0 ? episode < episodeCount : nil
        let previousEnabled: Bool? = episodeCount > 0 ? episode > 1 : nil
        if publishingPath == .legacy {
            setLegacyCommandAvailability(next: nextEnabled, previous: previousEnabled)
        } else {
            modernPublisher?.setCommandAvailability(next: nextEnabled, previous: previousEnabled)
        }
        let effectiveRate = isPlaying ? max(rate, 0) : 0
        lastRate = effectiveRate
        lastElapsed = elapsed
        commands.isPlaying = isPlaying

        if isNewItem {
            publish(next, elapsed: elapsed, isPlaying: isPlaying, rate: effectiveRate, full: true)
            loadArtwork(for: next)
        } else {
            publish(next, elapsed: elapsed, isPlaying: isPlaying, rate: effectiveRate, full: false)
        }
    }

    func clear() {
        PlaybackLifecycleDiagnostics.log(
            "NowPlayingCenter.clear",
            details: "cardClear=invoked writes=\(writeCount) skips=\(skipCount)"
        )
        info = nil
        lastRate = 0
        lastElapsed = 0
        lastState = .stopped
        switchPublishingPath(to: .idle)
        modernRetryNotBefore = nil
        modernFailureCount = 0
        if writeCount > 0 || skipCount > 0 { logSyncSummary() }
        writeCount = 0
        skipCount = 0
        lastSyncSnapshot = nil
        commands.onPlay = nil
        commands.onPause = nil
        commands.onNext = nil
        commands.onPrevious = nil
        commands.onSeek = nil
        commands.isPlaying = false
    }

    // MARK: - iOS 27+ 的新接口

    @available(iOS 27.0, *)
    private func makeModernPublisher() -> (any NowPlayingModernPublishing)? {
        #if canImport(NowPlaying)
        let box = commands
        let publisher = NowPlayingSessionPublisher { next, previous in
            Self.makeModernCommands(box, next: next, previous: previous)
        }
        publisher.onFailure = { [weak self, weak publisher] in
            DispatchQueue.main.async { [weak self, weak publisher] in
                guard let self, let publisher, self.modernPublisher === publisher else { return }
                self.fallBackToLegacyPublisher()
            }
        }
        publisher.onActive = { [weak self, weak publisher] in
            guard let self, let publisher, self.modernPublisher === publisher else { return }
            self.modernFailureCount = 0
            self.modernRetryNotBefore = nil
        }
        return publisher
        #else
        return nil
        #endif
    }

    private func fallBackToLegacyPublisher() {
        guard publishingPath == .modern else { return }
        modernFailureCount += 1
        if modernFailureCount >= Self.modernMaxFailures {
            modernRetryNotBefore = .distantFuture
        } else {
            modernRetryNotBefore = Date().addingTimeInterval(
                Self.modernRetryDelay * Double(modernFailureCount)
            )
        }
        guard let info else {
            switchPublishingPath(to: .idle)
            return
        }
        switchPublishingPath(to: .legacy)
        KazumiLogBuffer.player("正在播放（iOS 27）：新接口不可用，退回旧接口发卡片")
        lastSyncSnapshot = nil
        publish(info, elapsed: lastElapsed, isPlaying: lastRate > 0, rate: lastRate, full: true)
    }

    #if canImport(NowPlaying)
    @available(iOS 27.0, *)
    private nonisolated static func makeModernCommands(
        _ box: CommandBox,
        next: Bool,
        previous: Bool
    ) -> [MediaCommand] {
        [
            .play {
                guard box.onPlay != nil else { throw MediaSessionError.invalidState }
                Task { @MainActor in box.onPlay?() }
            },
            .pause {
                guard box.onPause != nil else { throw MediaSessionError.invalidState }
                Task { @MainActor in box.onPause?() }
            },
            .togglePlayPause {
                guard box.onPlay != nil || box.onPause != nil else {
                    throw MediaSessionError.invalidState
                }
                Task { @MainActor in
                    if box.isPlaying { box.onPause?() } else { box.onPlay?() }
                }
            },
            .next {
                KazumiLogBuffer.player("遥控（iOS 27）：收到下一集")
                guard box.onNext != nil else {
                    KazumiLogBuffer.player("遥控（iOS 27）：下一集没有回调（播放页没接上）")
                    throw MediaSessionError.invalidState
                }
                Task { @MainActor in box.onNext?() }
            }.enabled(next),
            .previous {
                KazumiLogBuffer.player("遥控（iOS 27）：收到上一集")
                guard box.onPrevious != nil else {
                    KazumiLogBuffer.player("遥控（iOS 27）：上一集没有回调（播放页没接上）")
                    throw MediaSessionError.invalidState
                }
                Task { @MainActor in box.onPrevious?() }
            }.enabled(previous),
            .seekToPosition { position in
                guard box.onSeek != nil else { throw MediaSessionError.invalidState }
                Task { @MainActor in box.onSeek?(position) }
            },
        ]
    }
    #endif

    // MARK: - 内部

    private func publish(_ info: Info, elapsed: Double, isPlaying: Bool, rate: Double, full: Bool) {
        let now = CACurrentMediaTime()
        let snapshot = SyncSnapshot(
            title: info.title,
            artist: info.artist,
            duration: info.duration,
            elapsedTime: elapsed,
            effectiveRate: rate,
            isPlaying: isPlaying,
            artworkKey: artworkCache[info.artworkURL] != nil ? info.artworkURL : "",
            timestamp: now
        )

        guard let last = lastSyncSnapshot else {
            lastSyncSnapshot = snapshot
            recordWrite()
            write(info, elapsed: elapsed, isPlaying: isPlaying, rate: rate, full: full)
            return
        }

        if last.title != snapshot.title
            || last.artist != snapshot.artist
            || last.artworkKey != snapshot.artworkKey
            || last.isPlaying != snapshot.isPlaying
            || last.effectiveRate != snapshot.effectiveRate
            || abs(last.duration - snapshot.duration) > 0.5
        {
            lastSyncSnapshot = snapshot
            recordWrite()
            write(info, elapsed: elapsed, isPlaying: isPlaying, rate: rate, full: full)
            return
        }

        let expectedElapsed = last.elapsedTime + (now - last.timestamp) * last.effectiveRate
        guard abs(elapsed - expectedElapsed) >= 1.5 else {
            skipCount += 1
            if skipCount.isMultiple(of: 8) { logSyncSummary() }
            return
        }

        lastSyncSnapshot = snapshot
        recordWrite()
        write(info, elapsed: elapsed, isPlaying: isPlaying, rate: rate, full: full)
    }

    private func recordWrite() {
        writeCount += 1
    }

    private func logSyncSummary() {
        KazumiLogBuffer.shared.append(
            String(localized: "正在播放：已写入 \(String(describing: writeCount)) 次，跳过 \(String(describing: skipCount)) 次轮询"),
            category: .player
        )
    }

    private func write(_ info: Info, elapsed: Double, isPlaying: Bool, rate: Double, full: Bool) {
        #if canImport(NowPlaying)
        if #available(iOS 27.0, *), canTryModern() {
            switchPublishingPath(to: .modern)
            if let publisher = modernPublisher {
                publisher.publish(
                    NowPlayingPublishPayload(
                        artworkID: info.artworkURL,
                        contentID: "\(info.title)#\(info.episode)",
                        title: info.title,
                        subtitle: info.artist,
                        duration: info.duration,
                        elapsed: elapsed,
                        isPlaying: isPlaying,
                        rate: rate,
                        artworkData: artworkDataCache[info.artworkURL],
                        nextEnabled: info.episodeCount > 0 ? info.episode < info.episodeCount : nil,
                        previousEnabled: info.episodeCount > 0 ? info.episode > 1 : nil,
                        rebuildContent: full
                    )
                )
                return
            }
        }
        #endif
        switchPublishingPath(to: .legacy)
        PlayerAudioSession.declareRemoteControlEventsIfNeeded()

        var dictionary = full ? [String: Any]() : (MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:])

        dictionary[MPMediaItemPropertyTitle] = info.title
        dictionary[MPMediaItemPropertyArtist] = info.artist
        if !info.albumTitle.isEmpty {
            dictionary[MPMediaItemPropertyAlbumTitle] = info.albumTitle
        } else {
            dictionary.removeValue(forKey: MPMediaItemPropertyAlbumTitle)
        }
        dictionary[MPMediaItemPropertyPlaybackDuration] = info.duration
        dictionary[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        dictionary[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? rate : 0.0
        if full {
            dictionary[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
            dictionary[MPMediaItemPropertyAlbumTrackNumber] = info.episode
            if info.episodeCount > 0 {
                dictionary[MPNowPlayingInfoPropertyPlaybackQueueIndex] = max(0, info.episode - 1)
                dictionary[MPNowPlayingInfoPropertyPlaybackQueueCount] = info.episodeCount
            } else {
                dictionary.removeValue(forKey: MPNowPlayingInfoPropertyPlaybackQueueIndex)
                dictionary.removeValue(forKey: MPNowPlayingInfoPropertyPlaybackQueueCount)
            }
        }

        if let artwork = artworkCache[info.artworkURL] {
            dictionary[MPMediaItemPropertyArtwork] = artwork
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = dictionary
        let state: MPNowPlayingPlaybackState = isPlaying ? .playing : .paused
        if state != lastState {
            MPNowPlayingInfoCenter.default().playbackState = state
            lastState = state
        }
    }

    private func loadArtwork(for info: Info) {
        let url = info.artworkURL
        guard !url.isEmpty else { return }

        let needsLegacyArtwork = artworkCache[url] == nil
        var needsModernArtwork = false
        #if canImport(NowPlaying)
        if #available(iOS 27.0, *) {
            needsModernArtwork = artworkDataCache[url] == nil
        }
        #endif
        guard needsLegacyArtwork || needsModernArtwork else { return }

        Task { [weak self] in
            let loader = KazumiImageLoader.shared
            _ = await loader.load(url, pixelSize: 900)
            guard let image = loader.cachedImage(for: url, pixelSize: 900) else { return }
            var encodedData: Data?
            #if canImport(NowPlaying)
            if #available(iOS 27.0, *) {
                encodedData = await Self.encodeArtworkData(image)
            }
            #endif
            let encoded = encodedData
            await MainActor.run {
                guard let self else { return }
                let artwork = Self.makeArtwork(image: image)
                self.artworkCache[url] = artwork
                if let encoded {
                    self.artworkDataCache[url] = encoded
                } else if #available(iOS 27.0, *) {
                    KazumiLogBuffer.player("正在播放（iOS 27）：封面编码失败，保留无封面卡片")
                }
                self.rememberArtwork(url)
                guard let current = self.info, current.artworkURL == url else { return }
                self.publish(
                    current,
                    elapsed: self.lastElapsed,
                    isPlaying: self.lastRate > 0,
                    rate: self.lastRate,
                    full: true
                )
            }
        }
    }

    private func canTryModern() -> Bool {
        guard let notBefore = modernRetryNotBefore else { return true }
        guard Date() >= notBefore else { return false }
        modernRetryNotBefore = nil
        return true
    }

    private func rememberArtwork(_ url: String) {
        artworkRecency.removeAll { $0 == url }
        artworkRecency.append(url)
        while artworkRecency.count > Self.artworkCacheLimit {
            guard let index = artworkRecency.firstIndex(where: { $0 != info?.artworkURL }) else { break }
            let evicted = artworkRecency.remove(at: index)
            artworkCache.removeValue(forKey: evicted)
            artworkDataCache.removeValue(forKey: evicted)
        }
    }

    #if canImport(NowPlaying)
    @available(iOS 27.0, *)
    private nonisolated static func encodeArtworkData(_ image: UIImage) async -> Data? {
        let box = ArtworkImageBox(image)
        return box.image.jpegData(compressionQuality: 0.92)
    }
    #endif

    private final class ArtworkImageBox: @unchecked Sendable {
        let image: UIImage
        init(_ image: UIImage) { self.image = image }
    }

    private nonisolated static func makeArtwork(image: UIImage) -> MPMediaItemArtwork {
        let box = ArtworkImageBox(image)
        return MPMediaItemArtwork(boundsSize: box.image.size) { _ in box.image }
    }
}
