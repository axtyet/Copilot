//
//  WindowSafeAreaObserver.swift
//  mtsk
//
//  读取「自己所在窗口」的真实安全区，并在旋转 / 外接屏 / 分屏 / iPad 多窗口重排时回写。
//

#if canImport(UIKit)
import SwiftUI
import UIKit

/// 一次本窗口安全区采样。
///
/// 采样带窗口身份与时刻，策略靠它区分三种 0：
/// - 还没有本窗口的有效采样（没挂窗 / 尺寸为 0，探针根本不上报）；
/// - 旋转过渡的临时 0（值刚变、还没稳定）；
/// - 已稳定的本窗口真实 0（外接屏 / 分屏确实没有刘海）。
///
/// `top` 是**竖屏有效值**：隐藏状态栏把窗口 top 打成 0 时，已由
/// `ScreenCutoutTopInsetCache` 补回本屏幕的物理刘海高度（横屏保持窗口原值）。
struct WindowSafeAreaSample: Equatable {
    /// 采样来自哪个窗口；切换窗口（外接屏、iPad 多窗口重排）要靠它重置旧窗口记忆。
    let windowID: ObjectIdentifier?
    let top: CGFloat
    /// 视图已挂到窗口上。
    let isAttached: Bool
    /// 视图有有效尺寸（宽高都大于 0）。
    let hasValidBounds: Bool
    /// 采样时刻（秒，`ProcessInfo.systemUptime`）。
    let timestamp: TimeInterval
}

/// 屏幕「物理顶部刘海 / 灵动岛」高度的进程级缓存。
///
/// 视频页用 `.statusBarHidden(true)` 隐藏状态栏后，iOS 会把窗口安全区 top 报成 0
/// （iPhone 11 / iOS 27.3.1 真机诊断实测：稳态 top=0，只在状态栏短暂显现时报 48），
/// 但刘海仍然占着 48pt。这个 0 不能当作「没有刘海」，否则顶部留白归 0、标题压状态栏。
///
/// 缓存以屏幕对象弱引用为身份：屏幕对象释放后条目自动失效，外接屏断开重连
/// 即使复用同一地址也不会误用旧值。只在主线程读写（探针、根视图、SwiftUI body 都在主线程）。
enum ScreenCutoutTopInsetCache {
    /// 达到这个高度才算物理刘海 / 灵动岛：状态栏本身只有 20（无刘海 iPhone）或 24（iPad）。
    static let cutoutThreshold: CGFloat = 44

    private final class Entry {
        weak var screen: AnyObject?
        var top: CGFloat

        init(screen: AnyObject, top: CGFloat) {
            self.screen = screen
            self.top = top
        }
    }

    private static var cutoutByScreen: [ObjectIdentifier: Entry] = [:]

    /// 只记不下调：窗口 top 达到刘海高度才写入（状态栏短暂显现时的瞬时 48 也算数）。
    /// 按屏幕对象身份校验，旧对象释放后的地址复用不会命中旧条目。
    static func recordIfCutout(screen: AnyObject, windowTop: CGFloat) {
        guard windowTop >= cutoutThreshold else { return }
        pruneReleasedScreens()
        let key = ObjectIdentifier(screen)
        if let existing = cutoutByScreen[key], existing.screen === screen {
            existing.top = max(existing.top, windowTop)
        } else {
            cutoutByScreen[key] = Entry(screen: screen, top: windowTop)
        }
    }

    /// 只在竖屏记录物理刘海高度：横屏样本不写入，避免横屏顶部安全区污染竖屏缓存。
    static func recordIfPortraitCutout(screen: AnyObject, windowTop: CGFloat, isPortraitWindow: Bool) {
        guard isPortraitWindow else { return }
        recordIfCutout(screen: screen, windowTop: windowTop)
    }

    static func cutoutTop(for screen: AnyObject) -> CGFloat {
        pruneReleasedScreens()
        let key = ObjectIdentifier(screen)
        guard let entry = cutoutByScreen[key], entry.screen === screen else {
            cutoutByScreen.removeValue(forKey: key)
            return 0
        }
        return entry.top
    }

    /// 竖屏有效顶部安全区：窗口报 0 时补回本屏幕的物理刘海高度；横屏不补（顶部让给左右刘海）。
    static func effectiveTop(windowTop: CGFloat, screen: AnyObject, isPortraitWindow: Bool) -> CGFloat {
        guard isPortraitWindow else { return windowTop }
        return max(windowTop, cutoutTop(for: screen))
    }

    /// 根视图在状态栏可见时同步当前 key window 的竖屏 top，把物理刘海高度尽早记下来。
    static func syncFromKeyWindow() {
        guard let window = keyWindow(), window.bounds.height >= window.bounds.width else { return }
        recordIfCutout(screen: window.screen, windowTop: window.safeAreaInsets.top)
    }

    /// 当前屏幕的刘海高度（视频页 `windowTopInset` 初值用，避免首帧 0 留白）。
    static func keyScreenCutoutTop() -> CGFloat {
        guard let window = keyWindow() else { return 0 }
        return cutoutTop(for: window.screen)
    }

    /// 测试用：清空进程级缓存。
    static func reset() {
        cutoutByScreen.removeAll()
    }

    private static func pruneReleasedScreens() {
        cutoutByScreen = cutoutByScreen.filter { $0.value.screen != nil }
    }

    private static func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive })
            ?? scenes.first(where: { $0.activationState == .foregroundInactive })
            ?? scenes.first
        return scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first
    }
}

/// 上报**自己所在窗口**的安全区。
///
/// 为什么不用 `ReaderViewportLayout.currentWindowSafeAreaInsets()`：那是静态全局，取的是
/// 前台 keyWindow——iPad 分屏 / 多窗口下可能取到别的窗口；而且在 SwiftUI body 里直接读它
/// 不会触发重绘。挂在视图上的探针走 `ReaderViewportLayout.windowSafeAreaInsets(in:)`，
/// 口径与阅读页一致，值变化时才回调。
struct WindowSafeAreaObserver: UIViewRepresentable {
    let onChange: (WindowSafeAreaSample) -> Void

    func makeUIView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onChange = onChange
        return view
    }

    func updateUIView(_ uiView: ObserverView, context: Context) {
        uiView.onChange = onChange
        uiView.reportIfNeeded()
    }

    final class ObserverView: UIView {
        var onChange: ((WindowSafeAreaSample) -> Void)?
        private var lastReported: UIEdgeInsets?
        private var lastWindowID: ObjectIdentifier?
        private var confirmationTask: Task<Void, Never>?

        /// 值变化后多久再复核一次。旋转过渡的临时 0 会在此之前被新值覆盖；
        /// 稳定的真实 0 则会等到这次复核，由策略认作真实 0。
        static let confirmationDelay: TimeInterval = 0.6

        deinit { confirmationTask?.cancel() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            reportIfNeeded()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            reportIfNeeded()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            reportIfNeeded()
        }

        override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
            super.traitCollectionDidChange(previousTraitCollection)
            reportIfNeeded()
        }

        /// - Parameter isConfirmation: 复核上报，值没变也报；策略靠两次上报的时间差判断是否已稳定。
        func reportIfNeeded(isConfirmation: Bool = false) {
            guard let window, bounds.width > 0, bounds.height > 0 else { return }
            let rawInsets = ReaderViewportLayout.windowSafeAreaInsets(in: self)
            let windowID = ObjectIdentifier(window)
            let isPortraitWindow = window.bounds.height >= window.bounds.width
            // 只在竖屏用真实窗口 top 记物理刘海高度；探针相对值、横屏样本都不写入缓存。
            ScreenCutoutTopInsetCache.recordIfPortraitCutout(
                screen: window.screen,
                windowTop: window.safeAreaInsets.top,
                isPortraitWindow: isPortraitWindow
            )
            let top = ScreenCutoutTopInsetCache.effectiveTop(
                windowTop: rawInsets.top, screen: window.screen, isPortraitWindow: isPortraitWindow
            )
            let insets = UIEdgeInsets(top: top, left: rawInsets.left, bottom: rawInsets.bottom, right: rawInsets.right)
            // 换窗口即使安全区数值相同也要重新上报：消费方要靠窗口身份重置旧记忆。
            let changed = insets != lastReported || windowID != lastWindowID
            guard changed || isConfirmation else { return }
            if changed {
                lastReported = insets
                lastWindowID = windowID
                scheduleConfirmation()
            }
            let sample = WindowSafeAreaSample(
                windowID: windowID,
                top: top,
                isAttached: true,
                hasValidBounds: true,
                timestamp: ProcessInfo.processInfo.systemUptime
            )
            // 回调可能写 SwiftUI 状态：跳到下一个 run loop，避免在布局过程中改状态。
            DispatchQueue.main.async { [weak self] in
                self?.onChange?(sample)
            }
        }

        private func scheduleConfirmation() {
            confirmationTask?.cancel()
            confirmationTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Self.confirmationDelay * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                self.reportIfNeeded(isConfirmation: true)
            }
        }
    }
}
#endif
