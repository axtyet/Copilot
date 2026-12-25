//
//  PlayerControlMasks.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：控制层上下两条渐变遮罩。
//  渐变停靠点、高度与不拦截触摸的行为一行未改。
//

import SwiftUI

struct PlayerTopControlMask: View {
    var fadeHeight: CGFloat

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: .black.opacity(0.8), location: 0),
                .init(color: .black.opacity(0.4), location: 0.5),
                .init(color: .clear, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: fadeHeight)
        .allowsHitTesting(false)
    }
}

struct PlayerBottomControlMask: View {
    var fadeHeight: CGFloat

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black.opacity(0.4), location: 0.5),
                .init(color: .black.opacity(0.8), location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: fadeHeight)
        .allowsHitTesting(false)
    }
}
