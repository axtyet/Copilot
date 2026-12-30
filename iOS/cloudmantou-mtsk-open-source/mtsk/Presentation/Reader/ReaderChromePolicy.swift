import SwiftUI

/// 在线文字、本地文字与漫画阅读器共用的 chrome（顶栏 / 底栏）显隐策略。
/// 各阅读器只维护自己的「菜单是否可见」状态；动画曲线、滑出位移与无障碍 / 命中行为统一在这里。
enum ReaderChromePolicy {
    /// 菜单 / 工具栏与卡片面板共用的显隐动效（跟随减弱动态效果）。
    static func animation(reduceMotion: Bool) -> Animation {
        AppMotion.panel(reduceMotion: reduceMotion)
    }
}

extension View {
    /// 阅读器顶 / 底栏随菜单显隐整体滑出滑入：隐藏时沿 `hiddenOffset` 移出并淡出，
    /// 同时停止命中与朗读；减弱动态效果时只淡入淡出，不做位移。
    func readerChromeBarVisibility(
        _ visible: Bool,
        hiddenOffset: CGFloat,
        reduceMotion: Bool,
        animation: Animation
    ) -> some View {
        self
            .offset(y: visible || reduceMotion ? 0 : hiddenOffset)
            .opacity(visible ? 1 : 0)
            .animation(animation, value: visible)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
    }
}
