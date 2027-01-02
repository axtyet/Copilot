//
//  FullscreenTransitionPinTests.swift
//  Kazumi
//
//  按钮进出全屏钉住目标尺寸的纯函数：目标 bounds 按屏幕缩放换算成物理
//  drawableSize。VO 重建已由 MoltenVK 原生 resize 取代，不再有重建判断。
//
import Foundation
import Testing
@testable import Runner

@MainActor
struct FullscreenTransitionPinTests {
    @Test func pinsTargetBoundsAtDisplayScale() {
        #expect(MPVHostView.pinnedDrawableSize(
            for: CGSize(width: 1000, height: 500),
            displayScale: 3
        ) == CGSize(width: 3000, height: 1500))
    }

    @Test func fallsBackToUnitScaleWhenDisplayScaleInvalid() {
        #expect(MPVHostView.pinnedDrawableSize(
            for: CGSize(width: 640, height: 360),
            displayScale: 0
        ) == CGSize(width: 640, height: 360))
    }
}
