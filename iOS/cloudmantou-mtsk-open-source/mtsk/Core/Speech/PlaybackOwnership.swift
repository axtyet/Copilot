//
//  PlaybackOwnership.swift
//  mtsk
//
//  朗读、有声书、视频共用同一个 App 音频会话，系统不会让它们互相打断：
//  不协调就会两路同时出声。谁开始出声谁就登记为当前播放方，其它播放方收到通知后暂停；
//  锁屏/耳机按键也只交给当前播放方。
//

import AVFoundation
import Foundation
import MediaPlayer

@MainActor
final class PlaybackOwnership {
    enum Kind: String, Hashable, Sendable {
        case readAloud
        case audioBook
        case video
    }

    struct Claim: Hashable, Sendable {
        let kind: Kind
        let id: UUID
    }

    static let shared = PlaybackOwnership()
    /// userInfo["claim"] 是新的 `Claim`；收到的播放方若不是它就暂停。
    static let didChangeNotification = Notification.Name("mtsk.playbackOwnership.didChange")

    private(set) var current: Claim?
    var onOwnerChange: ((Claim?) -> Void)?
    private let notificationCenter: NotificationCenter
    private var remoteHandlers: [Claim: (AudioPlaybackRemoteCommand) -> Void] = [:]
    private var readAloudRemoteClaim: Claim?
    private var installedSystemCommands = false
    private var carPlayInterfaces: Set<ObjectIdentifier> = []

    var isCarPlayConnected: Bool { !carPlayInterfaces.isEmpty }

    func setCarPlayConnected(_ connected: Bool, interface: AnyObject) {
        let id = ObjectIdentifier(interface)
        if connected {
            carPlayInterfaces.insert(id)
        } else {
            carPlayInterfaces.remove(id)
        }
    }

    init(notificationCenter: NotificationCenter = .default) {
        self.notificationCenter = notificationCenter
    }

    /// 开始出声时调用；同一个播放方重复登记不再广播。
    func claim(_ claim: Claim) {
        guard current != claim else { return }
        current = claim
        onOwnerChange?(claim)
        notificationCenter.post(name: Self.didChangeNotification, object: self, userInfo: ["claim": claim])
    }

    /// 播放方退出时调用。只有它仍是当前播放方时才清空，返回是否清空了。
    @discardableResult
    func release(_ claim: Claim) -> Bool {
        guard current == claim else { return false }
        current = nil
        onOwnerChange?(nil)
        return true
    }

    /// 锁屏/耳机按键：没有人在登记时都可接；有人登记时只交给它这一类。
    func acceptsRemoteCommands(for kind: Kind) -> Bool {
        current == nil || current?.kind == kind
    }

    func registerRemoteCommands(for claim: Claim, handler: @escaping (AudioPlaybackRemoteCommand) -> Void) {
        remoteHandlers[claim] = handler
        if claim.kind == .readAloud { readAloudRemoteClaim = claim }
        if self === Self.shared { installSystemCommandsIfNeeded() }
    }

    func removeRemoteCommands(for claim: Claim) {
        remoteHandlers.removeValue(forKey: claim)
        if readAloudRemoteClaim == claim { readAloudRemoteClaim = nil }
    }

    @discardableResult
    func dispatchRemoteCommand(_ command: AudioPlaybackRemoteCommand) -> Bool {
        // A paused or preparing read-aloud session can receive Play before acquiring audio.
        guard let claim = current ?? readAloudRemoteClaim, let handle = remoteHandlers[claim] else {
            return false
        }
        handle(command)
        return true
    }

    private func installSystemCommandsIfNeeded() {
        guard !installedSystemCommands else { return }
        installedSystemCommands = true
        let center = MPRemoteCommandCenter.shared()
        bind(center.playCommand, to: .play)
        bind(center.pauseCommand, to: .pause)
        bind(center.togglePlayPauseCommand, to: .togglePlayPause)
        bind(center.nextTrackCommand, to: .next)
        bind(center.previousTrackCommand, to: .previous)
        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else {
                return .commandFailed
            }
            DispatchQueue.main.async { [weak self] in self?.dispatchRemoteCommand(.seek(position)) }
            return .success
        }
    }

    private func bind(_ remote: MPRemoteCommand, to command: AudioPlaybackRemoteCommand) {
        remote.isEnabled = true
        remote.addTarget { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.dispatchRemoteCommand(command) }
            return .success
        }
    }

    /// 观察「别的播放方开始出声」。`handler` 在主线程执行。
    func observeOtherClaims(excluding claim: @escaping @MainActor () -> Claim?, handler: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        notificationCenter.addObserver(forName: Self.didChangeNotification, object: self, queue: .main) { notification in
            let incoming = notification.userInfo?["claim"] as? Claim
            MainActor.assumeIsolated {
                guard let incoming, incoming != claim() else { return }
                handler()
            }
        }
    }

    /// 有声书/视频退出时：自己仍是当前播放方才交还音频，让其它 App 的音乐可以恢复。
    /// 朗读若在出声，它已登记为当前播放方，这里不会把它的会话关掉。
    func releaseAndDeactivateSession(_ claim: Claim) {
        release(claim)
        guard current == nil else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
