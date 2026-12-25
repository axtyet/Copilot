import Foundation
import Testing
@testable import Runner

/// 按钮进出全屏钉住目标尺寸单次重建的判断逻辑：点下去立刻按
/// 目标 drawable 重建一次，相同尺寸去重，首帧未到不建。
/// 跟随尺寸多次重建已回滚（LP 2026-12-11 真机验证退出先偏位
/// 再回正、还闪「正在跳转」）。
struct FullscreenTransitionRebuildTests {
    @Test func rebuildsWhenSizeChangedAndHasVideo() {
        // 目标尺寸与上次重建不同：点下去立刻按目标尺寸建一次。
        #expect(MPVHostView.shouldRebuildForPinnedSize(
            drawableSize: CGSize(width: 2000, height: 923),
            committedDrawableSize: CGSize(width: 1548, height: 735),
            hasVideo: true
        ))
    }

    @Test func skipsWhenSizeUnchanged() {
        // 相同尺寸去重：快速连点 / 目标没变不连建。
        let fullscreen = CGSize(width: 2556, height: 1179)
        #expect(!MPVHostView.shouldRebuildForPinnedSize(
            drawableSize: fullscreen,
            committedDrawableSize: fullscreen,
            hasVideo: true
        ))
    }

    @Test func skipsBeforeFirstFrame() {
        // 首帧未到：不建，drawable 已钉在目标尺寸，
        // 建 VO 时读到的就是对的。
        #expect(!MPVHostView.shouldRebuildForPinnedSize(
            drawableSize: CGSize(width: 2556, height: 1179),
            committedDrawableSize: .zero,
            hasVideo: false
        ))
    }

    @Test func skipsInvalidDrawableSize() {
        #expect(!MPVHostView.shouldRebuildForPinnedSize(
            drawableSize: .zero,
            committedDrawableSize: CGSize(width: 1548, height: 735),
            hasVideo: true
        ))
    }
}
