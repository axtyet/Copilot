import Foundation

/// 定时关闭：到点或再看完几集后暂停。全局一份，换集、换剧、转屏都不丢；不跨 App 重启
@MainActor @Observable
final class HGSleepTimer {
    static let shared = HGSleepTimer()

    static let minuteOptions = [15, 30, 60, 90]
    static let episodeOptions = [1, 2, 3, 5]

    enum Mode: Equatable { case off, minutes(Int), episodes(Int) }

    private(set) var mode = Mode.off
    private(set) var minutesLeft = 0
    private(set) var episodesLeft = 0
    /// 每触发一次加 1，播放页据此弹提示
    private(set) var firedCount = 0

    private var task: Task<Void, Never>?
    private let sessions = NSHashTable<HGPlaybackSession>.weakObjects()

    var active: Bool { mode != .off }
    var title: String {
        switch mode {
        case .off: "定时关闭"
        case .minutes: "剩 \(minutesLeft) 分"
        case .episodes: episodesLeft == 1 ? "本集后停" : "剩 \(episodesLeft) 集"
        }
    }
    static func episodeTitle(_ n: Int) -> String { n == 1 ? "本集" : "\(n) 集" }

    func register(_ s: HGPlaybackSession) { sessions.add(s) }

    func set(_ new: Mode) {
        task?.cancel(); task = nil
        mode = new
        HGTrace.log("sleep 设置 \(new)")
        switch new {
        case .off: break
        case .episodes(let n): episodesLeft = n
        case .minutes(let m):
            var seconds = Double(m * 60)
            #if DEBUG
            if let s = ProcessInfo.processInfo.environment["HG_SLEEP_SECONDS"].flatMap(Double.init) { seconds = s }
            #endif
            let end = ContinuousClock.now + .seconds(seconds)
            minutesLeft = m
            task = Task { [weak self] in
                while !Task.isCancelled {
                    let left = ContinuousClock.now.duration(to: end) / .seconds(1)
                    if left <= 0 { self?.expire(); return }
                    let mins = Int((left / 60).rounded(.up))
                    if self?.minutesLeft != mins { self?.minutesLeft = mins }
                    try? await Task.sleep(for: .seconds(min(1, left)))
                }
            }
        }
    }

    /// 一集自然放完时调；返回 true = 该停了，别接着放下一集
    func episodeEnded() -> Bool {
        guard case .episodes = mode else { return false }
        episodesLeft -= 1
        guard episodesLeft <= 0 else { return false }
        finish()
        return true
    }

    private func expire() {
        // 本来就停着：安静地关掉，不打扰
        let playing = sessions.allObjects.filter(\.soundingOrLoading)
        HGShelfPreview.shared.pauseForSettings()
        guard !playing.isEmpty else { mode = .off; task = nil; return }
        playing.forEach { $0.holdForSleep() }
        finish()
    }

    private func finish() {
        task?.cancel(); task = nil
        mode = .off
        firedCount += 1
        HGTrace.log("sleep 触发，暂停")
    }
}
