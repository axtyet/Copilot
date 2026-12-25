import AVFoundation
import AVKit
import SwiftUI

/// 画中画小窗里的自动连播（B256）。
///
/// 小窗绑定的是开小窗那一刻的播放器和画面层。列表每条视频各用一个播放器，切下一条就换播放器，
/// 小窗跟不过去：换内容源到下一条的画面层是黑屏（非当前条透明、后台不重绘），把画面层换挂别的播放器会卡在上一帧
/// （真机两次复测）。可行做法是 Apple 推荐的：**同一个播放器 replaceCurrentItem 换片**，小窗原样跟着走。
///
/// 所以小窗开着、自动连播开、当前条播完时：列表不动，由这里接管小窗那个播放器，
/// 按列表顺序找下一条能在小窗里播的（跳过直播间、图文、广告），把它的视频装进同一个播放器接着放。
/// 回到 App / 小窗关掉时交回：列表跳到小窗里最后播到的那条，从那个进度接着播。
@MainActor
final class DYPiPChain {
    static let shared = DYPiPChain()

    /// 列表那一侧提供：某条之后的下一条（可能要先加载下一页）。返回 nil = 没有了。
    typealias NextProvider = (_ afterID: String) async -> DYAweme?
    /// 交回时让列表跳到这条（附进度秒数）
    typealias Settle = (_ id: String, _ seconds: Double) -> Void

    /// 正在接管的播放器（小窗里那个）；nil = 没在接管
    private(set) var player: AVPlayer?
    /// 小窗里现在播的是哪条
    private(set) var currentID: String?
    private var next: NextProvider?
    private var settle: Settle?
    private var endObserver: NSObjectProtocol?
    private var rate: Float = 1
    private var loading = false
    /// 跳过的条数上限：一页全是直播 / 图文时别一直往后翻
    static let maxSkips = 12

    var isActive: Bool { player != nil }

    /// 这条能不能在小窗里播：直播间（卡住不会往下走）、图文、没有视频地址的都不行
    nonisolated static func playableInPiP(_ a: DYAweme) -> Bool {
        a.live == nil && a.images.isEmpty && (a.play.flatMap(URL.init(string:)) != nil)
    }

    /// 当前条播完、小窗开着、自动连播开时调用：接管小窗的播放器，放下一条。
    /// 返回 false = 接不了（没有下一条可播），调用方按原来的单条循环处理。
    func takeOver(player p: AVPlayer, finishedID: String, rate: Float,
                  next: @escaping NextProvider, settle: @escaping Settle) {
        if player !== p { detachObserver() }
        player = p
        // 小窗切片不弹播放键（B256）：AVPlayer 默认播到片尾就「暂停」，系统小窗看到暂停就亮出大播放键，
        // 我们随后换片再起播，那一下已经露出来了。改成片尾不暂停，换片全程保持在播
        p.actionAtItemEnd = .none
        if p.rate == 0 { p.rate = max(0.25, rate) }
        currentID = finishedID
        self.next = next
        self.settle = settle
        self.rate = max(0.25, rate)
        DYLiveModel.log("DDPIPCHAIN take over after=\(finishedID.suffix(6))")
        advance()
    }

    /// 放 currentID 之后的下一条可播视频
    private func advance() {
        guard let p = player, let from = currentID, let next, !loading else { return }
        loading = true
        Task { @MainActor in
            defer { loading = false }
            var cursor = from
            var skipped = 0
            while skipped <= Self.maxSkips {
                guard player === p else { return }
                guard let a = await next(cursor) else {
                    DYLiveModel.log("DDPIPCHAIN no more after=\(cursor.suffix(6)) → loop")
                    p.seek(to: .zero) { _ in }; p.rate = rate
                    return
                }
                cursor = a.id
                guard Self.playableInPiP(a), let s = a.play, let remote = URL(string: s) else {
                    skipped += 1
                    DYLiveModel.log("DDPIPCHAIN skip \(a.id.suffix(6)) live=\(a.live != nil) images=\(a.images.count)")
                    continue
                }
                load(a, remote: remote, into: p)
                return
            }
            DYLiveModel.log("DDPIPCHAIN too many skips → loop")
            p.seek(to: .zero) { _ in }; p.rate = rate
        }
    }

    private func load(_ a: DYAweme, remote: URL, into p: AVPlayer) {
        let asset = DYStream.asset(for: a, remote: remote)
        let item = AVPlayerItem(asset: asset)
        detachObserver()
        p.replaceCurrentItem(with: item)
        p.rate = rate
        // 小窗只认 AVPlayer 原生声音：独立音频引擎那边可能把音轨关了，新片子全开
        DDAudioStream.enableAudioTracks(on: item)
        p.isMuted = false
        currentID = a.id
        DYStreamStore.shared.activate(a.id, at: 0)
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                             object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance() }
        }
        p.playImmediately(atRate: rate)
        DYLiveModel.log("DDPIPCHAIN play \(a.id.suffix(6)) dur=\(Int(a.duration))")
    }

    /// 回到 App / 小窗关了：停止接管，列表跳到小窗里最后那条。返回交回时的 (id, 秒)。
    @discardableResult
    func hand(back reason: String) -> (String, Double)? {
        guard let p = player, let id = currentID else { reset(); return nil }
        let t = p.currentTime().seconds
        let settle = self.settle
        DYLiveModel.log("DDPIPCHAIN hand back \(reason) id=\(id.suffix(6)) t=\(String(format: "%.1f", t))")
        reset()
        let pos = t.isFinite ? t : 0
        settle?(id, pos)
        return (id, pos)
    }

    /// 页面问：这个播放器现在是不是被小窗连播借着（借着时页面别去暂停 / 换片 / 归还它）
    func owns(_ p: AVPlayer?) -> Bool { p != nil && player === p }

    private func detachObserver() {
        if let o = endObserver { NotificationCenter.default.removeObserver(o); endObserver = nil }
    }

    private func reset() {
        detachObserver()
        player?.actionAtItemEnd = .pause   // 列表页用的都是普通 AVPlayer，默认就是 .pause
        player = nil
        currentID = nil
        next = nil
        settle = nil
        loading = false
    }
}

extension DYPiPChain {
    /// 列表给播放页的两个回调（经环境传：推荐流 / 关注页这类能「往下翻」的列表才设）
    struct Hooks {
        let next: NextProvider
        let settle: Settle
    }
}

private struct DYPiPChainHooksKey: EnvironmentKey {
    static let defaultValue: DYPiPChain.Hooks? = nil
}

extension EnvironmentValues {
    /// 画中画小窗连播用的「下一条 / 交回」。没设的界面（搜索、作者页、离线等）小窗播完照原来的自动连播 / 循环走
    var dyPiPChain: DYPiPChain.Hooks? {
        get { self[DYPiPChainHooksKey.self] }
        set { self[DYPiPChainHooksKey.self] = newValue }
    }
}
