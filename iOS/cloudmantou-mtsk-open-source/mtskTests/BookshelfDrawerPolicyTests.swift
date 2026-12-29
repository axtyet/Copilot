import CoreGraphics
import UIKit
import XCTest
@testable import mtsk

final class BookshelfDrawerPolicyTests: XCTestCase {
    @MainActor
    func testDockRemainsHiddenWhenOpenDrawerContentRefreshesOrRebinds() {
        let drawer = HomeDrawerMotionController()
        let visibility = drawer.dockVisibility
        let bar = UITabBar()
        visibility.attach(bar)
        visibility.setDrawerProgress(1)
        // 模拟书架异步刷新和 TabView 结构变化后的重新绑定。
        visibility.attach(bar)
        XCTAssertEqual(bar.alpha, 0)
        XCTAssertFalse(bar.isUserInteractionEnabled)
        XCTAssertTrue(bar.accessibilityElementsHidden)

        let replacement = UITabBar()
        visibility.attach(replacement)
        XCTAssertEqual(replacement.alpha, 0)
        XCTAssertFalse(replacement.isUserInteractionEnabled)
        XCTAssertTrue(replacement.accessibilityElementsHidden)
        visibility.setDrawerProgress(0.4)
        visibility.attach(replacement)
        XCTAssertEqual(replacement.alpha, 0.6, accuracy: 0.001)
        visibility.setDrawerProgress(0)
        XCTAssertEqual(replacement.alpha, 1)
        XCTAssertTrue(replacement.isUserInteractionEnabled)
        XCTAssertFalse(replacement.accessibilityElementsHidden)

        visibility.setDrawerProgress(1)
        visibility.setRouteVisible(false, animated: false)
        visibility.setDrawerProgress(0)
        visibility.attach(replacement)
        XCTAssertEqual(replacement.alpha, 0)
        XCTAssertFalse(replacement.isUserInteractionEnabled)
        XCTAssertTrue(replacement.accessibilityElementsHidden)
        visibility.setRouteVisible(true, animated: false)
        XCTAssertEqual(replacement.alpha, 1)
    }

    @MainActor
    func testDelayedAutoResumeRequiresSettledDrawerAtCompletion() async {
        let drawer = HomeDrawerMotionController()
        let busyPhases: [HomeDrawerMotionController.Phase] = [
            .dragging, .animating(open: true), .open, .animating(open: false)
        ]
        for phase in busyPhases {
            drawer.setPhase(.closed)
            XCTAssertTrue(drawer.isSettledClosed)
            // 查询由空闲态发起，主线程在查询完成前收到抽屉手势或动画事件。
            let delayedResult = Task { @MainActor in
                AutoResumeLastReadingPolicy.shouldResume(
                    isEnabled: true, isUITesting: false, hasPendingExternalNavigation: false,
                    hasActiveRoute: !drawer.isSettledClosed
                )
            }
            drawer.setPhase(phase)
            let mayResume = await delayedResult.value
            XCTAssertFalse(mayResume)
        }
        drawer.setPhase(.closed)
        XCTAssertTrue(drawer.isSettledClosed)
    }

    func testProgressFollowsOffsetRatioWithinMenuWidth() {
        XCTAssertEqual(BookshelfDrawerPolicy.progress(offset: 0, menuWidth: 200), 0)
        XCTAssertEqual(BookshelfDrawerPolicy.progress(offset: 100, menuWidth: 200), 0.5, accuracy: 0.0001)
        XCTAssertEqual(BookshelfDrawerPolicy.progress(offset: 200, menuWidth: 200), 1)
    }

    func testProgressClampsOutOfRangeOffsets() {
        XCTAssertEqual(BookshelfDrawerPolicy.progress(offset: -30, menuWidth: 200), 0)
        XCTAssertEqual(BookshelfDrawerPolicy.progress(offset: 260, menuWidth: 200), 1)
    }

    func testProgressIsZeroBeforeMenuWidthIsReady() {
        XCTAssertEqual(BookshelfDrawerPolicy.progress(offset: 120, menuWidth: 0), 0)
    }

    /// 起点门控（与方向锁定分开）：书架整页可起手；其余首页只有非保留区或左缘 40pt 内可起手，
    /// 保留区（横向列表、图表等）上的右滑留给控件本身；抽屉已打开时任意位置都能拖回。
    func testHomeSwipeAllowsCenterAndPreservesInteractiveRegionsOutsideShelf() {
        XCTAssertTrue(BookshelfDrawerPolicy.allowsHorizontalDragStart(
            page: .bookshelf, drawerOffset: 0, startX: 190, inReservedArea: true
        ))
        for page in [HomeMode.discover, .recommend, .stats, .settings] {
            XCTAssertTrue(BookshelfDrawerPolicy.allowsHorizontalDragStart(
                page: page, drawerOffset: 0, startX: 190, inReservedArea: false
            ))
            XCTAssertFalse(BookshelfDrawerPolicy.allowsHorizontalDragStart(
                page: page, drawerOffset: 0, startX: 190, inReservedArea: true
            ))
            XCTAssertTrue(BookshelfDrawerPolicy.allowsHorizontalDragStart(
                page: page, drawerOffset: 0, startX: 40, inReservedArea: true
            ))
            XCTAssertTrue(BookshelfDrawerPolicy.allowsHorizontalDragStart(
                page: page, drawerOffset: 120, startX: 280, inReservedArea: true
            ))
        }
    }

    func testClassifyDrawerDragPreservesScrollingAndBookRowActions() {
        XCTAssertEqual(
            BookshelfDrawerPolicy.classifyDrawerDrag(
                drawerOffset: 0,
                translation: CGSize(width: 40, height: 60),
                isBlockingDrawer: false
            ),
            .vertical
        )
        XCTAssertEqual(
            BookshelfDrawerPolicy.classifyDrawerDrag(
                drawerOffset: 0,
                translation: CGSize(width: 40, height: 0),
                isBlockingDrawer: false
            ),
            .horizontal
        )
        XCTAssertEqual(
            BookshelfDrawerPolicy.classifyDrawerDrag(
                drawerOffset: 0,
                translation: CGSize(width: -40, height: 0),
                isBlockingDrawer: false
            ),
            .vertical
        )
        XCTAssertEqual(
            BookshelfDrawerPolicy.classifyDrawerDrag(
                drawerOffset: 0,
                translation: CGSize(width: 40, height: 0),
                isBlockingDrawer: true
            ),
            .vertical
        )
        XCTAssertEqual(
            BookshelfDrawerPolicy.classifyDrawerDrag(
                drawerOffset: 200,
                translation: CGSize(width: -40, height: 0),
                isBlockingDrawer: false
            ),
            .horizontal
        )
    }

    /// 方向锁定只依据位移与阻塞门；起点策略由 `allowsHorizontalDragStart` 承担（见上一个用例）。
    /// 两个阶段相互独立：抽屉关闭时任意位置起手都能右滑拉出，只有落在横向滚动区等保留区域才由起点门控拦下，
    /// 因此这里不再接收 `startX`，也不断言「非左缘一律拒绝」。
    func testClassifyDrawerDragLocksDirectionAndRespectsGate() {
        // 关闭状态：右滑主导且纵向分量不大 → 横向。
        XCTAssertEqual(
            BookshelfDrawerPolicy.classifyDrawerDrag(
                drawerOffset: 0, translation: CGSize(width: 24, height: 8), isBlockingDrawer: false
            ),
            .horizontal
        )
        // 关闭状态左滑留给书籍行原生操作。
        XCTAssertEqual(
            BookshelfDrawerPolicy.classifyDrawerDrag(
                drawerOffset: 0, translation: CGSize(width: -24, height: 8), isBlockingDrawer: false
            ),
            .vertical
        )
        // 纵向主导：让给滚动视图。
        XCTAssertEqual(
            BookshelfDrawerPolicy.classifyDrawerDrag(
                drawerOffset: 0, translation: CGSize(width: 12, height: 12), isBlockingDrawer: false
            ),
            .vertical
        )
        // 位移不足最小判定距离：方向未定。
        XCTAssertEqual(
            BookshelfDrawerPolicy.classifyDrawerDrag(
                drawerOffset: 0, translation: CGSize(width: 6, height: 2), isBlockingDrawer: false
            ),
            .undecided
        )
        // 书籍行展开或正在左滑：整次触摸都不拉起抽屉。
        XCTAssertEqual(
            BookshelfDrawerPolicy.classifyDrawerDrag(
                drawerOffset: 0, translation: CGSize(width: 40, height: 2), isBlockingDrawer: true
            ),
            .vertical
        )
        // 已打开：只有左滑能收回，右滑不响应。
        XCTAssertEqual(
            BookshelfDrawerPolicy.classifyDrawerDrag(
                drawerOffset: 200, translation: CGSize(width: -24, height: 4), isBlockingDrawer: false
            ),
            .horizontal
        )
        XCTAssertEqual(
            BookshelfDrawerPolicy.classifyDrawerDrag(
                drawerOffset: 200, translation: CGSize(width: 24, height: 4), isBlockingDrawer: false
            ),
            .vertical
        )
    }

    func testTargetSettlesToEndpointByDistanceOrFlick() {
        let width: CGFloat = 320
        // 关闭状态：拖过 30%（96pt）松手即打开；未过则收回。
        XCTAssertEqual(BookshelfDrawerPolicy.target(width: width, start: 0, translation: 100, predicted: 100), width)
        XCTAssertEqual(BookshelfDrawerPolicy.target(width: width, start: 0, translation: 90, predicted: 90), 0)
        // 快速甩动：至少拖出 15%（48pt）且预测位移过 60%（192pt）才打开。
        XCTAssertEqual(BookshelfDrawerPolicy.target(width: width, start: 0, translation: 50, predicted: 200), width)
        XCTAssertEqual(BookshelfDrawerPolicy.target(width: width, start: 0, translation: 40, predicted: 300), 0)
        // 已打开：往回拖过 30% 关闭；不够则弹回；反向甩动同理。
        XCTAssertEqual(BookshelfDrawerPolicy.target(width: width, start: width, translation: -100, predicted: -100), 0)
        XCTAssertEqual(BookshelfDrawerPolicy.target(width: width, start: width, translation: -50, predicted: -50), width)
        XCTAssertEqual(BookshelfDrawerPolicy.target(width: width, start: width, translation: -50, predicted: -200), 0)
        XCTAssertEqual(BookshelfDrawerPolicy.target(width: width, start: width, translation: -40, predicted: -300), width)
        // 宽度未就绪时始终收起。
        XCTAssertEqual(BookshelfDrawerPolicy.target(width: 0, start: 0, translation: 100, predicted: 100), 0)
    }

    func testRightSwipeActionFollowsVisibleNavigationOrder() {
        let defaultOrder: [HomeMode] = [.bookshelf, .discover, .stats, .settings]
        XCTAssertEqual(BookshelfDrawerPolicy.rightSwipeAction(currentPage: .settings, orderedPages: defaultOrder), .stepBack(to: .stats))
        XCTAssertEqual(BookshelfDrawerPolicy.rightSwipeAction(currentPage: .stats, orderedPages: defaultOrder), .stepBack(to: .discover))
        XCTAssertEqual(BookshelfDrawerPolicy.rightSwipeAction(currentPage: .discover, orderedPages: defaultOrder), .stepBack(to: .bookshelf))
        XCTAssertEqual(BookshelfDrawerPolicy.rightSwipeAction(currentPage: .bookshelf, orderedPages: defaultOrder), .openDrawer)

        let hiddenStatsOrder: [HomeMode] = [.bookshelf, .discover, .settings]
        XCTAssertEqual(BookshelfDrawerPolicy.rightSwipeAction(currentPage: .settings, orderedPages: hiddenStatsOrder), .stepBack(to: .discover))
        XCTAssertEqual(BookshelfDrawerPolicy.rightSwipeAction(currentPage: .discover, orderedPages: hiddenStatsOrder), .stepBack(to: .bookshelf))
        XCTAssertEqual(BookshelfDrawerPolicy.rightSwipeAction(currentPage: .bookshelf, orderedPages: hiddenStatsOrder), .openDrawer)

        let reordered: [HomeMode] = [.discover, .bookshelf, .stats]
        XCTAssertEqual(BookshelfDrawerPolicy.rightSwipeAction(currentPage: .stats, orderedPages: reordered), .stepBack(to: .bookshelf))
        XCTAssertEqual(BookshelfDrawerPolicy.rightSwipeAction(currentPage: .bookshelf, orderedPages: reordered), .stepBack(to: .discover))
        XCTAssertEqual(BookshelfDrawerPolicy.rightSwipeAction(currentPage: .discover, orderedPages: reordered), .openDrawer)

        let legacyOrder: [HomeMode] = [.bookshelf, .discover]
        XCTAssertEqual(BookshelfDrawerPolicy.rightSwipeAction(currentPage: .discover, orderedPages: legacyOrder), .stepBack(to: .bookshelf))
        XCTAssertEqual(BookshelfDrawerPolicy.rightSwipeAction(currentPage: .bookshelf, orderedPages: legacyOrder), .openDrawer)
    }

    func testShouldCommitStepBackMatchesDistanceAndFlickThresholds() {
        XCTAssertTrue(BookshelfDrawerPolicy.shouldCommitStepBack(pageWidth: 400, translation: 88, predicted: 88))
        XCTAssertTrue(BookshelfDrawerPolicy.shouldCommitStepBack(pageWidth: 400, translation: 32, predicted: 110))
        XCTAssertFalse(BookshelfDrawerPolicy.shouldCommitStepBack(pageWidth: 400, translation: 18, predicted: 150))
        XCTAssertFalse(BookshelfDrawerPolicy.shouldCommitStepBack(pageWidth: 400, translation: 45, predicted: 70))
        XCTAssertFalse(BookshelfDrawerPolicy.shouldCommitStepBack(pageWidth: 400, translation: -20, predicted: -100))
    }

    func testHorizontalScrollerClassificationExcludesVerticalScrollers() {
        // 发现页横向频道栏 / 横向书单：宽溢出、高贴合。
        XCTAssertTrue(
            BookshelfDrawerPolicy.isHorizontalScroller(
                contentSize: CGSize(width: 900, height: 44), boundsSize: CGSize(width: 390, height: 44)
            )
        )
        // 像素取整误差仍算横向滚动区。
        XCTAssertTrue(
            BookshelfDrawerPolicy.isHorizontalScroller(
                contentSize: CGSize(width: 900, height: 44.4), boundsSize: CGSize(width: 390, height: 44)
            )
        )
        // 内容未溢出：不构成横向滚动区，抽屉照常从上面起手。
        XCTAssertFalse(
            BookshelfDrawerPolicy.isHorizontalScroller(
                contentSize: CGSize(width: 300, height: 44), boundsSize: CGSize(width: 390, height: 44)
            )
        )
        // 纵向主滚动页：即使宽度略有溢出也不算横向滚动区。
        XCTAssertFalse(
            BookshelfDrawerPolicy.isHorizontalScroller(
                contentSize: CGSize(width: 420, height: 2000), boundsSize: CGSize(width: 390, height: 800)
            )
        )
        // 抽屉自身的纵向菜单。
        XCTAssertFalse(
            BookshelfDrawerPolicy.isHorizontalScroller(
                contentSize: CGSize(width: 300, height: 900), boundsSize: CGSize(width: 300, height: 700)
            )
        )
        // 尚未布局。
        XCTAssertFalse(BookshelfDrawerPolicy.isHorizontalScroller(contentSize: .zero, boundsSize: .zero))
    }

    func testSpringPhysicsCalculationAndVelocityClamping() {
        let omega = 2.0 * Double.pi / 0.34
        let physics = BookshelfDrawerPolicy.springPhysics(
            response: 0.34,
            dampingFraction: 0.88,
            currentOffset: 120,
            targetOffset: 320,
            velocityX: 800
        )
        XCTAssertEqual(Double(physics.stiffness), omega * omega, accuracy: 0.01)
        XCTAssertEqual(Double(physics.damping), 2.0 * 0.88 * omega, accuracy: 0.01)
        XCTAssertEqual(Double(physics.normalizedInitialVelocity), 4.0, accuracy: 0.001)

        // 反向甩动保留负向初速度。
        let reverse = BookshelfDrawerPolicy.springPhysics(
            response: 0.28,
            dampingFraction: 1.0,
            currentOffset: 200,
            targetOffset: 0,
            velocityX: -600
        )
        XCTAssertEqual(Double(reverse.normalizedInitialVelocity), 3.0, accuracy: 0.001)

        // 极速甩动限幅在 [-18, 18]。
        let clamped = BookshelfDrawerPolicy.springPhysics(
            response: 0.34,
            dampingFraction: 0.96,
            currentOffset: 310,
            targetOffset: 320,
            velocityX: 5000
        )
        XCTAssertEqual(Double(clamped.normalizedInitialVelocity), 18.0, accuracy: 0.001)

        // 剩余距离极小时初速度归零。
        let settled = BookshelfDrawerPolicy.springPhysics(
            response: 0.34,
            dampingFraction: 0.88,
            currentOffset: 319.6,
            targetOffset: 320,
            velocityX: 900
        )
        XCTAssertEqual(Double(settled.normalizedInitialVelocity), 0.0, accuracy: 0.001)
    }
}
