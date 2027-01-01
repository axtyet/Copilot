import AVKit
import UIKit

/// NAS / 影视接口的片在播放页里放：手势、倍速、选集和短剧同一套，地址和进度由这里接到各自那边
@MainActor final class HGExternalPlayback {
    let names: [String]
    var onClose: (() -> Void)?
    private let source: Source
    private enum Source { case nas([HGJellyfinItem]); case vod(HGVodItem, HGVodLine) }
    private var play: HGJellyfinPlay?
    private var reporting = false
    private var line = ""

    private init(names: [String], source: Source) { self.names = names; self.source = source }

    /// list：同一部剧的各集，上下滑换集；电影只有自己
    static func nas(_ item: HGJellyfinItem, in list: [HGJellyfinItem] = [], title: String? = nil, onClose: (() -> Void)? = nil) {
        let all = list.contains { $0.Id == item.Id } ? list : [item]
        let i = all.firstIndex { $0.Id == item.Id } ?? 0
        let e = HGExternalPlayback(names: all.map { x in x.IndexNumber.map { "第 \($0) 集" } ?? x.title }, source: .nas(all))
        e.onClose = onClose
        let s = HGSeries(series_id: "nas:\(item.Id)", series_title: title ?? item.title, cover: HGJellyfin.shared.poster(item)?.absoluteString,
                         episode_count: all.count, description: item.Overview)
        // 看到 95% 以后算看完，从头放
        let at = item.position > 30 && (item.duration == 0 || item.position < item.duration * 0.95) ? item.position : 0
        show(s, vids: all.map { "nas:\($0.Id)" }, index: i, at: at, e)
    }

    static func vod(_ item: HGVodItem, line: HGVodLine, episode: Int) {
        guard line.episodes.indices.contains(episode) else { return }
        let e = HGExternalPlayback(names: line.episodes.map(\.name), source: .vod(item, line))
        var at = 0.0
        if let s = HGVodStore.shared.seen[item.id], s.episode == episode, s.position > 30, s.duration == 0 || s.position < s.duration * 0.95 { at = s.position }
        let s = HGSeries(series_id: "vod:\(item.id)", series_title: item.title, cover: item.cover?.absoluteString,
                         episode_count: line.episodes.count, description: item.blurb)
        show(s, vids: line.episodes.indices.map { "vod:\(item.id):\($0)" }, index: episode, at: at, e)
    }

    private static func show(_ s: HGSeries, vids: [String], index: Int, at: Double, _ e: HGExternalPlayback) {
        HGRootRouter.shared.player = HGPlayerRequest(series: s, episodes: vids.enumerated().map { HGEpisode(vid: $1, number: $0 + 1, locked: nil) },
                                                     index: index, startAt: at, external: e)
    }

    private func lines(_ i: Int) -> [HGVodLine] {
        guard case let .vod(item, first) = source else { return [] }
        return [first] + item.lines.filter { $0.name != first.name && $0.episodes.indices.contains(i) }
    }

    func resolve(_ i: Int, attempt: Int) async throws -> URL {
        switch source {
        case .nas(let list):
            let p = try await HGJellyfin.shared.play(list[i], forceConvert: attempt > 0)
            play = p
            return p.url
        case .vod:
            let l = lines(i)[attempt]
            line = l.name
            return l.episodes[i].url
        }
    }
    /// NAS：原文件放不了，或只换了封装但手机解不了，让 NAS 重转成 H.264 再试一次；影视接口：换一条线路
    func canRetry(_ i: Int, attempt: Int, timedOut: Bool) -> Bool {
        switch source {
        case .nas: attempt == 0 && (play?.direct == true || !timedOut)
        case .vod: attempt + 1 < lines(i).count
        }
    }

    func started(_ i: Int, at: Double) {
        guard case .nas = source, let play else { return }
        reporting = true
        HGJellyfin.shared.report(.start, play, seconds: at, paused: false)
    }
    func progress(_ i: Int, position: Double, duration: Double, paused: Bool) {
        switch source {
        case .nas: if reporting, let play { HGJellyfin.shared.report(.progress, play, seconds: position, paused: paused) }
        case .vod(let item, _): HGVodStore.shared.mark(item, line: line, episode: i, position: position, duration: duration)
        }
    }
    func stopped(_ i: Int, position: Double) {
        guard reporting, let play else { return }
        reporting = false; self.play = nil
        HGJellyfin.shared.report(.stop, play, seconds: position, paused: true)
    }
}

/// 直播台用系统全屏播放器：没有进度可拖，自带画中画、隔空播放。
@MainActor final class HGSourcePlayer: NSObject, AVPlayerViewControllerDelegate {
    static let shared = HGSourcePlayer()

    private var controller: AVPlayerViewController?
    private var statusWatch: NSKeyValueObservation?
    private var endWatch: NSObjectProtocol?
    private var ticker: Task<Void, Never>?
    private var pip = false
    private var onFail: ((String) -> Void)?
    private var onReady: (() -> Void)?

    func live(_ c: HGLiveChannel, onFail: @escaping (String) -> Void) {
        var options: [String: Any] = [:]
        if let ua = c.userAgent { options[AVURLAssetHTTPUserAgentKey] = ua }
        open(AVURLAsset(url: c.url, options: options), title: c.name, onFail: onFail)
        onReady = { HGLiveStore.shared.dead.remove(c.url) }
    }

    private func open(_ asset: AVURLAsset, title: String, onFail: @escaping (String) -> Void) {
        finish(animated: false)
        guard let top = Self.topController() else { onFail("现在打不开播放器"); return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let item = AVPlayerItem(asset: asset)
        let meta = AVMutableMetadataItem()
        meta.identifier = .commonIdentifierTitle; meta.value = title as NSString; meta.extendedLanguageTag = "und"
        item.externalMetadata = [meta]
        let player = AVPlayer(playerItem: item)
        let vc = AVPlayerViewController()
        vc.player = player
        vc.delegate = self
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        controller = vc; self.onFail = onFail
        statusWatch = item.observe(\.status) { [weak self] i, _ in
            Task { @MainActor in
                guard let self, self.controller?.player?.currentItem === i else { return }
                if i.status == .failed { self.fail(i.error) }
                if i.status == .readyToPlay { self.onReady?() }
                #if DEBUG
                if i.status == .readyToPlay, let g = try? await i.asset.loadMediaSelectionGroup(for: .legible) { NSLog("HGSOURCE subtitles=%d", g.options.count) }
                #endif
            }
        }
        endWatch = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.finish(animated: true)
            }
        }
        top.present(vc, animated: true) { player.play() }
        ticker = Task { [weak self, weak vc] in
            var n = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, let vc, self.controller === vc, !Task.isCancelled else { return }
                n += 1
                // 关掉播放器的回调偶尔不来：不在屏上也不在画中画，就当关了
                if n > 2, vc.presentingViewController == nil, !self.pip { self.finish(animated: false); return }
                if n == 25, item.status == .unknown { self.fail(nil); return }
                #if DEBUG
                if n % 3 == 0 { NSLog("HGSOURCE t=%.1f status=%d rate=%.1f size=%@", player.currentTime().seconds, item.status.rawValue, player.rate, NSCoder.string(for: item.presentationSize)) }
                #endif
            }
        }
    }

    private func fail(_ error: Error?) {
        let handler = onFail
        #if DEBUG
        NSLog("HGSOURCE fail %@", String(describing: error))
        #endif
        let code = (error as NSError?)?.code
        let reason: String = error == nil ? "连接超时，这个地址现在没有响应"
            : code == NSURLErrorNotConnectedToInternet ? "手机没有联网"
            : "放不出来：\(error!.localizedDescription)"
        finish(animated: true) { handler?(reason) }
    }

    private func finish(animated: Bool, then: (() -> Void)? = nil) {
        guard let vc = controller else { then?(); return }
        ticker?.cancel(); ticker = nil
        statusWatch = nil
        if let e = endWatch { NotificationCenter.default.removeObserver(e); endWatch = nil }
        vc.player?.pause(); vc.player = nil
        controller = nil; onFail = nil; onReady = nil; pip = false
        if vc.presentingViewController != nil { vc.dismiss(animated: animated) { then?() } } else { then?() }
    }

    private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var top = (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.keyWindow?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    // MARK: AVPlayerViewControllerDelegate

    func playerViewController(_ vc: AVPlayerViewController, willEndFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator) {
        coordinator.animate(alongsideTransition: nil) { [weak self] ctx in
            guard let self, !ctx.isCancelled, !self.pip, self.controller === vc else { return }
            self.finish(animated: false)
        }
    }
    func playerViewControllerWillStartPictureInPicture(_ vc: AVPlayerViewController) { pip = true }
    func playerViewControllerDidStopPictureInPicture(_ vc: AVPlayerViewController) {
        pip = false
        if controller === vc, vc.presentingViewController == nil { finish(animated: false) }
    }
    func playerViewController(_ vc: AVPlayerViewController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) {
        guard controller === vc, vc.presentingViewController == nil, let top = Self.topController() else { done(true); return }
        top.present(vc, animated: true) { done(true) }
    }
}
