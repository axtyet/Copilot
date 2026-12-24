import SwiftUI
#if canImport(UIKit)
import UIKit

extension View {
    /// ScrollView 的下拉刷新。iOS 16 起就是 `.refreshable`；iOS 15 的 SwiftUI ScrollView 会静默忽略
    /// `.refreshable`（只有 List 支持），这里改为给底层 UIScrollView 装一个 UIRefreshControl。
    /// 只用在 ScrollView 本身上（List 在 iOS 15 直接用 `.refreshable` 即可）。
    @ViewBuilder
    func scrollViewRefreshable(_ action: @escaping @Sendable () async -> Void) -> some View {
        if #available(iOS 16.0, *) {
            refreshable(action: action)
        } else {
            background(LegacyScrollRefreshProbe(action: action))
        }
    }
}

/// 挂在 ScrollView 的 background 上：与 ScrollView 同框，向上逐层找出同框的 UIScrollView。
/// 不读 `\.refresh` 环境——ScrollView 内容里拿不到它。
private struct LegacyScrollRefreshProbe: UIViewRepresentable {
    let action: @Sendable () async -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.action = action
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.action = action
        view.scheduleInstall()
    }

    final class ProbeView: UIView {
        var action: (@Sendable () async -> Void)?
        private weak var installedOn: UIScrollView?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            scheduleInstall()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if installedOn == nil { scheduleInstall() }
        }

        /// 布局完成后才能比对位置，所以推迟一轮。
        func scheduleInstall() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, let action = self.action else { return }
                if let scroll = self.installedOn ?? self.matchingScrollView(in: window) {
                    self.installedOn = scroll
                    Self.install(action, on: scroll)
                }
            }
        }

        /// 从自己往上，每层在子树里找与自己同框的 UIScrollView，找到最近的一个即止。
        private func matchingScrollView(in window: UIWindow) -> UIScrollView? {
            let target = convert(bounds, to: window)
            guard target.width > 1, target.height > 1 else { return nil }
            var ancestor = superview
            var visited = 0
            while let root = ancestor, visited < 2_000 {
                var queue: [UIView] = [root]
                var index = 0
                while index < queue.count, visited < 2_000 {
                    let view = queue[index]
                    index += 1
                    visited += 1
                    if let scroll = view as? UIScrollView,
                       Self.sameFrame(scroll.convert(CGRect(origin: scroll.bounds.origin, size: scroll.bounds.size), to: window), target) {
                        return scroll
                    }
                    queue.append(contentsOf: view.subviews)
                }
                ancestor = root.superview
            }
            return nil
        }

        /// 左右边一致，且在竖直方向上包住探针。UIScrollView 会延伸到安全区里（例如底部小横条下），
        /// 而 SwiftUI 的布局框不含安全区，所以上下各留一段安全区大小的余量。
        private static func sameFrame(_ scroll: CGRect, _ probe: CGRect) -> Bool {
            let margin: CGFloat = 120
            return abs(scroll.minX - probe.minX) <= 2 && abs(scroll.width - probe.width) <= 2
                && scroll.minY <= probe.minY + 2 && scroll.minY >= probe.minY - margin
                && scroll.maxY >= probe.maxY - 2 && scroll.maxY <= probe.maxY + margin
        }

        private static func install(_ action: @escaping @Sendable () async -> Void, on scroll: UIScrollView) {
            if let control = scroll.refreshControl as? ActionRefreshControl {
                control.action = action
                return
            }
            // 别人装的刷新控件不动。
            guard scroll.refreshControl == nil else { return }
            let control = ActionRefreshControl()
            control.action = action
            scroll.alwaysBounceVertical = true
            scroll.refreshControl = control
        }
    }

    /// 自己持有动作并作为自己的 target：UIControl 不强引用 target，挂在探针上会随视图回收而失效。
    final class ActionRefreshControl: UIRefreshControl {
        var action: (@Sendable () async -> Void)?
        private var task: Task<Void, Never>?

        override init() {
            super.init()
            addTarget(self, action: #selector(handleValueChanged), for: .valueChanged)
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            addTarget(self, action: #selector(handleValueChanged), for: .valueChanged)
        }

        @objc private func handleValueChanged() {
            guard task == nil else { return }
            guard let action else {
                endRefreshing()
                return
            }
            task = Task { @MainActor [weak self] in
                await action()
                self?.endRefreshing()
                self?.task = nil
            }
        }
    }
}
#endif
