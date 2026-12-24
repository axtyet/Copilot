import XCTest
@testable import mtsk

/// ReaderSwipeUpExitPolicy: where a swipe-up exit may start, what begins it,
/// and which releases exit the reader.
final class ReaderSwipeUpExitPolicyTests: XCTestCase {
    private typealias Policy = ReaderSwipeUpExitPolicy

    // MARK: - Start band

    func testStartBandSitsAboveTheBottomSafeArea() {
        // iPhone 17 Pro portrait: 874pt tall, 34pt home indicator inset.
        let height: CGFloat = 874
        let inset: CGFloat = 34
        let bandTop = height - inset - Policy.startBandHeight // 768
        XCTAssertTrue(Policy.isInStartBand(startY: bandTop, containerHeight: height, bottomSafeInset: inset))
        XCTAssertFalse(Policy.isInStartBand(startY: bandTop - 0.5, containerHeight: height, bottomSafeInset: inset))
        // The home indicator strip itself is part of the band; iOS cancels
        // the recognizer whenever it claims the swipe.
        XCTAssertTrue(Policy.isInStartBand(startY: height - 2, containerHeight: height, bottomSafeInset: inset))
        XCTAssertTrue(Policy.isInStartBand(startY: height, containerHeight: height, bottomSafeInset: inset))
        XCTAssertFalse(Policy.isInStartBand(startY: height + 1, containerHeight: height, bottomSafeInset: inset))
        // Mid-screen and top never start the exit.
        XCTAssertFalse(Policy.isInStartBand(startY: height / 2, containerHeight: height, bottomSafeInset: inset))
        XCTAssertFalse(Policy.isInStartBand(startY: 0, containerHeight: height, bottomSafeInset: inset))
    }

    func testStartBandWithoutSafeAreaInset() {
        // Home-button devices (iPhone SE): band is just the bottom 72pt.
        let height: CGFloat = 667
        XCTAssertTrue(Policy.isInStartBand(startY: 667 - 72, containerHeight: height, bottomSafeInset: 0))
        XCTAssertFalse(Policy.isInStartBand(startY: 667 - 73, containerHeight: height, bottomSafeInset: 0))
        // A negative inset is treated as zero.
        XCTAssertFalse(Policy.isInStartBand(startY: 667 - 73, containerHeight: height, bottomSafeInset: -10))
    }

    func testStartBandRejectsEmptyContainer() {
        XCTAssertFalse(Policy.isInStartBand(startY: 0, containerHeight: 0, bottomSafeInset: 0))
    }

    // MARK: - Begin

    func testBeginsOnlyOnUpwardVerticalDominantMovement() {
        XCTAssertTrue(Policy.shouldBegin(translation: CGPoint(x: 0, y: -12), velocity: .zero))
        XCTAssertTrue(Policy.shouldBegin(translation: CGPoint(x: 8, y: -10), velocity: .zero))
        // Horizontal-dominant or 45° stays with the page container.
        XCTAssertFalse(Policy.shouldBegin(translation: CGPoint(x: 10, y: -10), velocity: .zero))
        XCTAssertFalse(Policy.shouldBegin(translation: CGPoint(x: -14, y: -6), velocity: .zero))
        // Downward never begins.
        XCTAssertFalse(Policy.shouldBegin(translation: CGPoint(x: 0, y: 12), velocity: .zero))
    }

    func testBeginFallsBackToVelocityBeforeAnyTravel() {
        XCTAssertTrue(Policy.shouldBegin(translation: .zero, velocity: CGPoint(x: 50, y: -400)))
        XCTAssertFalse(Policy.shouldBegin(translation: .zero, velocity: CGPoint(x: 400, y: -50)))
        XCTAssertFalse(Policy.shouldBegin(translation: .zero, velocity: .zero))
        // Travel wins over a contradicting velocity sample.
        XCTAssertFalse(Policy.shouldBegin(translation: CGPoint(x: 12, y: 0), velocity: CGPoint(x: 0, y: -400)))
    }

    // MARK: - Release

    func testExitDistanceThreshold() {
        XCTAssertTrue(Policy.shouldExit(translation: CGPoint(x: 0, y: -72), velocity: .zero))
        XCTAssertFalse(Policy.shouldExit(translation: CGPoint(x: 0, y: -71), velocity: .zero))
        XCTAssertTrue(Policy.shouldExit(translation: CGPoint(x: 0, y: -300), velocity: CGPoint(x: 0, y: -50)))
    }

    func testExitRequiresVerticalDominance() {
        // 1.5 ratio, same as the page-turn axis lock.
        XCTAssertTrue(Policy.shouldExit(translation: CGPoint(x: 60, y: -91), velocity: .zero))
        XCTAssertFalse(Policy.shouldExit(translation: CGPoint(x: 60, y: -90), velocity: .zero))
        XCTAssertFalse(Policy.shouldExit(translation: CGPoint(x: -120, y: -100), velocity: .zero))
    }

    func testDownwardOrHorizontalReleaseNeverExits() {
        XCTAssertFalse(Policy.shouldExit(translation: CGPoint(x: 0, y: 200), velocity: .zero))
        XCTAssertFalse(Policy.shouldExit(translation: CGPoint(x: 200, y: 0), velocity: .zero))
        XCTAssertFalse(Policy.shouldExit(translation: .zero, velocity: CGPoint(x: 0, y: -2000)))
    }

    func testFlickExitsWithShorterTravel() {
        XCTAssertTrue(Policy.shouldExit(translation: CGPoint(x: 0, y: -40), velocity: CGPoint(x: 0, y: -1000)))
        XCTAssertFalse(Policy.shouldExit(translation: CGPoint(x: 0, y: -39), velocity: CGPoint(x: 0, y: -1500)))
        XCTAssertFalse(Policy.shouldExit(translation: CGPoint(x: 0, y: -50), velocity: CGPoint(x: 0, y: -999)))
    }

    func testMovingBackDownOnReleaseCancels() {
        // Went far enough up, then pulled back down before lifting.
        XCTAssertFalse(Policy.shouldExit(translation: CGPoint(x: 0, y: -120), velocity: CGPoint(x: 0, y: 101)))
        // A slight downward jitter at lift-off still exits.
        XCTAssertTrue(Policy.shouldExit(translation: CGPoint(x: 0, y: -120), velocity: CGPoint(x: 0, y: 100)))
    }

    // MARK: - Modes and gate

    func testOnlyHorizontalPagingModesSupportTheGesture() {
        XCTAssertTrue(Policy.supportsTurnPageType(0)) // 左右平移
        XCTAssertTrue(Policy.supportsTurnPageType(1)) // 仿真
        XCTAssertFalse(Policy.supportsTurnPageType(2)) // 上下平移
        XCTAssertFalse(Policy.supportsTurnPageType(3)) // 连续滚动
        XCTAssertTrue(Policy.supportsTurnPageType(4)) // 纸页（左右平移容器）
        XCTAssertTrue(Policy.supportsTurnPageType(5)) // 微光（左右平移容器）
        XCTAssertTrue(Policy.supportsTurnPageType(6)) // 水波纹（左右平移容器）
        XCTAssertFalse(Policy.supportsTurnPageType(-1))
        XCTAssertFalse(Policy.supportsTurnPageType(7))
    }

    func testGateOpensOnlyWhileReadingWithChromeHidden() {
        XCTAssertTrue(gate())
        XCTAssertFalse(gate(isChromeVisible: true))
        XCTAssertFalse(gate(hasActivePanel: true))
        XCTAssertFalse(gate(hasBlockingIssue: true))
        XCTAssertFalse(gate(isBusy: true))
        XCTAssertFalse(gate(didRequestExit: true))
        XCTAssertFalse(gate(turnPageType: 2))
        XCTAssertFalse(gate(turnPageType: 3))
        XCTAssertTrue(gate(turnPageType: 1))
    }

    func testGateHonorsDisabledGestureReturnOnly() {
        XCTAssertFalse(gate(popGestureMode: .disabled))
        // "Only after the toolbar is shown" cannot apply to a gesture that
        // only exists while the toolbar is hidden.
        XCTAssertTrue(gate(popGestureMode: .guarded))
        XCTAssertTrue(gate(popGestureMode: .always))
    }

    private func gate(
        isChromeVisible: Bool = false,
        hasActivePanel: Bool = false,
        hasBlockingIssue: Bool = false,
        isBusy: Bool = false,
        didRequestExit: Bool = false,
        popGestureMode: ReaderPopGestureMode = .guarded,
        turnPageType: Int = 0
    ) -> Bool {
        Policy.isEnabled(
            isChromeVisible: isChromeVisible,
            hasActivePanel: hasActivePanel,
            hasBlockingIssue: hasBlockingIssue,
            isBusy: isBusy,
            didRequestExit: didRequestExit,
            popGestureMode: popGestureMode,
            turnPageType: turnPageType
        )
    }
}
