import CoreGraphics
import XCTest
@testable import mtsk

final class CatalogSwipeDismissPolicyTests: XCTestCase {
    func testShouldBeginAcceptsClearRightwardSwipe() {
        XCTAssertTrue(
            CatalogSwipeDismissPolicy.shouldBegin(
                translation: CGPoint(x: 18, y: 4),
                velocity: CGPoint(x: 420, y: 20)
            )
        )
        // translation 尚未累计时回退 velocity
        XCTAssertTrue(
            CatalogSwipeDismissPolicy.shouldBegin(
                translation: .zero,
                velocity: CGPoint(x: 360, y: -40)
            )
        )
    }

    func testShouldBeginRejectsVerticalScrollAndLeftwardSwipe() {
        // 纵向滚动
        XCTAssertFalse(
            CatalogSwipeDismissPolicy.shouldBegin(
                translation: CGPoint(x: 10, y: 30),
                velocity: CGPoint(x: 80, y: 500)
            )
        )
        // 右往左（如书签/笔记左滑删除）
        XCTAssertFalse(
            CatalogSwipeDismissPolicy.shouldBegin(
                translation: CGPoint(x: -24, y: 2),
                velocity: CGPoint(x: -480, y: 10)
            )
        )
        // 明显斜向拖动
        XCTAssertFalse(
            CatalogSwipeDismissPolicy.shouldBegin(
                translation: CGPoint(x: 20, y: 18),
                velocity: CGPoint(x: 200, y: 180)
            )
        )
        // 横向滚动容器冲突时让行
        XCTAssertFalse(
            CatalogSwipeDismissPolicy.shouldBegin(
                translation: CGPoint(x: 28, y: 0),
                velocity: CGPoint(x: 500, y: 0),
                hasHorizontalScrollConflict: true
            )
        )
    }

    func testClampedOffsetAndScrimOpacity() {
        XCTAssertEqual(CatalogSwipeDismissPolicy.clampedOffset(translationX: -20, containerWidth: 390), 0)
        XCTAssertEqual(CatalogSwipeDismissPolicy.clampedOffset(translationX: 120, containerWidth: 390), 120)
        XCTAssertEqual(CatalogSwipeDismissPolicy.clampedOffset(translationX: 500, containerWidth: 390), 390)

        XCTAssertEqual(CatalogSwipeDismissPolicy.scrimOpacity(for: 0, containerWidth: 390), 0)
        let midOpacity = CatalogSwipeDismissPolicy.scrimOpacity(for: 195, containerWidth: 390)
        XCTAssertEqual(midOpacity, Double(CatalogSwipeDismissPolicy.maxScrimOpacity) * 0.5, accuracy: 0.0001)
        XCTAssertEqual(CatalogSwipeDismissPolicy.scrimOpacity(for: 390, containerWidth: 390), 0, accuracy: 0.0001)
    }

    func testShouldCompleteDismissThresholdFlickAndCancel() {
        let width: CGFloat = 390
        // 达到位移阈值（390 * 0.28 = 109.2）
        XCTAssertTrue(
            CatalogSwipeDismissPolicy.shouldCompleteDismiss(
                translationX: 112,
                velocityX: 40,
                containerWidth: width
            )
        )
        // 未达位移阈值且慢速松手：回弹取消
        XCTAssertFalse(
            CatalogSwipeDismissPolicy.shouldCompleteDismiss(
                translationX: 60,
                velocityX: 120,
                containerWidth: width
            )
        )
        // 快速右甩
        XCTAssertTrue(
            CatalogSwipeDismissPolicy.shouldCompleteDismiss(
                translationX: 30,
                velocityX: 720,
                containerWidth: width
            )
        )
        // 已拉过阈值但松手前明显向左回拉：取消退出
        XCTAssertFalse(
            CatalogSwipeDismissPolicy.shouldCompleteDismiss(
                translationX: 160,
                velocityX: -220,
                containerWidth: width
            )
        )
    }

    func testDismissThresholdClampsForSmallAndLargeScreens() {
        // 小屏不低于 88
        XCTAssertEqual(CatalogSwipeDismissPolicy.dismissThreshold(for: 280), 88)
        // iPad 不高于 140
        XCTAssertEqual(CatalogSwipeDismissPolicy.dismissThreshold(for: 1024), 140)
    }

    func testInteractiveSwipeIsFixedToRightAndAllowsLeftEdgeOnBookmarksNotes() {
        // 唯一固定从左往右滑返回：第一行、章节列表正文及书签/笔记左边缘热区均允许 .right
        XCTAssertTrue(
            CatalogSwipeDismissPolicy.shouldBegin(
                translation: CGPoint(x: 22, y: 4),
                velocity: CGPoint(x: 420, y: 10),
                direction: .right,
                origin: .chapterListBody
            )
        )
        XCTAssertTrue(
            CatalogSwipeDismissPolicy.shouldBegin(
                translation: CGPoint(x: 22, y: 4),
                velocity: CGPoint(x: 420, y: 10),
                direction: .right,
                origin: .headerDragZone
            )
        )
        XCTAssertTrue(
            CatalogSwipeDismissPolicy.shouldBegin(
                translation: CGPoint(x: 22, y: 4),
                velocity: CGPoint(x: 420, y: 10),
                direction: .right,
                origin: .leftEdgeReturn
            )
        )
        XCTAssertFalse(
            CatalogSwipeDismissPolicy.shouldBegin(
                translation: CGPoint(x: -22, y: 2),
                velocity: CGPoint(x: -420, y: 10),
                direction: .right,
                origin: .chapterListBody
            )
        )

        // 主题自定义方向 .left / .down / .up 不再接收交互手势（仅用于打开/点击返回动画）
        XCTAssertFalse(
            CatalogSwipeDismissPolicy.shouldBegin(
                translation: CGPoint(x: -24, y: 3),
                velocity: CGPoint(x: -360, y: 12),
                direction: .left,
                origin: .headerDragZone
            )
        )
        XCTAssertFalse(
            CatalogSwipeDismissPolicy.shouldBegin(
                translation: CGPoint(x: 3, y: 24),
                velocity: CGPoint(x: 10, y: 420),
                direction: .down,
                origin: .headerDragZone
            )
        )
        XCTAssertFalse(
            CatalogSwipeDismissPolicy.shouldBegin(
                translation: CGPoint(x: 2, y: -24),
                velocity: CGPoint(x: 8, y: -380),
                direction: .up,
                origin: .headerDragZone
            )
        )
        XCTAssertEqual(CatalogSwipeDismissPolicy.interactiveSwipeDirection, .right)
    }

    func testBookmarkAndNoteRowsAndExcludedControlsNeverStartDismissInAnyDirection() {
        let directions = ReaderCatalogDismissDirection.allCases
        let vectors: [(ReaderCatalogDismissDirection, CGPoint, CGPoint)] = [
            (.right, CGPoint(x: 30, y: 0), CGPoint(x: 500, y: 0)),
            (.left, CGPoint(x: -30, y: 0), CGPoint(x: -500, y: 0)),
            (.down, CGPoint(x: 0, y: 30), CGPoint(x: 0, y: 500)),
            (.up, CGPoint(x: 0, y: -30), CGPoint(x: 0, y: -500))
        ]
        XCTAssertEqual(directions.count, vectors.count)

        for (direction, translation, velocity) in vectors {
            // C3: 书签/笔记行区域永不接管（保留系统左滑行操作与右滑收行）
            XCTAssertFalse(
                CatalogSwipeDismissPolicy.allowsGestureStart(direction: direction, origin: .bookmarkOrNoteRow),
                "Bookmark/note rows must never start dismiss for \(direction)"
            )
            XCTAssertFalse(
                CatalogSwipeDismissPolicy.shouldBegin(
                    translation: translation,
                    velocity: velocity,
                    direction: direction,
                    origin: .bookmarkOrNoteRow
                )
            )
            // 按钮/搜索输入框/未选分段优先
            XCTAssertFalse(
                CatalogSwipeDismissPolicy.shouldBegin(
                    translation: translation,
                    velocity: velocity,
                    direction: direction,
                    origin: .excludedControl
                )
            )
            // 系统弹窗在场时暂停全部目录手势
            XCTAssertFalse(
                CatalogSwipeDismissPolicy.shouldBegin(
                    translation: translation,
                    velocity: velocity,
                    direction: direction,
                    origin: .headerDragZone,
                    isGesturePaused: true
                )
            )
        }
    }

    func testRefreshAndHorizontalScrollConflictsYieldAppropriately() {
        // 下拉刷新状态不阻塞固定右滑返回
        XCTAssertTrue(
            CatalogSwipeDismissPolicy.shouldBegin(
                translation: CGPoint(x: 32, y: 0),
                velocity: CGPoint(x: 400, y: 0),
                direction: .right,
                origin: .chapterListBody,
                hasVerticalRefreshConflict: true
            )
        )

        // 横向滚动冲突时让行
        XCTAssertFalse(
            CatalogSwipeDismissPolicy.shouldBegin(
                translation: CGPoint(x: 32, y: 0),
                velocity: CGPoint(x: 400, y: 0),
                direction: .right,
                origin: .chapterListBody,
                hasHorizontalScrollConflict: true
            )
        )
        XCTAssertFalse(
            CatalogSwipeDismissPolicy.shouldBegin(
                translation: CGPoint(x: 32, y: 0),
                velocity: CGPoint(x: 400, y: 0),
                direction: .right,
                origin: .leftEdgeReturn,
                hasHorizontalScrollConflict: true
            )
        )
    }

    func testFourDirectionProgressDismissedTranslationAndEdgeShadow() {
        let size = CGSize(width: 390, height: 844)

        XCTAssertEqual(CatalogSwipeDismissPolicy.dismissedTranslation(for: size, direction: .right), CGPoint(x: 390, y: 0))
        XCTAssertEqual(CatalogSwipeDismissPolicy.dismissedTranslation(for: size, direction: .left), CGPoint(x: -390, y: 0))
        XCTAssertEqual(CatalogSwipeDismissPolicy.dismissedTranslation(for: size, direction: .down), CGPoint(x: 0, y: 844))
        XCTAssertEqual(CatalogSwipeDismissPolicy.dismissedTranslation(for: size, direction: .up), CGPoint(x: 0, y: -844))

        XCTAssertEqual(CatalogSwipeDismissPolicy.edgeShadowOffset(for: .right), CGSize(width: -6, height: 0))
        XCTAssertEqual(CatalogSwipeDismissPolicy.edgeShadowOffset(for: .left), CGSize(width: 6, height: 0))
        XCTAssertEqual(CatalogSwipeDismissPolicy.edgeShadowOffset(for: .down), CGSize(width: 0, height: -6))
        XCTAssertEqual(CatalogSwipeDismissPolicy.edgeShadowOffset(for: .up), CGSize(width: 0, height: 6))

        // 各方向进度严格限制在 0...1，反向拖动钳制为 0
        XCTAssertEqual(CatalogSwipeDismissPolicy.progress(for: CGPoint(x: 195, y: 0), containerSize: size, direction: .right), 0.5, accuracy: 0.0001)
        XCTAssertEqual(CatalogSwipeDismissPolicy.progress(for: CGPoint(x: -50, y: 0), containerSize: size, direction: .right), 0, accuracy: 0.0001)
        XCTAssertEqual(CatalogSwipeDismissPolicy.progress(for: CGPoint(x: -195, y: 0), containerSize: size, direction: .left), 0.5, accuracy: 0.0001)
        XCTAssertEqual(CatalogSwipeDismissPolicy.progress(for: CGPoint(x: 0, y: 422), containerSize: size, direction: .down), 0.5, accuracy: 0.0001)
        XCTAssertEqual(CatalogSwipeDismissPolicy.progress(for: CGPoint(x: 0, y: -422), containerSize: size, direction: .up), 0.5, accuracy: 0.0001)
        XCTAssertEqual(CatalogSwipeDismissPolicy.progress(for: CGPoint(x: 0, y: -1200), containerSize: size, direction: .up), 1.0, accuracy: 0.0001)

        // 暗色遮罩按 10.5% -> 0 线性衰减
        XCTAssertEqual(CatalogSwipeDismissPolicy.maxScrimOpacity, 0.105, accuracy: 0.0001)
        XCTAssertEqual(CatalogSwipeDismissPolicy.scrimOpacity(forProgress: 0), 0.105, accuracy: 0.0001)
        XCTAssertEqual(CatalogSwipeDismissPolicy.scrimOpacity(forProgress: 0.5), 0.0525, accuracy: 0.0001)
        XCTAssertEqual(CatalogSwipeDismissPolicy.scrimOpacity(forProgress: 1), 0, accuracy: 0.0001)
    }

    func testUpwardDismissReducesThresholdByAvailableHeaderTravel() {
        let size = CGSize(width: 390, height: 844)
        let rightThreshold = CatalogSwipeDismissPolicy.dismissThreshold(for: size, direction: .right)
        let upwardThreshold = CatalogSwipeDismissPolicy.dismissThreshold(
            for: size,
            direction: .up,
            availableUpwardTravel: 80
        )

        XCTAssertLessThan(upwardThreshold, rightThreshold)
        XCTAssertEqual(upwardThreshold, 44, accuracy: 0.0001)
        // 极窄顶部行程钳制不低于 28pt，极大顶部行程钳制不高于 64pt
        XCTAssertEqual(
            CatalogSwipeDismissPolicy.dismissThreshold(for: size, direction: .up, availableUpwardTravel: 20),
            CatalogSwipeDismissPolicy.minUpwardDismissDistance
        )
        XCTAssertEqual(
            CatalogSwipeDismissPolicy.dismissThreshold(for: size, direction: .up, availableUpwardTravel: 200),
            CatalogSwipeDismissPolicy.maxUpwardDismissDistance
        )

        // 从第一行上滑 48pt 即可完成退出，18pt 慢速松手则回弹取消
        XCTAssertTrue(
            CatalogSwipeDismissPolicy.shouldCompleteDismiss(
                translation: CGPoint(x: 0, y: -48),
                velocity: CGPoint(x: 0, y: -40),
                containerSize: size,
                direction: .up,
                availableUpwardTravel: 80
            )
        )
        XCTAssertFalse(
            CatalogSwipeDismissPolicy.shouldCompleteDismiss(
                translation: CGPoint(x: 0, y: -18),
                velocity: CGPoint(x: 0, y: -50),
                containerSize: size,
                direction: .up,
                availableUpwardTravel: 80
            )
        )
    }

    func testFourDirectionVelocityFlickAndReverseDragCancellation() {
        let size = CGSize(width: 390, height: 844)

        // 向左快速甩出完成；明显向右回拉即使位移过阈值也取消
        XCTAssertTrue(
            CatalogSwipeDismissPolicy.shouldCompleteDismiss(
                translation: CGPoint(x: -28, y: 0),
                velocity: CGPoint(x: -740, y: 0),
                containerSize: size,
                direction: .left
            )
        )
        XCTAssertFalse(
            CatalogSwipeDismissPolicy.shouldCompleteDismiss(
                translation: CGPoint(x: -180, y: 0),
                velocity: CGPoint(x: 240, y: 0),
                containerSize: size,
                direction: .left
            )
        )

        // 向下快速甩出完成；明显向上回拉即使位移过阈值也取消
        XCTAssertTrue(
            CatalogSwipeDismissPolicy.shouldCompleteDismiss(
                translation: CGPoint(x: 0, y: 30),
                velocity: CGPoint(x: 0, y: 780),
                containerSize: size,
                direction: .down
            )
        )
        XCTAssertFalse(
            CatalogSwipeDismissPolicy.shouldCompleteDismiss(
                translation: CGPoint(x: 0, y: 200),
                velocity: CGPoint(x: 0, y: -260),
                containerSize: size,
                direction: .down
            )
        )

        // 向上快速轻甩完成；明显向下回拉取消
        XCTAssertTrue(
            CatalogSwipeDismissPolicy.shouldCompleteDismiss(
                translation: CGPoint(x: 0, y: -18),
                velocity: CGPoint(x: 0, y: -720),
                containerSize: size,
                direction: .up,
                availableUpwardTravel: 80
            )
        )
        XCTAssertFalse(
            CatalogSwipeDismissPolicy.shouldCompleteDismiss(
                translation: CGPoint(x: 0, y: -60),
                velocity: CGPoint(x: 0, y: 220),
                containerSize: size,
                direction: .up,
                availableUpwardTravel: 80
            )
        )

        // continueAnimation 时长因子在边界内，快速甩出进一步缩短
        let slowFactor = CatalogSwipeDismissPolicy.completionDurationFactor(currentFraction: 0.3, axialVelocity: 100)
        let fastFactor = CatalogSwipeDismissPolicy.completionDurationFactor(currentFraction: 0.3, axialVelocity: 900)
        XCTAssertGreaterThan(slowFactor, fastFactor)
        XCTAssertGreaterThanOrEqual(fastFactor, 0.30)
        XCTAssertLessThanOrEqual(slowFactor, 1.0)
        XCTAssertGreaterThanOrEqual(CatalogSwipeDismissPolicy.cancelDurationFactor(currentFraction: 0.0), 0.30)
        XCTAssertLessThanOrEqual(CatalogSwipeDismissPolicy.cancelDurationFactor(currentFraction: 1.0), 1.0)
    }
}
