import XCTest
@testable import mtsk

/// ReaderPageTurnPolicy: release semantics for finger-following turns.
/// Thresholds mirror the legacy swipe behavior; only the decision table is new.
final class ReaderPageTurnPolicyTests: XCTestCase {
    func testSlideLandsEveryPageOfBurst() {
        var target = ReaderPageTurnPolicy.SlideTarget()
        for tap in 0..<5 { target.tap(1, at: Double(tap) * 0.08) }
        for expected in [4, 3, 2, 1, 0] {
            target.landed(1)
            XCTAssertEqual(target.distance, expected)
        }
    }

    func testSlideReversesToVisibleOriginThenContinuesBackward() {
        var target = ReaderPageTurnPolicy.SlideTarget()
        target.tap(1, at: 0)
        target.tap(1, at: 0.08)
        target.tap(-1, at: 0.14)
        XCTAssertEqual(target.distance, 0)
        target.tap(-1, at: 0.20)
        XCTAssertEqual(target.distance, -1)
        target.landed(-1)
        XCTAssertEqual(target.distance, 0)
    }

    func testSlideDurationScalesWithRemainingDistanceAndTapInterval() {
        var target = ReaderPageTurnPolicy.SlideTarget()
        target.tap(1, at: 0)
        XCTAssertEqual(target.duration(fractionRemaining: 1), 0.25)
        target.tap(1, at: 0.2)
        XCTAssertEqual(target.duration(fractionRemaining: 0.6), 0.12, accuracy: 0.001)
        target.tap(1, at: 0.33)
        XCTAssertEqual(target.duration(fractionRemaining: 1), 0.15)
        target.tap(1, at: 0.4)
        XCTAssertEqual(target.duration(fractionRemaining: 0.4), 0.04, accuracy: 0.001)
        XCTAssertGreaterThan(target.duration(fractionRemaining: 0), 0)
    }

    func testDelayedChapterLoadKeepsRemainingBurstTurns() {
        // 本章倒数第二页连点三次：第一次到本章末页，另两次要在下一章逐页落定。
        var target = ReaderPageTurnPolicy.SlideTarget()
        for tap in 0..<3 { target.tap(1, at: Double(tap) * 0.08) }
        target.landed(1)
        XCTAssertEqual(target.distance, 2)

        let load = ReaderPageTurnPolicy.SlideChapterLoad()
        let request = ReaderPageTurnPolicy.SlideChapterLoad.Request(source: 0, turns: target)
        request.target = 1
        load.pending = request
        // 加载成功可能早于目标章边界页在容器里落定。
        load.finish(request, success: true)
        XCTAssertTrue(load.pending === request)

        var resumed: [Int] = []
        load.landed(request, chapter: 1, page: 0, count: 2) { turns in
            resumed.append(turns.distance)
        }
        XCTAssertNil(load.pending)
        XCTAssertEqual(resumed, [1])
    }

    func testChapterLoadCanLandBeforeSuccessIsReported() {
        var target = ReaderPageTurnPolicy.SlideTarget()
        for tap in 0..<3 { target.tap(1, at: Double(tap) * 0.08) }
        target.landed(1)
        let load = ReaderPageTurnPolicy.SlideChapterLoad()
        let request = ReaderPageTurnPolicy.SlideChapterLoad.Request(source: 0, turns: target)
        request.target = 1
        load.pending = request

        var resumed: [Int] = []
        load.landed(request, chapter: 1, page: 0, count: 2) { resumed.append($0.distance) }
        XCTAssertTrue(load.pending === request)
        XCTAssertTrue(resumed.isEmpty)
        load.finish(request, success: true)
        XCTAssertNil(load.pending)
        XCTAssertEqual(resumed, [1])
    }

    func testChapterLoadFailureOrWrongLandingDropsRemainingTurns() {
        var target = ReaderPageTurnPolicy.SlideTarget()
        for tap in 0..<3 { target.tap(1, at: Double(tap) * 0.08) }
        target.landed(1)
        let load = ReaderPageTurnPolicy.SlideChapterLoad()
        let failed = ReaderPageTurnPolicy.SlideChapterLoad.Request(source: 0, turns: target)
        failed.target = 1
        load.pending = failed
        load.finish(failed, success: false)
        XCTAssertNil(load.pending)

        let wrongPage = ReaderPageTurnPolicy.SlideChapterLoad.Request(source: 0, turns: target)
        wrongPage.target = 1
        load.pending = wrongPage
        var resumed = false
        load.landed(wrongPage, chapter: 1, page: 1, count: 2) { _ in resumed = true }
        XCTAssertNil(load.pending)
        XCTAssertFalse(resumed)

        let wrongChapter = ReaderPageTurnPolicy.SlideChapterLoad.Request(source: 0, turns: target)
        wrongChapter.target = 1
        load.pending = wrongChapter
        load.finish(wrongChapter, success: true)
        load.landed(wrongChapter, chapter: 2, page: 0, count: 2) { _ in resumed = true }
        XCTAssertNil(load.pending)
        XCTAssertFalse(resumed)
    }

    func testThresholdScalesWithWidth() {
        XCTAssertEqual(ReaderPageTurnPolicy.commitThreshold(containerWidth: 375), 187.5, accuracy: 0.001)
        XCTAssertEqual(ReaderPageTurnPolicy.commitThreshold(containerWidth: 200), 100, accuracy: 0.001)
        XCTAssertEqual(ReaderPageTurnPolicy.commitThreshold(containerWidth: 0), 24, accuracy: 0.001)
    }

    func testPastThresholdCommitsWhenCandidateExists() {
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: -200, predictedEndTranslation: -200, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: true
            ),
            .commitForward
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: 200, predictedEndTranslation: 200, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: true
            ),
            .commitBackward
        )
    }

    func testPastThresholdFallsBackWithoutCandidate() {
        // Chapter edge: never swallow the swipe, the legacy path (chapter
        // load, indicator) still owns it.
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: -200, predictedEndTranslation: -200, containerWidth: 375,
                hasForwardCandidate: false, hasBackwardCandidate: true
            ),
            .legacyForward
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: 200, predictedEndTranslation: 200, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: false
            ),
            .legacyBackward
        )
    }

    func testShortDragCancels() {
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: -10, predictedEndTranslation: -12, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: true
            ),
            .cancel
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: -100, predictedEndTranslation: -100, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: true
            ),
            .cancel
        )
    }

    func testFlingDoesNotBypassThresholdWhenUnderHalfway() {
        // 用户需求：过一半才翻页，不到就弹回来。滑动不到一半时即使有甩动预测速度也必须弹回取消。
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: -20, predictedEndTranslation: -250, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: true
            ),
            .cancel
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: 20, predictedEndTranslation: 250, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: true
            ),
            .cancel
        )
    }

    func testPreviewTracksFingerWithCandidate() {
        XCTAssertEqual(
            ReaderPageTurnPolicy.dragPreviewOffset(translation: -150, hasCandidateInDragDirection: true),
            -150,
            accuracy: 0.001
        )
    }

    func testPreviewRubberBandsWithoutCandidate() {
        let small = ReaderPageTurnPolicy.dragPreviewOffset(translation: -40, hasCandidateInDragDirection: false)
        XCTAssertEqual(small, -10, accuracy: 0.001)
        let capped = ReaderPageTurnPolicy.dragPreviewOffset(translation: -1000, hasCandidateInDragDirection: false)
        XCTAssertEqual(capped, -48, accuracy: 0.001)
        let positive = ReaderPageTurnPolicy.dragPreviewOffset(translation: 40, hasCandidateInDragDirection: false)
        XCTAssertEqual(positive, 10, accuracy: 0.001)
    }

    func testVerticalDominantDragIsNeverATurn() {
        // PR1: dx=40 alone would cross the 375pt threshold (30), but dy=200
        // locks the whole gesture as vertical: preview and release agree.
        XCTAssertTrue(ReaderPageTurnPolicy.isVerticalDominant(width: 40, height: 200))
        XCTAssertTrue(ReaderPageTurnPolicy.isVerticalDominant(width: -40, height: 200))
        XCTAssertTrue(
            ReaderPageTurnPolicy.isVerticalDominant(
                translation: CGSize(width: 40, height: 200)
            )
        )
    }

    func testHorizontalDragIsNotVertical() {
        XCTAssertFalse(ReaderPageTurnPolicy.isVerticalDominant(width: -120, height: 20))
        XCTAssertFalse(ReaderPageTurnPolicy.isVerticalDominant(width: 120, height: -20))
        XCTAssertFalse(ReaderPageTurnPolicy.isVerticalDominant(width: 0, height: 0))
        XCTAssertFalse(ReaderPageTurnPolicy.isVerticalDominant(width: 5, height: 5))
    }

    func testStaleAppearAfterMoveToLastPageIsSuppressed() {
        // PR1 regression: backward chapter switch. The transient page-0 view
        // (rendered while selectedPageID was nil) outlives moveToLastPage;
        // its late appear must not yank the selection back to page 0.
        XCTAssertFalse(
            ReaderPageTurnPolicy.shouldDeliverPageAppear(
                appearingPageID: ReaderPageID(chapterID: "ch5", pageIndex: 0),
                selectedPageID: ReaderPageID(chapterID: "ch5", pageIndex: 14),
                currentChapterID: "ch5",
                currentPageIndex: 14
            )
        )
    }

    func testAppearDeliversForCurrentlyActivePage() {
        // Initial appear before pagination settles: no selection yet, page 0
        // is current.
        XCTAssertTrue(
            ReaderPageTurnPolicy.shouldDeliverPageAppear(
                appearingPageID: ReaderPageID(chapterID: "ch5", pageIndex: 0),
                selectedPageID: nil,
                currentChapterID: "ch5",
                currentPageIndex: 0
            )
        )
        // The selected page's own appear after a committed turn.
        XCTAssertTrue(
            ReaderPageTurnPolicy.shouldDeliverPageAppear(
                appearingPageID: ReaderPageID(chapterID: "ch5", pageIndex: 14),
                selectedPageID: ReaderPageID(chapterID: "ch5", pageIndex: 14),
                currentChapterID: "ch5",
                currentPageIndex: 14
            )
        )
    }

    // MARK: - Rapid tap accumulation regression
    // 快速连续点按翻页：动画未完成时点按按净步数累计，落地一次合并；
    // 单槽覆盖会把连点吞掉（进度不动），累计封顶防止队列无限膨胀。

    func testRelativeDeltaAccumulatesAndCancels() {
        var delta = 0
        delta = ReaderPageTurnPolicy.accumulatedDelta(current: delta, step: 1)
        delta = ReaderPageTurnPolicy.accumulatedDelta(current: delta, step: 1)
        delta = ReaderPageTurnPolicy.accumulatedDelta(current: delta, step: 1)
        XCTAssertEqual(delta, 3)
        // 反向点按抵消，不额外动画化。
        delta = ReaderPageTurnPolicy.accumulatedDelta(current: delta, step: -1)
        XCTAssertEqual(delta, 2)
        delta = ReaderPageTurnPolicy.accumulatedDelta(current: delta, step: -2)
        XCTAssertEqual(delta, 0)
    }

    func testRelativeDeltaIsCapped() {
        XCTAssertEqual(
            ReaderPageTurnPolicy.accumulatedDelta(
                current: ReaderPageTurnPolicy.maxPendingRelativeDelta, step: 1
            ),
            ReaderPageTurnPolicy.maxPendingRelativeDelta
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.accumulatedDelta(
                current: -ReaderPageTurnPolicy.maxPendingRelativeDelta, step: -1
            ),
            -ReaderPageTurnPolicy.maxPendingRelativeDelta
        )
    }

    func testRelativeDeltaLegJumpsWithinChapter() {
        // 一次动画内 4 连点：落地直接跳 4 页，不再逐页排队。
        XCTAssertEqual(
            ReaderPageTurnPolicy.relativeDeltaLeg(delta: 4, currentPage: 2, pageCount: 20),
            .goToPage(6)
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.relativeDeltaLeg(delta: -3, currentPage: 9, pageCount: 20),
            .goToPage(6)
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.relativeDeltaLeg(delta: 0, currentPage: 2, pageCount: 20),
            .none
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.relativeDeltaLeg(delta: 1, currentPage: 0, pageCount: 0),
            .none
        )
    }

    func testRelativeDeltaLegKeepsRemainderAtChapterEdge() {
        // Forward burst runs past the last page: land on it, keep remainder.
        XCTAssertEqual(
            ReaderPageTurnPolicy.relativeDeltaLeg(delta: 7, currentPage: 16, pageCount: 20),
            .goToPageKeepingRemainder(page: 19, remainder: 4)
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.relativeDeltaLeg(delta: -7, currentPage: 3, pageCount: 20),
            .goToPageKeepingRemainder(page: 0, remainder: -4)
        )
    }

    func testRelativeDeltaLegCrossesChapterFromEdge() {
        XCTAssertEqual(
            ReaderPageTurnPolicy.relativeDeltaLeg(delta: 3, currentPage: 19, pageCount: 20),
            .crossChapter(remainder: 2)
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.relativeDeltaLeg(delta: -2, currentPage: 0, pageCount: 20),
            .crossChapter(remainder: -1)
        )
        // 恰好落到章界页也算整段跳完，不跨章。
        XCTAssertEqual(
            ReaderPageTurnPolicy.relativeDeltaLeg(delta: 3, currentPage: 16, pageCount: 20),
            .goToPage(19)
        )
    }

    func testAppearSuppressedForSupersededTurn() {
        // Two fast turns: the first target's late appear must not win over
        // the second committed selection.
        XCTAssertFalse(
            ReaderPageTurnPolicy.shouldDeliverPageAppear(
                appearingPageID: ReaderPageID(chapterID: "ch5", pageIndex: 3),
                selectedPageID: ReaderPageID(chapterID: "ch5", pageIndex: 4),
                currentChapterID: "ch5",
                currentPageIndex: 4
            )
        )
        // Appear from another chapter's view while unselected.
        XCTAssertFalse(
            ReaderPageTurnPolicy.shouldDeliverPageAppear(
                appearingPageID: ReaderPageID(chapterID: "ch6", pageIndex: 0),
                selectedPageID: nil,
                currentChapterID: "ch5",
                currentPageIndex: 0
            )
        )
    }

    // MARK: - Reader motion policy matrix

    func testMotionPolicyCombinations() {
        for systemReduce in [false, true] {
            for followSystem in [false, true] {
                for animationEnabled in [false, true] {
                    let policy = ReaderPageTurnPolicy.MotionPolicy(
                        pageTurnAnimationEnabled: animationEnabled,
                        followsSystemReduceMotion: followSystem,
                        systemReduceMotionEnabled: systemReduce
                    )
                    let expectedReduce = systemReduce && followSystem
                    XCTAssertEqual(policy.effectiveReduceMotion, expectedReduce)
                    XCTAssertEqual(policy.animatesSwipes, !expectedReduce)
                    XCTAssertEqual(policy.animatesTapAndProgrammatic, animationEnabled && !expectedReduce)
                    XCTAssertEqual(policy.resolvesAnimated(true, isAppActive: true), !expectedReduce)
                    XCTAssertFalse(policy.resolvesAnimated(false, isAppActive: true))
                    XCTAssertFalse(policy.resolvesAnimated(true, isAppActive: false))
                }
            }
        }
    }

    // MARK: - Non-animated reduced-motion swipe policy

    func testReducedMotionSwipeDistanceThresholdScalesAndClamps() {
        XCTAssertEqual(ReaderPageTurnPolicy.ReducedMotionSwipe.distanceThreshold(axisLength: 0), 32, accuracy: 0.001)
        XCTAssertEqual(ReaderPageTurnPolicy.ReducedMotionSwipe.distanceThreshold(axisLength: 150), 32, accuracy: 0.001)
        XCTAssertEqual(ReaderPageTurnPolicy.ReducedMotionSwipe.distanceThreshold(axisLength: 375), 56.25, accuracy: 0.001)
        XCTAssertEqual(ReaderPageTurnPolicy.ReducedMotionSwipe.distanceThreshold(axisLength: 390), 58.5, accuracy: 0.001)
        XCTAssertEqual(ReaderPageTurnPolicy.ReducedMotionSwipe.distanceThreshold(axisLength: 430), 64.5, accuracy: 0.001)
        XCTAssertEqual(ReaderPageTurnPolicy.ReducedMotionSwipe.distanceThreshold(axisLength: 768), 72, accuracy: 0.001)
        XCTAssertEqual(ReaderPageTurnPolicy.ReducedMotionSwipe.distanceThreshold(axisLength: .nan), 32, accuracy: 0.001)
    }

    func testReducedMotionSwipeDistanceAndVelocityDecisions() {
        let swipe = ReaderPageTurnPolicy.ReducedMotionSwipe.self
        // 慢滑：390pt 宽度阈值为 58.5pt
        XCTAssertEqual(swipe.decide(translation: CGPoint(x: -70, y: 0), velocity: .zero, axisLength: 390, isVerticalPaging: false), .next)
        XCTAssertEqual(swipe.decide(translation: CGPoint(x: 70, y: 0), velocity: .zero, axisLength: 390, isVerticalPaging: false), .previous)
        XCTAssertEqual(swipe.decide(translation: CGPoint(x: -58.5, y: 0), velocity: .zero, axisLength: 390, isVerticalPaging: false), .next)
        XCTAssertEqual(swipe.decide(translation: CGPoint(x: -58, y: 0), velocity: .zero, axisLength: 390, isVerticalPaging: false), .none)
        XCTAssertEqual(swipe.decide(translation: CGPoint(x: -5, y: 0), velocity: .zero, axisLength: 390, isVerticalPaging: false), .none)

        // 快滑：速度 >= 450 pt/s、位移 >= 12 pt、同向
        XCTAssertEqual(swipe.decide(translation: CGPoint(x: -40, y: 0), velocity: CGPoint(x: -450, y: 0), axisLength: 390, isVerticalPaging: false), .next)
        XCTAssertEqual(swipe.decide(translation: CGPoint(x: 25, y: 0), velocity: CGPoint(x: 600, y: 0), axisLength: 390, isVerticalPaging: false), .previous)
        XCTAssertEqual(swipe.decide(translation: CGPoint(x: -12, y: 0), velocity: CGPoint(x: -450, y: 0), axisLength: 390, isVerticalPaging: false), .next)
        XCTAssertEqual(swipe.decide(translation: CGPoint(x: -11, y: 0), velocity: CGPoint(x: -800, y: 0), axisLength: 390, isVerticalPaging: false), .none)
        XCTAssertEqual(swipe.decide(translation: CGPoint(x: -40, y: 0), velocity: CGPoint(x: -449, y: 0), axisLength: 390, isVerticalPaging: false), .none)
    }

    func testReducedMotionSwipeAxisDominanceAndVerticalPaging() {
        let swipe = ReaderPageTurnPolicy.ReducedMotionSwipe.self
        // 横向 1.2x 比例
        XCTAssertTrue(swipe.shouldBegin(translation: .zero, velocity: CGPoint(x: -120, y: 100), isVerticalPaging: false))
        XCTAssertFalse(swipe.shouldBegin(translation: .zero, velocity: CGPoint(x: -119, y: 100), isVerticalPaging: false))
        // 零速度时回落到位移比例
        XCTAssertTrue(swipe.shouldBegin(translation: CGPoint(x: 24, y: 20), velocity: .zero, isVerticalPaging: false))
        XCTAssertFalse(swipe.shouldBegin(translation: CGPoint(x: 20, y: 20), velocity: .zero, isVerticalPaging: false))
        // 纵向翻页模式（844pt 钳制阈值为 72pt）
        XCTAssertTrue(swipe.shouldBegin(translation: .zero, velocity: CGPoint(x: 100, y: -120), isVerticalPaging: true))
        XCTAssertFalse(swipe.shouldBegin(translation: .zero, velocity: CGPoint(x: 100, y: -119), isVerticalPaging: true))
        XCTAssertEqual(swipe.decide(translation: CGPoint(x: 10, y: -70), velocity: .zero, axisLength: 844, isVerticalPaging: true), .none)
        XCTAssertEqual(swipe.decide(translation: CGPoint(x: 10, y: -72), velocity: .zero, axisLength: 844, isVerticalPaging: true), .next)
        XCTAssertEqual(swipe.decide(translation: CGPoint(x: 10, y: 72), velocity: .zero, axisLength: 844, isVerticalPaging: true), .previous)
        XCTAssertEqual(swipe.decide(translation: CGPoint(x: 10, y: -80), velocity: .zero, axisLength: 844, isVerticalPaging: true), .next)
        XCTAssertEqual(swipe.decide(translation: CGPoint(x: 70, y: -80), velocity: .zero, axisLength: 844, isVerticalPaging: true), .none)
        XCTAssertEqual(swipe.decide(translation: CGPoint(x: 10, y: 40), velocity: CGPoint(x: 0, y: 500), axisLength: 844, isVerticalPaging: true), .previous)
    }

    func testReducedMotionSwipeTrackerPreventsReversePullbackAndDoubleTrigger() {
        var tracker = ReaderPageTurnPolicy.ReducedMotionSwipe.Tracker()

        // 向左拉远后明确回拖抬手 -> 取消
        tracker.begin(translation: CGPoint(x: -20, y: 0), isVerticalPaging: false)
        tracker.update(translation: CGPoint(x: -120, y: 0), isVerticalPaging: false)
        XCTAssertEqual(
            tracker.finish(translation: CGPoint(x: -65, y: 0), velocity: CGPoint(x: 300, y: 0), axisLength: 390, isVerticalPaging: false),
            .none
        )

        // 同一手势未重新 begin，再次 finish 不可重复翻页
        XCTAssertEqual(
            tracker.finish(translation: CGPoint(x: -120, y: 0), velocity: CGPoint(x: -600, y: 0), axisLength: 390, isVerticalPaging: false),
            .none
        )

        // 慢滑停住抬手带微小反向抖动 -> 仍正常翻页
        tracker.begin(translation: CGPoint(x: -10, y: 0), isVerticalPaging: false)
        XCTAssertEqual(
            tracker.finish(translation: CGPoint(x: -70, y: 0), velocity: CGPoint(x: 25, y: 0), axisLength: 390, isVerticalPaging: false),
            .next
        )

        // 先向左拉远再甩过原点到右侧 -> 阻止反向快滑误翻
        tracker.begin(translation: CGPoint(x: -10, y: 0), isVerticalPaging: false)
        tracker.update(translation: CGPoint(x: -120, y: 0), isVerticalPaging: false)
        XCTAssertEqual(
            tracker.finish(translation: CGPoint(x: 15, y: 0), velocity: CGPoint(x: 600, y: 0), axisLength: 390, isVerticalPaging: false),
            .none
        )

        // 起始轻微反向抖动（< 24pt）不影响正常反向快滑
        tracker.begin(translation: CGPoint(x: 6, y: 0), isVerticalPaging: false)
        XCTAssertEqual(
            tracker.finish(translation: CGPoint(x: -35, y: 0), velocity: CGPoint(x: -600, y: 0), axisLength: 390, isVerticalPaging: false),
            .next
        )

        // 取消/重置后状态干净
        tracker.begin(translation: CGPoint(x: -120, y: 0), isVerticalPaging: false)
        tracker.reset()
        XCTAssertEqual(tracker.maxPositiveExcursion, 0)
        XCTAssertEqual(tracker.maxNegativeExcursion, 0)
        XCTAssertFalse(tracker.hasTriggered)
    }

    // MARK: - Ordinary chapter boundary pan policy (6A)

    func testBoundaryChapterRequestMatrix() {
        struct Case {
            let translation: CGPoint
            let isVertical: Bool
            let currentPage: Int
            let pageCount: Int
            let hasPrev: Bool
            let hasNext: Bool
            let expected: ReaderPageTurnPolicy.BoundaryChapterRequest
            let label: String
        }
        let cases: [Case] = [
            // 末页横向阈值边界：-31.9 / -32 / -33
            .init(translation: CGPoint(x: -31.9, y: 0), isVertical: false, currentPage: 2, pageCount: 3, hasPrev: false, hasNext: false, expected: .none, label: "last horizontal below threshold"),
            .init(translation: CGPoint(x: -32, y: 0), isVertical: false, currentPage: 2, pageCount: 3, hasPrev: false, hasNext: false, expected: .nextChapter, label: "last horizontal exact threshold"),
            .init(translation: CGPoint(x: -33, y: 0), isVertical: false, currentPage: 2, pageCount: 3, hasPrev: false, hasNext: false, expected: .nextChapter, label: "last horizontal past threshold"),
            // 首页向右、上下平移首页向下、末页向上
            .init(translation: CGPoint(x: 32, y: 0), isVertical: false, currentPage: 0, pageCount: 3, hasPrev: false, hasNext: false, expected: .previousChapter, label: "first horizontal right"),
            .init(translation: CGPoint(x: 0, y: 32), isVertical: true, currentPage: 0, pageCount: 3, hasPrev: false, hasNext: false, expected: .previousChapter, label: "first vertical down"),
            .init(translation: CGPoint(x: 0, y: -32), isVertical: true, currentPage: 2, pageCount: 3, hasPrev: false, hasNext: false, expected: .nextChapter, label: "last vertical up"),
            // 两轴相等、反轴占优、中间页、已存在非空相邻页、空章、非有限值
            .init(translation: CGPoint(x: -32, y: 32), isVertical: false, currentPage: 2, pageCount: 3, hasPrev: false, hasNext: false, expected: .none, label: "equal axes"),
            .init(translation: CGPoint(x: -40, y: 50), isVertical: false, currentPage: 2, pageCount: 3, hasPrev: false, hasNext: false, expected: .none, label: "cross axis dominant"),
            .init(translation: CGPoint(x: -50, y: 0), isVertical: false, currentPage: 1, pageCount: 3, hasPrev: false, hasNext: false, expected: .none, label: "middle page forward"),
            .init(translation: CGPoint(x: 50, y: 0), isVertical: false, currentPage: 1, pageCount: 3, hasPrev: false, hasNext: false, expected: .none, label: "middle page backward"),
            .init(translation: CGPoint(x: -50, y: 0), isVertical: false, currentPage: 2, pageCount: 3, hasPrev: false, hasNext: true, expected: .none, label: "next non-empty cached"),
            .init(translation: CGPoint(x: 50, y: 0), isVertical: false, currentPage: 0, pageCount: 3, hasPrev: true, hasNext: false, expected: .none, label: "prev non-empty cached"),
            .init(translation: CGPoint(x: -50, y: 0), isVertical: false, currentPage: 0, pageCount: 0, hasPrev: false, hasNext: false, expected: .none, label: "empty chapter"),
            .init(translation: CGPoint(x: CGFloat.nan, y: 0), isVertical: false, currentPage: 0, pageCount: 1, hasPrev: false, hasNext: false, expected: .none, label: "nan translation"),
            .init(translation: CGPoint(x: -CGFloat.infinity, y: 0), isVertical: false, currentPage: 0, pageCount: 1, hasPrev: false, hasNext: false, expected: .none, label: "inf translation"),
            // 单页章根据方向只请求一侧
            .init(translation: CGPoint(x: -32, y: 0), isVertical: false, currentPage: 0, pageCount: 1, hasPrev: false, hasNext: false, expected: .nextChapter, label: "single page next"),
            .init(translation: CGPoint(x: 32, y: 0), isVertical: false, currentPage: 0, pageCount: 1, hasPrev: false, hasNext: false, expected: .previousChapter, label: "single page prev"),
        ]
        for testCase in cases {
            XCTAssertEqual(
                ReaderPageTurnPolicy.boundaryChapterRequest(
                    translation: testCase.translation,
                    isVerticalPaging: testCase.isVertical,
                    currentPage: testCase.currentPage,
                    pageCount: testCase.pageCount,
                    hasPreviousChapterPages: testCase.hasPrev,
                    hasNextChapterPages: testCase.hasNext
                ),
                testCase.expected,
                testCase.label
            )
        }
    }

    func testShouldBeginBoundaryPanDistinguishesNilEntryFromPresentEntry() {
        XCTAssertFalse(ReaderPageTurnPolicy.shouldBeginBoundaryPan(currentPage: 0, pageCount: 0, hasPreviousAdjacentEntry: false, hasNextAdjacentEntry: false))
        XCTAssertFalse(ReaderPageTurnPolicy.shouldBeginBoundaryPan(currentPage: 1, pageCount: 3, hasPreviousAdjacentEntry: false, hasNextAdjacentEntry: false))
        XCTAssertTrue(ReaderPageTurnPolicy.shouldBeginBoundaryPan(currentPage: 0, pageCount: 3, hasPreviousAdjacentEntry: false, hasNextAdjacentEntry: true))
        XCTAssertFalse(ReaderPageTurnPolicy.shouldBeginBoundaryPan(currentPage: 0, pageCount: 3, hasPreviousAdjacentEntry: true, hasNextAdjacentEntry: false))
        XCTAssertTrue(ReaderPageTurnPolicy.shouldBeginBoundaryPan(currentPage: 2, pageCount: 3, hasPreviousAdjacentEntry: true, hasNextAdjacentEntry: false))
        XCTAssertFalse(ReaderPageTurnPolicy.shouldBeginBoundaryPan(currentPage: 2, pageCount: 3, hasPreviousAdjacentEntry: false, hasNextAdjacentEntry: true))
        XCTAssertTrue(ReaderPageTurnPolicy.shouldBeginBoundaryPan(currentPage: 0, pageCount: 1, hasPreviousAdjacentEntry: true, hasNextAdjacentEntry: false))
        XCTAssertTrue(ReaderPageTurnPolicy.shouldBeginBoundaryPan(currentPage: 0, pageCount: 1, hasPreviousAdjacentEntry: false, hasNextAdjacentEntry: true))
        XCTAssertFalse(ReaderPageTurnPolicy.shouldBeginBoundaryPan(currentPage: 0, pageCount: 1, hasPreviousAdjacentEntry: true, hasNextAdjacentEntry: true))
    }

    // MARK: - Duplicate and stale SlideChapterLoad callbacks (6B)

    func testDuplicateAndStaleSlideChapterLoadCallbacksConsumeTurnsOnlyOnce() {
        var target = ReaderPageTurnPolicy.SlideTarget()
        for tap in 0..<3 { target.tap(1, at: Double(tap) * 0.08) }
        target.landed(1)

        let load = ReaderPageTurnPolicy.SlideChapterLoad()
        let first = ReaderPageTurnPolicy.SlideChapterLoad.Request(source: 0, turns: target)
        first.target = 1
        load.pending = first

        var resumed: [Int] = []
        load.finish(first, success: true)
        load.finish(first, success: true)
        load.landed(first, chapter: 1, page: 0, count: 2) { resumed.append($0.distance) }
        // 再次回调或迟到失败回调不得重复消费或触发 resume。
        load.finish(first, success: true)
        load.landed(first, chapter: 1, page: 0, count: 2) { resumed.append($0.distance) }
        XCTAssertEqual(resumed, [1])
        XCTAssertNil(load.pending)

        // 被新请求替换后，旧请求的成功/失败回调不得清除新请求。
        let oldRequest = ReaderPageTurnPolicy.SlideChapterLoad.Request(source: 0, turns: target)
        oldRequest.target = 1
        let replacement = ReaderPageTurnPolicy.SlideChapterLoad.Request(source: 0, turns: target)
        replacement.target = 2
        load.pending = replacement
        load.finish(oldRequest, success: false)
        load.landed(oldRequest, chapter: 1, page: 0, count: 2) { resumed.append($0.distance) }
        XCTAssertTrue(load.pending === replacement)
        XCTAssertEqual(resumed, [1])
    }
}
