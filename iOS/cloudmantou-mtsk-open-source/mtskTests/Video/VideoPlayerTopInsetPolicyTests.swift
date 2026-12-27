import CoreGraphics
import Foundation
import Testing
@testable import mtsk

struct VideoPlayerTopInsetPolicyTests {
    // 两个稳定的窗口身份：外接屏 / iPad 多窗口重排用。
    private let windowAObject = NSObject()
    private let windowBObject = NSObject()
    private var windowA: ObjectIdentifier { ObjectIdentifier(windowAObject) }
    private var windowB: ObjectIdentifier { ObjectIdentifier(windowBObject) }

    private func sample(
        _ top: CGFloat,
        at timestamp: TimeInterval,
        window: ObjectIdentifier? = nil,
        isAttached: Bool = true,
        hasValidBounds: Bool = true
    ) -> WindowSafeAreaSample {
        WindowSafeAreaSample(
            windowID: window ?? windowA,
            top: top,
            isAttached: isAttached,
            hasValidBounds: hasValidBounds,
            timestamp: timestamp
        )
    }

    @Test func landscapeFullscreenHasNoTopInset() {
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .landscapeFullscreen, reported: 0, rememberedPortrait: 47) == 0)
    }

    @Test func inlineUsesRememberedInsetWhenRotationReportsZero() {
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: 0, rememberedPortrait: 47) == 47)
    }

    @Test func inlineUsesReportedInsetWhenLarger() {
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: 59, rememberedPortrait: 47) == 59)
    }

    @Test func contentHeightSubtractsTopInsetOnlyOnce() {
        // 正常竖屏上报 47 与旋转返回上报 0（用记住的 47）两种情况，内容高一致、底部边界不变。
        let normal = VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: 47, rememberedPortrait: 47)
        let rotated = VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: 0, rememberedPortrait: 47)
        #expect(VideoFullscreenPolicy.contentHeight(containerHeight: 800, topInset: normal) == 753)
        #expect(VideoFullscreenPolicy.contentHeight(containerHeight: 800, topInset: rotated) == 753)
        #expect(VideoFullscreenPolicy.contentHeight(containerHeight: 800, topInset: 0) == 800)
    }

    @Test func nonZeroSampleIsAdoptedImmediately() {
        // 非 0 直接采用：让被隐形导航栏撑大的旧值能回落，换到更小安全区的环境不再沿用历史最大值。
        var memory = WindowPortraitInsetMemory()
        #expect(memory.record(sample(47, at: 0)))
        #expect(memory.rememberedTop == 47)
        #expect(memory.record(sample(59, at: 1)))
        #expect(memory.rememberedTop == 59)
    }

    @Test func transientZeroDuringRotationKeepsRememberedValue() {
        // 旋转过渡的临时 0：只出现一次、没撑过稳定窗口 → 不动记忆，旋转回来仍按记住值留白。
        var memory = WindowPortraitInsetMemory()
        memory.record(sample(47, at: 0))
        #expect(!memory.record(sample(0, at: 1)))
        #expect(memory.rememberedTop == 47)
        #expect(!memory.record(sample(47, at: 1.2)))
        #expect(memory.rememberedTop == 47)
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: 0, rememberedPortrait: memory.rememberedTop) == 47)
    }

    @Test func stableOwnWindowZeroIsAdopted() {
        // 全局 keyWindow 兜底 59 不播种记忆；探针上报本窗口真实 0 并稳定后，结果应为 0。
        var memory = WindowPortraitInsetMemory()
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: 59, rememberedPortrait: memory.rememberedTop) == 59)
        // 首次上报 0：只记候选，记忆不动。
        #expect(!memory.record(sample(0, at: 10)))
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: 0, rememberedPortrait: memory.rememberedTop) == 0)
        // 探针的复核上报（0.6 秒后）：0 已稳定并清掉候选；记忆本就是 0，record 返回 false，
        // 不会再被别的窗口的 59 锁住。
        #expect(!memory.record(sample(0, at: 10.6)))
        #expect(memory.zeroCandidateSince == nil)
        #expect(memory.rememberedTop == 0)
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: 0, rememberedPortrait: memory.rememberedTop) == 0)
    }

    @Test func stableZeroAfterNonZeroInSameWindowIsAdopted() {
        // 同一窗口先记住 59：临时 0 不动记忆，0 稳定满窗口后才归 0，确认这次返回 true。
        var memory = WindowPortraitInsetMemory()
        #expect(memory.record(sample(59, at: 0)))
        #expect(memory.rememberedTop == 59)
        #expect(!memory.record(sample(0, at: 1)))
        #expect(memory.rememberedTop == 59)
        #expect(memory.record(sample(0, at: 1.6)))
        #expect(memory.zeroCandidateSince == nil)
        #expect(memory.rememberedTop == 0)
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: 0, rememberedPortrait: memory.rememberedTop) == 0)
    }

    @Test func windowChangeResetsMemory() {
        // 切换窗口（外接屏 / iPad 多窗口重排）要作废旧窗口记忆。
        var memory = WindowPortraitInsetMemory()
        memory.record(sample(59, at: 0, window: windowA))
        #expect(memory.rememberedTop == 59)
        #expect(memory.record(sample(0, at: 1, window: windowB)))
        #expect(memory.rememberedTop == 0)
        #expect(memory.windowID == windowB)
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: 0, rememberedPortrait: memory.rememberedTop) == 0)
    }

    @Test func landscapeSampleKeepsPortraitMemoryAndCandidate() {
        // 横屏样本不改竖屏记忆，也不碰已有的 0 候选（否则旋转回竖屏的过渡期会按 0 留白）。
        var memory = WindowPortraitInsetMemory()
        memory.record(sample(47, at: 0))
        #expect(!memory.record(sample(0, at: 1), countsAsPortrait: false))
        #expect(memory.rememberedTop == 47)
        #expect(memory.zeroCandidateSince == nil)
        // 竖屏先出现一个 0 候选，横屏样本不能把它清掉。
        #expect(!memory.record(sample(0, at: 2)))
        #expect(memory.zeroCandidateSince == 2)
        #expect(!memory.record(sample(0, at: 2.2), countsAsPortrait: false))
        #expect(memory.zeroCandidateSince == 2)
        #expect(memory.rememberedTop == 47)
    }

    @Test func windowChangeWhileLandscapeStillResetsMemory() {
        // 横屏时切到外接屏 / 多窗口重排：换窗口的重置必须无条件生效。
        // 否则旧窗口的 59 会带进真实 top=0 的新窗口；新窗口竖屏 top 也是 0 时探针不再上报，
        // 顶部会一直空 59。
        var memory = WindowPortraitInsetMemory()
        memory.record(sample(59, at: 0, window: windowA))
        #expect(memory.rememberedTop == 59)
        #expect(memory.record(sample(0, at: 1, window: windowB), countsAsPortrait: false))
        #expect(memory.rememberedTop == 0)
        #expect(memory.windowID == windowB)
        #expect(memory.zeroCandidateSince == nil)
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: 0, rememberedPortrait: memory.rememberedTop) == 0)
    }

    @Test func sampleWithoutValidWindowKeepsMemory() {
        // 还没挂窗 / 尺寸为 0 的采样不算本窗口有效采样：不动记忆。
        var memory = WindowPortraitInsetMemory()
        memory.record(sample(47, at: 0))
        #expect(!memory.record(sample(0, at: 1, isAttached: false)))
        #expect(!memory.record(sample(0, at: 2, hasValidBounds: false)))
        #expect(memory.rememberedTop == 47)
    }

    @Test func topInsetStaysAtWindowInsetAfterNavigationBarCompensation() {
        // 页面安全区被隐形导航栏撑到 107 时，只按窗口安全区 47 留白，竖屏顶部不再多出空白。
        let windowTop: CGFloat = 47
        var memory = WindowPortraitInsetMemory()
        memory.record(sample(windowTop, at: 0))
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: windowTop, rememberedPortrait: memory.rememberedTop) == 47)
        #expect(VideoFullscreenPolicy.contentHeight(containerHeight: 810, topInset: 47) == 763)
    }

    @Test func portraitFullscreenKeepsTopInset() {
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .portraitFullscreen, reported: 0, rememberedPortrait: 59) == 59)
    }
}
