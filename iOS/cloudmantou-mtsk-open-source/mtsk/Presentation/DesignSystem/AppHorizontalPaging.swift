//
//  AppHorizontalPaging.swift
//  mtsk
//
//  横向分页滚动的公共兼容层：发现页与推荐页 hero 共用。
//  新 API 可用性分支集中在此，低版本保留自由滑动与相同状态反馈。
//

import SwiftUI

/// 每页相对滚动容器左缘的横向偏移（页下标 → minX），用于同步当前页指示器。
struct HorizontalPageOffsetKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

/// iOS 17 起按页吸附；更早的系统自由滑动。
struct HorizontalPagingIfAvailable: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.scrollTargetBehavior(.paging)
        } else {
            content
        }
    }
}
