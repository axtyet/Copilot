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
            let insets = ReaderViewportLayout.windowSafeAreaInsets(in: self)
            let windowID = ObjectIdentifier(window)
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
                top: insets.top,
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
