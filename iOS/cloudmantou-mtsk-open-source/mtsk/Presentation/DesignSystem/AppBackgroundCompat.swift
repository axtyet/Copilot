//
//  AppBackgroundCompat.swift
//  mtsk
//
//  页面 / 列表主题底色的 iOS 16 兼容入口。
//

import SwiftUI

/// iOS 16 主题铺底兼容。
///
/// iOS 16 上，`ignoresSafeArea` 的主题铺底叠在根容器 `GeometryReader` 内，或与 List 的
/// `scrollContentBackground(.hidden)` 叠加，会形成 AttributeGraph 布局依赖环：主线程一直
/// 在渲染 / 布局里打转，约 10 秒后被 watchdog 以 scene-update 超时杀掉（16.0–16.3 设置页、
/// 16.5.1 书架自定义均在真机复现）。统一口径：
/// - iOS 17+：照常铺底；
/// - iOS 16：不叠这一层，底色交给系统或上层页面；
/// - iOS 15：不在该问题范围内，按各调用点修复前的旧行为决定是否铺底。
extension View {
    /// 铺一层忽略安全区的主题底色（页面 / 内容容器）。
    /// - Parameter legacyOnIOS15: iOS 15 是否沿用修复前的铺底（默认铺；纸墨列表页原为不铺）。
    @ViewBuilder
    func appCanvasBackgroundCompat(_ color: Color, legacyOnIOS15: Bool = true) -> some View {
        if #available(iOS 17.0, *) {
            background(color.ignoresSafeArea())
        } else if #available(iOS 16.0, *) {
            self
        } else if legacyOnIOS15 {
            background(color.ignoresSafeArea())
        } else {
            self
        }
    }

    /// List / Form 的主题底色：隐藏系统分组底色，再按 `appCanvasBackgroundCompat` 铺主题底色。
    /// - Parameter legacyOnIOS15: iOS 15 是否沿用修复前的铺底（默认铺；纸墨列表页原为不铺）。
    @ViewBuilder
    func appListCanvasBackgroundCompat(_ color: Color, legacyOnIOS15: Bool = true) -> some View {
        if #available(iOS 16.0, *) {
            scrollContentBackground(.hidden)
                .appCanvasBackgroundCompat(color, legacyOnIOS15: legacyOnIOS15)
        } else {
            appCanvasBackgroundCompat(color, legacyOnIOS15: legacyOnIOS15)
        }
    }
}
