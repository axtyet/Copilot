import Foundation

enum DYAutoPiP {
    static let storageKey = "douyin_auto_pip_v1"

    static func enabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: storageKey)
    }

    static func shortVideoWantsAutomaticPiP(preference: Bool, cleanScreen _: Bool, isActive: Bool) -> Bool {
        isActive && preference
    }

    /// System PiP controls the AVPlayer audio track, including pause/resume.
    /// 离开 App 那一刻要求声音在 AVPlayer 上（见 bindsNativeAudio：自动画中画平时仍可交给引擎变速）。
    static func requiresNativeAudio(preference: Bool, cleanScreen: Bool) -> Bool {
        cleanScreen || preference
    }

    /// 绑定播放器时是否全程锁原生声音（不允许变速交给独立引擎）。
    /// 只有清屏模式全程锁；自动画中画只在离开 App 时把声音交回原生
    /// 前台长按加速照样不断声。
    static func bindsNativeAudio(preference: Bool, cleanScreen: Bool) -> Bool {
        cleanScreen
    }

    static func keepsPiPController(enabled: Bool, active: Bool, starting: Bool) -> Bool {
        enabled || active || starting
    }

    /// 播完后小窗怎么走：跟正常刷视频同一个「自动连播」设置。
    /// - 自动连播关：本条从头循环（小窗开不开都一样）。
    /// - 自动连播开 + 小窗开着：同一个播放器换片放下一条（DYPiPChain，跳过直播间 / 图文），
    ///   不切列表——列表每条一个播放器，小窗跟不过去（换内容源黑屏、换挂播放器卡帧，B256 真机复测）。
    /// - 自动连播开、小窗没开：照常切列表下一条。
    static func chainsInPiP(autoNext: Bool, pictureInPictureWindowOpen: Bool) -> Bool {
        autoNext && pictureInPictureWindowOpen
    }
}
