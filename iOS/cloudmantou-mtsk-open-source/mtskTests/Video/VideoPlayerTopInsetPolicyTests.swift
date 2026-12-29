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
        #expect(memory.record(sample(47, at: 0)) == true)
        #expect(memory.rememberedTop == 47)
        #expect(memory.record(sample(59, at: 1)) == true)
        #expect(memory.rememberedTop == 59)
    }

    @Test func transientZeroDuringRotationKeepsRememberedValue() {
        // 旋转过渡的临时 0：只出现一次、没撑过稳定窗口 → 不动记忆，旋转回来仍按记住值留白。
        var memory = WindowPortraitInsetMemory()
        memory.record(sample(47, at: 0))
        #expect(memory.record(sample(0, at: 1)) == false)
        #expect(memory.rememberedTop == 47)
        #expect(memory.record(sample(47, at: 1.2)) == false)
        #expect(memory.rememberedTop == 47)
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: 0, rememberedPortrait: memory.rememberedTop) == 47)
    }

    @Test func stableOwnWindowZeroIsAdopted() {
        // 全局 keyWindow 兜底 59 不播种记忆；探针上报本窗口真实 0 并稳定后，结果应为 0。
        var memory = WindowPortraitInsetMemory()
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: 59, rememberedPortrait: memory.rememberedTop) == 59)
        // 首次上报 0：只记候选，记忆不动。
        #expect(memory.record(sample(0, at: 10)) == false)
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: 0, rememberedPortrait: memory.rememberedTop) == 0)
        // 探针的复核上报（0.6 秒后）：0 已稳定并清掉候选；记忆本就是 0，record 返回 false，
        // 不会再被别的窗口的 59 锁住。
        #expect(memory.record(sample(0, at: 10.6)) == false)
        #expect(memory.zeroCandidateSince == nil)
        #expect(memory.rememberedTop == 0)
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: 0, rememberedPortrait: memory.rememberedTop) == 0)
    }

    @Test func stableZeroAfterNonZeroInSameWindowIsAdopted() {
        // 同一窗口先记住 59：临时 0 不动记忆，0 稳定满窗口后才归 0，确认这次返回 true。
        // 刘海机隐藏状态栏造成的假 0 在探针层就补回刘海高度（ScreenCutoutTopInsetCache），
        // 不会以 0 的形式进到这里；这里仍是外接屏 / iPad 分屏的真 0 语义。
        var memory = WindowPortraitInsetMemory()
        #expect(memory.record(sample(59, at: 0)) == true)
        #expect(memory.rememberedTop == 59)
        #expect(memory.record(sample(0, at: 1)) == false)
        #expect(memory.rememberedTop == 59)
        #expect(memory.record(sample(0, at: 1.6)) == true)
        #expect(memory.zeroCandidateSince == nil)
        #expect(memory.rememberedTop == 0)
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: 0, rememberedPortrait: memory.rememberedTop) == 0)
    }

    @Test func windowChangeResetsMemory() {
        // 切换窗口（外接屏 / iPad 多窗口重排）要作废旧窗口记忆。
        var memory = WindowPortraitInsetMemory()
        memory.record(sample(59, at: 0, window: windowA))
        #expect(memory.rememberedTop == 59)
        #expect(memory.record(sample(0, at: 1, window: windowB)) == true)
        #expect(memory.rememberedTop == 0)
        #expect(memory.windowID == windowB)
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: 0, rememberedPortrait: memory.rememberedTop) == 0)
    }

    @Test func landscapeSampleKeepsPortraitMemoryAndCandidate() {
        // 横屏样本不改竖屏记忆，也不碰已有的 0 候选（否则旋转回竖屏的过渡期会按 0 留白）。
        var memory = WindowPortraitInsetMemory()
        memory.record(sample(47, at: 0))
        #expect(memory.record(sample(0, at: 1), countsAsPortrait: false) == false)
        #expect(memory.rememberedTop == 47)
        #expect(memory.zeroCandidateSince == nil)
        // 竖屏先出现一个 0 候选，横屏样本不能把它清掉。
        #expect(memory.record(sample(0, at: 2)) == false)
        #expect(memory.zeroCandidateSince == 2)
        #expect(memory.record(sample(0, at: 2.2), countsAsPortrait: false) == false)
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
        #expect(memory.record(sample(0, at: 1, window: windowB), countsAsPortrait: false) == true)
        #expect(memory.rememberedTop == 0)
        #expect(memory.windowID == windowB)
        #expect(memory.zeroCandidateSince == nil)
        #expect(VideoFullscreenPolicy.topSafeInset(mode: .inlinePortrait, reported: 0, rememberedPortrait: memory.rememberedTop) == 0)
    }

    @Test func sampleWithoutValidWindowKeepsMemory() {
        // 还没挂窗 / 尺寸为 0 的采样不算本窗口有效采样：不动记忆。
        var memory = WindowPortraitInsetMemory()
        memory.record(sample(47, at: 0))
        #expect(memory.record(sample(0, at: 1, isAttached: false)) == false)
        #expect(memory.record(sample(0, at: 2, hasValidBounds: false)) == false)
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

/// 隐藏状态栏后窗口 top 报 0 的补救：按屏幕缓存物理刘海高度，竖屏采样时补回。
@Suite("屏幕刘海高度缓存", .serialized)
struct ScreenCutoutTopInsetCacheTests {
    @Test func notchedScreenKeepsCutoutHeightWhenStatusBarHides() {
        let screenObject = NSObject()
        ScreenCutoutTopInsetCache.reset()
        defer { ScreenCutoutTopInsetCache.reset() }
        // 状态栏可见时观测到刘海高度 48（真机诊断：RecommendedBooksPage topInset=48）。
        ScreenCutoutTopInsetCache.recordIfCutout(screen: screenObject, windowTop: 48)
        #expect(ScreenCutoutTopInsetCache.cutoutTop(for: screenObject) == 48)
        // 视频页隐藏状态栏后窗口报 0：竖屏有效值补回 48，顶部留白不归零、标题不压状态栏。
        #expect(ScreenCutoutTopInsetCache.effectiveTop(windowTop: 0, screen: screenObject, isPortraitWindow: true) == 48)
        // 窗口报出更大值时取较大者。
        #expect(ScreenCutoutTopInsetCache.effectiveTop(windowTop: 59, screen: screenObject, isPortraitWindow: true) == 59)
        // 横屏不补：顶部让给左右刘海。
        #expect(ScreenCutoutTopInsetCache.effectiveTop(windowTop: 0, screen: screenObject, isPortraitWindow: false) == 0)
    }

    @Test func nonCutoutScreensKeepGenuineZero() {
        let ipadObject = NSObject()
        let noNotchPhoneObject = NSObject()
        let externalObject = NSObject()
        // 保留独立实例并断言身份不同，避免临时对象释放后地址复用导致测试假通过。
        #expect(ObjectIdentifier(ipadObject) != ObjectIdentifier(noNotchPhoneObject))
        #expect(ObjectIdentifier(noNotchPhoneObject) != ObjectIdentifier(externalObject))
        ScreenCutoutTopInsetCache.reset()
        defer { ScreenCutoutTopInsetCache.reset() }
        // iPad 状态栏 24、无刘海 iPhone 20：低于刘海阈值，不记下限。
        ScreenCutoutTopInsetCache.recordIfCutout(screen: ipadObject, windowTop: 24)
        ScreenCutoutTopInsetCache.recordIfCutout(screen: noNotchPhoneObject, windowTop: 20)
        #expect(ScreenCutoutTopInsetCache.cutoutTop(for: ipadObject) == 0)
        #expect(ScreenCutoutTopInsetCache.cutoutTop(for: noNotchPhoneObject) == 0)
        // 隐藏状态栏后的 0 照常采纳，不会被当成假 0（外接屏 / 分屏 / iPad 不回归）。
        #expect(ScreenCutoutTopInsetCache.effectiveTop(windowTop: 0, screen: ipadObject, isPortraitWindow: true) == 0)
        #expect(ScreenCutoutTopInsetCache.effectiveTop(windowTop: 0, screen: noNotchPhoneObject, isPortraitWindow: true) == 0)
        #expect(ScreenCutoutTopInsetCache.effectiveTop(windowTop: 0, screen: externalObject, isPortraitWindow: true) == 0)
    }

    @Test func cutoutFloorIsPerScreen() {
        let phoneObject = NSObject()
        let externalObject = NSObject()
        #expect(ObjectIdentifier(phoneObject) != ObjectIdentifier(externalObject))
        ScreenCutoutTopInsetCache.reset()
        defer { ScreenCutoutTopInsetCache.reset() }
        ScreenCutoutTopInsetCache.recordIfCutout(screen: phoneObject, windowTop: 48)
        // 手机屏幕记 48；窗口被移到外接屏后是另一个屏幕身份，下限仍为 0。
        #expect(ScreenCutoutTopInsetCache.effectiveTop(windowTop: 0, screen: phoneObject, isPortraitWindow: true) == 48)
        #expect(ScreenCutoutTopInsetCache.effectiveTop(windowTop: 0, screen: externalObject, isPortraitWindow: true) == 0)
    }

    @Test func repeatedObservationsKeepMaximumCutoutHeight() {
        let screenObject = NSObject()
        ScreenCutoutTopInsetCache.reset()
        defer { ScreenCutoutTopInsetCache.reset() }
        ScreenCutoutTopInsetCache.recordIfCutout(screen: screenObject, windowTop: 48)
        // 旋转过渡里可能先出现更小的非 0（如 20），不能把已记下的刘海高度拉低。
        ScreenCutoutTopInsetCache.recordIfCutout(screen: screenObject, windowTop: 20)
        #expect(ScreenCutoutTopInsetCache.cutoutTop(for: screenObject) == 48)
    }

    @Test func landscapeSampleDoesNotPolluteCutoutCache() {
        let screenObject = NSObject()
        ScreenCutoutTopInsetCache.reset()
        defer { ScreenCutoutTopInsetCache.reset() }
        // 横屏样本（哪怕 top 很大）不得写入竖屏刘海缓存。
        ScreenCutoutTopInsetCache.recordIfPortraitCutout(
            screen: screenObject, windowTop: 59, isPortraitWindow: false
        )
        #expect(ScreenCutoutTopInsetCache.cutoutTop(for: screenObject) == 0)
        #expect(ScreenCutoutTopInsetCache.effectiveTop(windowTop: 0, screen: screenObject, isPortraitWindow: true) == 0)
        // 已有竖屏刘海高度后，横屏样本也不能改它。
        ScreenCutoutTopInsetCache.recordIfPortraitCutout(
            screen: screenObject, windowTop: 48, isPortraitWindow: true
        )
        ScreenCutoutTopInsetCache.recordIfPortraitCutout(
            screen: screenObject, windowTop: 20, isPortraitWindow: false
        )
        #expect(ScreenCutoutTopInsetCache.cutoutTop(for: screenObject) == 48)
    }

    @Test func externalScreenTrueZeroIsNotOverridden() {
        let externalObject = NSObject()
        ScreenCutoutTopInsetCache.reset()
        defer { ScreenCutoutTopInsetCache.reset() }
        // 外接屏从头上报 0：不满足阈值不缓存，竖屏有效值仍是真 0。
        ScreenCutoutTopInsetCache.recordIfPortraitCutout(
            screen: externalObject, windowTop: 0, isPortraitWindow: true
        )
        #expect(ScreenCutoutTopInsetCache.cutoutTop(for: externalObject) == 0)
        #expect(ScreenCutoutTopInsetCache.effectiveTop(windowTop: 0, screen: externalObject, isPortraitWindow: true) == 0)
    }

    @Test func releasedScreenIdentityDoesNotLeakCutoutToNewScreen() {
        var screenObject: NSObject? = NSObject()
        ScreenCutoutTopInsetCache.reset()
        defer { ScreenCutoutTopInsetCache.reset() }
        ScreenCutoutTopInsetCache.recordIfCutout(screen: screenObject!, windowTop: 48)
        #expect(ScreenCutoutTopInsetCache.cutoutTop(for: screenObject!) == 48)
        // 屏幕对象释放（如外接屏断开）后，新屏幕即使复用同一地址也不应命中旧刘海高度。
        screenObject = nil
        let newScreenObject = NSObject()
        #expect(ScreenCutoutTopInsetCache.cutoutTop(for: newScreenObject) == 0)
        #expect(ScreenCutoutTopInsetCache.effectiveTop(windowTop: 0, screen: newScreenObject, isPortraitWindow: true) == 0)
    }
}
