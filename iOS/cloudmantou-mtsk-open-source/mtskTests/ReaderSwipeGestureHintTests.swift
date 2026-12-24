import CoreGraphics
import XCTest
@testable import mtsk

final class ReaderSwipeGestureHintTests: XCTestCase {
    func testSwipeHintDefaultsToEnabled() {
        let suiteName = "ReaderSwipeGestureHintTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Failed to create isolated UserDefaults suite")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertTrue(ReaderSwipeGestureConfiguration.isSwipeHintEnabled(defaults: defaults))

        defaults.set(false, forKey: ReaderSwipeGestureConfiguration.hintEnabledStorageKey)
        XCTAssertFalse(ReaderSwipeGestureConfiguration.isSwipeHintEnabled(defaults: defaults))

        defaults.set(true, forKey: ReaderSwipeGestureConfiguration.hintEnabledStorageKey)
        XCTAssertTrue(ReaderSwipeGestureConfiguration.isSwipeHintEnabled(defaults: defaults))
    }

    func testDynamicTitlesMatchActualRuntimeActions() {
        let dayUnbookmarked = ReaderSwipeActionContext(
            isBookmarked: false,
            isDarkMode: false,
            isMenuVisible: false,
            willPauseReadAloud: false,
            isReadAloudActive: false
        )
        XCTAssertEqual(ReaderSwipeGestureAction.toggleBookmark.dynamicTitle(in: dayUnbookmarked), "添加书签")
        XCTAssertEqual(ReaderSwipeGestureAction.toggleNightMode.dynamicTitle(in: dayUnbookmarked), "切换夜间模式")
        XCTAssertEqual(ReaderSwipeGestureAction.toggleMenu.dynamicTitle(in: dayUnbookmarked), "展开菜单")
        XCTAssertEqual(ReaderSwipeGestureAction.toggleReadAloud.dynamicTitle(in: dayUnbookmarked), "开始朗读")
        XCTAssertEqual(ReaderSwipeGestureAction.exitReader.dynamicTitle(in: dayUnbookmarked), "退出阅读")
        XCTAssertEqual(ReaderSwipeGestureAction.openCatalog.dynamicTitle(in: dayUnbookmarked), "打开目录")
        XCTAssertEqual(ReaderSwipeGestureAction.openSourceSwitch.dynamicTitle(in: dayUnbookmarked), "换源")

        let nightBookmarkedMenuOpen = ReaderSwipeActionContext(
            isBookmarked: true,
            isDarkMode: true,
            isMenuVisible: true,
            willPauseReadAloud: true,
            isReadAloudActive: true
        )
        XCTAssertEqual(ReaderSwipeGestureAction.toggleBookmark.dynamicTitle(in: nightBookmarkedMenuOpen), "删除书签")
        XCTAssertEqual(ReaderSwipeGestureAction.toggleNightMode.dynamicTitle(in: nightBookmarkedMenuOpen), "切换日间模式")
        XCTAssertEqual(ReaderSwipeGestureAction.toggleMenu.dynamicTitle(in: nightBookmarkedMenuOpen), "收起菜单")
        XCTAssertEqual(ReaderSwipeGestureAction.toggleReadAloud.dynamicTitle(in: nightBookmarkedMenuOpen), "暂停朗读")

        let onlineListening = ReaderSwipeActionContext(
            willPauseReadAloud: false,
            isReadAloudActive: true
        )
        XCTAssertEqual(ReaderSwipeGestureAction.toggleReadAloud.dynamicTitle(in: onlineListening), "打开听书")
    }

    func testCustomSwipeLiveHintProgressArmingAndCancel() {
        let config = ReaderSwipeGestureConfiguration(
            up: .exitReader,
            down: .toggleBookmark,
            left: .openSourceSwitch,
            right: .openCatalog
        )
        let unbookmarked = ReaderSwipeActionContext(isBookmarked: false)
        let bookmarked = ReaderSwipeActionContext(isBookmarked: true)

        // 下滑未达阈值：渐入，未 armed
        let partialDown = ReaderSwipeGesturePolicy.liveHintState(
            lockedDirection: .down,
            translation: CGPoint(x: 4, y: 28),
            configuration: config
        )
        XCTAssertNotNil(partialDown)
        XCTAssertEqual(partialDown?.progress ?? -1, 0.5, accuracy: 0.01)
        XCTAssertEqual(partialDown?.isArmed, false)
        XCTAssertEqual(partialDown?.displayText(in: unbookmarked), "下滑『添加书签』")
        XCTAssertLessThan(partialDown?.pillOpacity ?? 1, 1)

        // 下滑达到阈值：armed，文案切换「松手」，满不透明度
        let armedDown = ReaderSwipeGesturePolicy.liveHintState(
            lockedDirection: .down,
            translation: CGPoint(x: 4, y: 60),
            configuration: config
        )
        XCTAssertEqual(armedDown?.isArmed, true)
        XCTAssertEqual(armedDown?.pillOpacity, 1.0)
        XCTAssertEqual(armedDown?.displayText(in: unbookmarked), "松手『添加书签』")
        XCTAssertEqual(armedDown?.displayText(in: bookmarked), "松手『删除书签』")

        // 回拉至起点附近：隐藏提示（取消）
        let pulledBack = ReaderSwipeGesturePolicy.liveHintState(
            lockedDirection: .down,
            translation: CGPoint(x: 0, y: 1),
            configuration: config
        )
        XCTAssertNil(pulledBack)

        // 水平左滑 / 右滑也复用统一胶囊文案
        let armedLeft = ReaderSwipeGesturePolicy.liveHintState(
            lockedDirection: .left,
            translation: CGPoint(x: -64, y: 5),
            configuration: config
        )
        XCTAssertEqual(armedLeft?.isArmed, true)
        XCTAssertEqual(armedLeft?.displayText(in: unbookmarked), "松手『换源』")

        let partialRight = ReaderSwipeGesturePolicy.liveHintState(
            lockedDirection: .right,
            translation: CGPoint(x: 24, y: 2),
            configuration: config
        )
        XCTAssertEqual(partialRight?.isArmed, false)
        XCTAssertEqual(partialRight?.displayText(in: unbookmarked), "右滑『打开目录』")
    }

    func testSwipeUpExitLiveHintReusesExitThreshold() {
        let context = ReaderSwipeActionContext()

        let partial = ReaderSwipeUpExitPolicy.liveHintState(translation: CGPoint(x: 0, y: -36))
        XCTAssertNotNil(partial)
        XCTAssertEqual(partial?.direction, .up)
        XCTAssertEqual(partial?.action, .exitReader)
        XCTAssertEqual(partial?.progress ?? -1, 0.5, accuracy: 0.01)
        XCTAssertEqual(partial?.isArmed, false)
        XCTAssertEqual(partial?.displayText(in: context), "上滑『退出阅读』")

        let armed = ReaderSwipeUpExitPolicy.liveHintState(translation: CGPoint(x: 4, y: -76))
        XCTAssertEqual(armed?.isArmed, true)
        XCTAssertEqual(armed?.displayText(in: context), "松手『退出阅读』")

        // 斜向偏离退出角度时不应 armed
        let tooDiagonal = ReaderSwipeUpExitPolicy.liveHintState(translation: CGPoint(x: 70, y: -76))
        XCTAssertEqual(tooDiagonal?.isArmed, false)

        // 回拉过原点返回 nil
        XCTAssertNil(ReaderSwipeUpExitPolicy.liveHintState(translation: CGPoint(x: 0, y: 4)))
    }

    func testSwipeHintSettingKeyRegisteredForBackup() {
        XCTAssertEqual(
            BackupConstants.settingKinds[ReaderSwipeGestureConfiguration.hintEnabledStorageKey],
            .bool
        )
    }

    func testVisibleChromeDefaultRightSwipeExitLiveHint() {
        let chromeConfig = ReaderSwipeGestureConfiguration().resolvedForVisibleChrome()
        let context = ReaderSwipeActionContext(isMenuVisible: true)

        let partialRight = ReaderSwipeGesturePolicy.liveHintState(
            lockedDirection: .right,
            translation: CGPoint(x: 28, y: 2),
            configuration: chromeConfig
        )
        XCTAssertNotNil(partialRight)
        XCTAssertEqual(partialRight?.direction, .right)
        XCTAssertEqual(partialRight?.action, .exitReader)
        XCTAssertEqual(partialRight?.isArmed, false)
        XCTAssertEqual(partialRight?.displayText(in: context), "右滑『退出阅读』")

        let armedRight = ReaderSwipeGesturePolicy.liveHintState(
            lockedDirection: .right,
            translation: CGPoint(x: 64, y: 4),
            configuration: chromeConfig
        )
        XCTAssertEqual(armedRight?.isArmed, true)
        XCTAssertEqual(armedRight?.displayText(in: context), "松手『退出阅读』")

        XCTAssertNil(ReaderSwipeGesturePolicy.liveHintState(
            lockedDirection: .right,
            translation: CGPoint(x: 1, y: 0),
            configuration: chromeConfig
        ))

        for direction in [ReaderSwipeDirection.left, .up, .down] {
            XCTAssertNil(ReaderSwipeGesturePolicy.liveHintState(
                lockedDirection: direction,
                translation: CGPoint(x: -64, y: -64),
                configuration: chromeConfig
            ))
        }
    }

    func testChromeSwipeDirectionChangeFromUpCatalogToRightDoesNotTriggerDefaultExit() {
        let chromeConfig = ReaderSwipeGestureConfiguration(
            up: .openCatalog,
            down: .toggleBookmark,
            left: .openSourceSwitch,
            right: .openCatalog
        ).resolvedForVisibleChrome()
        var tracker = ReaderSwipeGestureTracker()

        // 1. 工具栏展开时自定义上/下/左滑均禁用，不显示提示胶囊
        XCTAssertNil(tracker.update(
            translation: CGPoint(x: 0, y: -70),
            velocity: .zero,
            configuration: chromeConfig
        ))
        XCTAssertNil(ReaderSwipeGesturePolicy.liveHintState(
            lockedDirection: .down,
            translation: CGPoint(x: 0, y: 70),
            configuration: chromeConfig
        ))
        XCTAssertNil(ReaderSwipeGesturePolicy.liveHintState(
            lockedDirection: .left,
            translation: CGPoint(x: -70, y: 0),
            configuration: chromeConfig
        ))

        // 2. 拖动中从上滑向右上偏移到 (100, -30)：因起始已锁定为 .up，改向后仍取消，不得触发未提示的右滑退出
        let redirectedHint = tracker.update(
            translation: CGPoint(x: 100, y: -30),
            velocity: .zero,
            configuration: chromeConfig
        )
        XCTAssertNil(redirectedHint)

        let finished = tracker.finish(
            translation: CGPoint(x: 100, y: -30),
            velocity: .zero,
            configuration: chromeConfig
        )
        XCTAssertNil(finished)

        // 若再晃回原方向后松手，由于已改向取消，本次手势仍保持取消状态
        var cancelledThenWobbled = ReaderSwipeGestureTracker()
        _ = cancelledThenWobbled.update(
            translation: CGPoint(x: 0, y: -70),
            velocity: .zero,
            configuration: chromeConfig
        )
        _ = cancelledThenWobbled.update(
            translation: CGPoint(x: 100, y: -30),
            velocity: .zero,
            configuration: chromeConfig
        )
        XCTAssertNil(cancelledThenWobbled.update(
            translation: CGPoint(x: 0, y: -70),
            velocity: .zero,
            configuration: chromeConfig
        ))
        XCTAssertNil(cancelledThenWobbled.finish(
            translation: CGPoint(x: 0, y: -70),
            velocity: .zero,
            configuration: chromeConfig
        ))

        // 3. 即使自定义右滑为「打开目录」，工具栏展开时正向直接右滑仍固定提示并执行默认退出阅读
        var directRight = ReaderSwipeGestureTracker()
        let directHint = directRight.update(
            translation: CGPoint(x: 64, y: 4),
            velocity: .zero,
            configuration: chromeConfig
        )
        XCTAssertEqual(directHint?.direction, .right)
        XCTAssertEqual(directHint?.action, .exitReader)
        XCTAssertEqual(directHint?.isArmed, true)
        let directFinish = directRight.finish(
            translation: CGPoint(x: 64, y: 4),
            velocity: .zero,
            configuration: chromeConfig
        )
        XCTAssertEqual(directFinish?.0, .right)
        XCTAssertEqual(directFinish?.1, .exitReader)

        // 4. 工具栏退出保护生效时，禁用默认右滑退出也不显示提示胶囊
        let blockedChrome = ReaderSwipeGestureConfiguration.visibleChrome(allowsRightSwipeExit: false)
        var blockedTracker = ReaderSwipeGestureTracker()
        XCTAssertNil(blockedTracker.update(
            translation: CGPoint(x: 64, y: 0),
            velocity: .zero,
            configuration: blockedChrome
        ))
        XCTAssertNil(blockedTracker.finish(
            translation: CGPoint(x: 64, y: 0),
            velocity: .zero,
            configuration: blockedChrome
        ))
    }

    func testBodyAndUnconfiguredSwipeDirectionChangesCancelUnpromptedAction() {
        let bodyConfig = ReaderSwipeGestureConfiguration(
            up: .openCatalog,
            down: .none,
            left: .none,
            right: .exitReader
        )
        var bodyTracker = ReaderSwipeGestureTracker()
        let upHint = bodyTracker.update(
            translation: CGPoint(x: 0, y: -64),
            velocity: .zero,
            configuration: bodyConfig
        )
        XCTAssertEqual(upHint?.direction, .up)
        XCTAssertEqual(upHint?.action, .openCatalog)
        XCTAssertNil(bodyTracker.update(
            translation: CGPoint(x: 90, y: -20),
            velocity: .zero,
            configuration: bodyConfig
        ))
        XCTAssertNil(bodyTracker.finish(
            translation: CGPoint(x: 90, y: -20),
            velocity: .zero,
            configuration: bodyConfig
        ))

        // 起始方向未绑定动作（down == .none）时同样锁定初始方向，后续右拐也不得误触发退出
        var unconfiguredTracker = ReaderSwipeGestureTracker()
        XCTAssertNil(unconfiguredTracker.update(
            translation: CGPoint(x: 0, y: 40),
            velocity: .zero,
            configuration: bodyConfig
        ))
        XCTAssertNil(unconfiguredTracker.finish(
            translation: CGPoint(x: 90, y: 20),
            velocity: .zero,
            configuration: bodyConfig
        ))
    }

    func testFeedbackStatePreservesThresholdHapticAcrossNilHintUntilExecution() {
        var feedback = ReaderSwipeGestureFeedbackState()
        let partial = ReaderSwipeGestureHintState(direction: .left, action: .openCatalog, progress: 0.5, isArmed: false)
        let armed = ReaderSwipeGestureHintState(direction: .left, action: .openCatalog, progress: 1.0, isArmed: true)

        feedback.updateHint(partial)
        feedback.updateHint(armed)
        feedback.recordThresholdHaptic()
        // 宿主在 .ended 先清空提示，再异步分发动作：nil 提示不得立刻抹掉已反馈标记。
        feedback.updateHint(nil)
        XCTAssertNil(feedback.hint)
        XCTAssertTrue(feedback.didFireThresholdHaptic)

        let first = feedback.resolveExecution(
            action: .openCatalog,
            isAllowed: true,
            supportedActions: ReaderSwipeGestureConfiguration.onlineSupportedActions
        )
        XCTAssertEqual(first, ReaderSwipeExecutionDecision(action: .openCatalog, shouldEmitHaptic: false))
        XCTAssertFalse(feedback.didFireThresholdHaptic)

        // 下一次快速轻拂未触发阈值提示时，应由执行入口补一次轻触反馈。
        let second = feedback.resolveExecution(
            action: .openCatalog,
            isAllowed: true,
            supportedActions: ReaderSwipeGestureConfiguration.onlineSupportedActions
        )
        XCTAssertEqual(second, ReaderSwipeExecutionDecision(action: .openCatalog, shouldEmitHaptic: true))
    }

    func testFeedbackStateResetsOnNewGestureAndRejectsDisallowedAsyncCallback() {
        var feedback = ReaderSwipeGestureFeedbackState()
        let partial = ReaderSwipeGestureHintState(direction: .down, action: .toggleBookmark, progress: 0.4, isArmed: false)
        let armed = ReaderSwipeGestureHintState(direction: .down, action: .toggleBookmark, progress: 1.0, isArmed: true)

        // 越过阈值后取消（未进入 resolveExecution），下次新手势开始时必须重置标记。
        feedback.updateHint(armed)
        feedback.recordThresholdHaptic()
        feedback.updateHint(nil)
        feedback.updateHint(partial)
        XCTAssertFalse(feedback.didFireThresholdHaptic)

        // 提示已关闭 / 快速轻拂直接结算时补震。
        feedback.updateHint(nil)
        XCTAssertEqual(
            feedback.resolveExecution(
                action: .toggleBookmark,
                isAllowed: true,
                supportedActions: ReaderSwipeGestureConfiguration.onlineSupportedActions
            ),
            ReaderSwipeExecutionDecision(action: .toggleBookmark, shouldEmitHaptic: true)
        )

        // 异步回调抵达前页面打开了面板（isAllowed == false）：拒绝执行并清理标记。
        feedback.updateHint(armed)
        feedback.recordThresholdHaptic()
        feedback.updateHint(nil)
        XCTAssertNil(
            feedback.resolveExecution(
                action: .toggleBookmark,
                isAllowed: false,
                supportedActions: ReaderSwipeGestureConfiguration.onlineSupportedActions
            )
        )
        XCTAssertFalse(feedback.didFireThresholdHaptic)

        // 工具栏展开右滑退出复用同一触觉去重语义。
        feedback.recordThresholdHaptic()
        XCTAssertEqual(
            feedback.resolveChromeRightSwipeExit(isAllowed: true),
            ReaderSwipeExecutionDecision(action: .exitReader, shouldEmitHaptic: false)
        )
        XCTAssertEqual(
            feedback.resolveChromeRightSwipeExit(isAllowed: true),
            ReaderSwipeExecutionDecision(action: .exitReader, shouldEmitHaptic: true)
        )
        feedback.recordThresholdHaptic()
        XCTAssertNil(feedback.resolveChromeRightSwipeExit(isAllowed: false))
        XCTAssertFalse(feedback.didFireThresholdHaptic)
    }
}
