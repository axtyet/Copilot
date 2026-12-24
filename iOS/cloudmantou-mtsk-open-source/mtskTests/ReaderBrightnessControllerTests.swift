import Foundation
import SwiftUI
import XCTest
@testable import mtsk

@MainActor
private final class MockReaderBrightnessScreen: ReaderBrightnessScreenAdapter {
    var brightness: Double
    var writtenValues: [Double] = []
    var shouldMatchObject = true
    var bindCount = 0
    var releaseCount = 0
    var isBound = false

    init(brightness: Double) {
        self.brightness = brightness
    }

    var currentBrightness: Double? { brightness }

    func setBrightness(_ value: Double) {
        brightness = value
        writtenValues.append(value)
    }

    func matchesNotificationObject(_ object: Any?) -> Bool {
        shouldMatchObject
    }

    func bindCurrentScreenIfNeeded() {
        if !isBound {
            isBound = true
            bindCount += 1
        }
    }

    func releaseBoundScreen() {
        if isBound {
            isBound = false
            releaseCount += 1
        }
    }
}

@MainActor
final class ReaderBrightnessControllerTests: XCTestCase {
    private let testNotification = Notification.Name("ReaderBrightnessControllerTests.brightnessDidChange")

    private func makeDefaults() throws -> (UserDefaults, String) {
        let suiteName = "ReaderBrightnessControllerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        return (defaults, suiteName)
    }

    private func makeCoordinator(
        defaults: UserDefaults,
        screen: MockReaderBrightnessScreen,
        center: NotificationCenter = NotificationCenter(),
        now: @escaping () -> TimeInterval = { 100.0 }
    ) -> ReaderBrightnessCoordinator {
        ReaderBrightnessCoordinator(
            defaults: defaults,
            screen: screen,
            notificationCenter: center,
            brightnessNotificationName: testNotification,
            now: now
        )
    }

    func testFollowsSystemDefaultsToTrueAndDoesNotWriteOnEnterOrExit() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let screen = MockReaderBrightnessScreen(brightness: 0.62)
        let center = NotificationCenter()
        let coordinator = makeCoordinator(defaults: defaults, screen: screen, center: center)
        let session = UUID()

        XCTAssertTrue(ReaderBrightnessPreferences.followsSystem(defaults: defaults))
        XCTAssertTrue(coordinator.followsSystemBrightness)

        coordinator.activate(sessionID: session, scenePhase: .active)
        XCTAssertTrue(screen.isBound)
        XCTAssertEqual(coordinator.displayedBrightness, 0.62, accuracy: 0.0001)
        XCTAssertTrue(screen.writtenValues.isEmpty)

        // 手动写入在跟随系统开启时应被忽略
        coordinator.setManualBrightness(0.25)
        XCTAssertEqual(coordinator.displayedBrightness, 0.62, accuracy: 0.0001)
        XCTAssertTrue(screen.writtenValues.isEmpty)

        // 外部系统亮度变化时同步滑块值
        screen.brightness = 0.84
        center.post(name: testNotification, object: nil)
        XCTAssertEqual(coordinator.displayedBrightness, 0.84, accuracy: 0.0001)
        XCTAssertTrue(screen.writtenValues.isEmpty)

        // 退出阅读器时不主动修改屏幕亮度并释放绑定屏幕
        coordinator.deactivate(sessionID: session)
        XCTAssertFalse(screen.isBound)
        XCTAssertEqual(screen.releaseCount, 1)
        XCTAssertTrue(screen.writtenValues.isEmpty)
        XCTAssertEqual(screen.brightness, 0.84, accuracy: 0.0001)
    }

    func testManualModeEchoConsumptionExpiryAndExternalReturnToPreviousAppWrite() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        ReaderBrightnessPreferences.setFollowsSystem(false, defaults: defaults)
        ReaderBrightnessPreferences.setManualBrightness(0.32, defaults: defaults)

        let screen = MockReaderBrightnessScreen(brightness: 0.75)
        let center = NotificationCenter()
        var uptime: TimeInterval = 1_000.0
        let coordinator = makeCoordinator(defaults: defaults, screen: screen, center: center) {
            uptime
        }
        let onlineSession = UUID()

        coordinator.activate(sessionID: onlineSession, scenePhase: .active)
        XCTAssertEqual(screen.brightness, 0.32, accuracy: 0.0001)
        XCTAssertEqual(screen.writtenValues, [0.32])

        // 1. 0.2s 内收到应用自身写入回声（含硬件量化误差）：被消费并忽略
        uptime += 0.2
        screen.brightness = 0.323
        center.post(name: testNotification, object: nil)
        XCTAssertEqual(coordinator.displayedBrightness, 0.32, accuracy: 0.0001)

        // 2. 拖动滑块到 0.48，随后用户立即（未超时）在控制中心调到 0.65 再调回 App 曾写入的 0.32：
        //    因旧写入记录已替换且不保留历史写入栈，0.32 应被真实识别为外部调节
        coordinator.setManualBrightness(0.48)
        XCTAssertEqual(ReaderBrightnessPreferences.storedManualBrightness(defaults: defaults) ?? -1, 0.48, accuracy: 0.0001)
        uptime += 0.1
        screen.brightness = 0.48
        center.post(name: testNotification, object: nil) // 消费 0.48 的回声
        XCTAssertEqual(coordinator.displayedBrightness, 0.48, accuracy: 0.0001)

        uptime += 0.05
        screen.brightness = 0.32
        center.post(name: testNotification, object: nil)
        XCTAssertEqual(coordinator.displayedBrightness, 0.32, accuracy: 0.0001)

        // 3. 回声超过有效期（>0.6s）后，屏幕仍停留在当前手动写入值 0.40 的延迟通知不得清掉覆盖态；
        //    直到真实外部调节到不同亮度（0.55）才交由控制中心接管
        coordinator.setManualBrightness(0.40)
        uptime += 1.0
        screen.brightness = 0.40
        center.post(name: testNotification, object: nil)
        XCTAssertEqual(coordinator.displayedBrightness, 0.40, accuracy: 0.0001)

        screen.brightness = 0.55
        center.post(name: testNotification, object: nil)
        XCTAssertEqual(coordinator.displayedBrightness, 0.55, accuracy: 0.0001)

        coordinator.deactivate(sessionID: onlineSession)
        // 已被控制中心接管，退出不写回旧值
        XCTAssertEqual(screen.brightness, 0.55, accuracy: 0.0001)
    }

    func testDuplicateAndDelayedDragNotificationsPreserveExternalBrightnessRestoration() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 1. 边界用例：系统亮度 0.8，阅读器手动设到 0.2 后连续收到两条 0.2 通知，退出仍应恢复 0.8
        ReaderBrightnessPreferences.setFollowsSystem(false, defaults: defaults)
        ReaderBrightnessPreferences.setManualBrightness(0.20, defaults: defaults)

        let screen = MockReaderBrightnessScreen(brightness: 0.80)
        let center = NotificationCenter()
        var uptime: TimeInterval = 3_000.0
        let coordinator = makeCoordinator(defaults: defaults, screen: screen, center: center) {
            uptime
        }
        let session = UUID()

        coordinator.activate(sessionID: session, scenePhase: .active)
        XCTAssertEqual(screen.brightness, 0.20, accuracy: 0.0001)

        uptime += 0.05
        screen.brightness = 0.20
        center.post(name: testNotification, object: nil)
        uptime += 0.05
        center.post(name: testNotification, object: nil)
        XCTAssertEqual(coordinator.displayedBrightness, 0.20, accuracy: 0.0001)

        // 2. 连续拖动（0.6 -> 0.4 -> 0.2）并在窗口内外延迟收到多条停留在 0.2 的通知，仍应保留外部亮度 0.8
        for target in [0.60, 0.40, 0.20] {
            coordinator.setManualBrightness(target)
        }
        XCTAssertEqual(coordinator.displayedBrightness, 0.20, accuracy: 0.0001)

        uptime += 0.1
        screen.brightness = 0.20
        center.post(name: testNotification, object: nil)
        uptime += 1.0
        center.post(name: testNotification, object: nil)
        XCTAssertEqual(coordinator.displayedBrightness, 0.20, accuracy: 0.0001)

        coordinator.deactivate(sessionID: session)
        XCTAssertEqual(screen.brightness, 0.80, accuracy: 0.0001)

        // 3. 对照：真实外部调节到不同值（0.55）时仍应接管并在退出后保留该值
        let controlSession = UUID()
        screen.brightness = 0.80
        coordinator.activate(sessionID: controlSession, scenePhase: .active)
        XCTAssertEqual(screen.brightness, 0.20, accuracy: 0.0001)

        uptime += 0.1
        screen.brightness = 0.20
        center.post(name: testNotification, object: nil)

        uptime += 0.1
        screen.brightness = 0.55
        center.post(name: testNotification, object: nil)
        XCTAssertEqual(coordinator.displayedBrightness, 0.55, accuracy: 0.0001)

        coordinator.deactivate(sessionID: controlSession)
        XCTAssertEqual(screen.brightness, 0.55, accuracy: 0.0001)
    }

    func testBackgroundBrightnessNotificationPreservesSuspendedManualOverride() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        ReaderBrightnessPreferences.setFollowsSystem(false, defaults: defaults)
        ReaderBrightnessPreferences.setManualBrightness(0.26, defaults: defaults)

        let screen = MockReaderBrightnessScreen(brightness: 0.65)
        let center = NotificationCenter()
        var uptime: TimeInterval = 500.0
        let coordinator = makeCoordinator(defaults: defaults, screen: screen, center: center) {
            uptime
        }
        let session = UUID()

        coordinator.activate(sessionID: session, scenePhase: .active)
        XCTAssertEqual(screen.brightness, 0.26, accuracy: 0.0001)

        // 切后台时恢复外部亮度 0.65 并挂起手动覆盖
        coordinator.handleScenePhaseChange(sessionID: session, phase: .background)
        XCTAssertEqual(screen.brightness, 0.65, accuracy: 0.0001)

        // 消费后台恢复写屏的回声
        uptime += 0.1
        center.post(name: testNotification, object: nil)

        // 用户在后台调整系统亮度到 0.88，通知到达时不应清除挂起标记
        uptime += 1.0
        screen.brightness = 0.88
        center.post(name: testNotification, object: nil)
        XCTAssertEqual(coordinator.displayedBrightness, 0.88, accuracy: 0.0001)

        // 回到阅读器前台时，必须重新恢复手动阅读亮度 0.26，并记住最新外部亮度 0.88
        coordinator.handleScenePhaseChange(sessionID: session, phase: .active)
        XCTAssertEqual(screen.brightness, 0.26, accuracy: 0.0001)
        XCTAssertEqual(coordinator.displayedBrightness, 0.26, accuracy: 0.0001)

        // 退出阅读器恢复最新的后台外部亮度 0.88
        coordinator.deactivate(sessionID: session)
        XCTAssertEqual(screen.brightness, 0.88, accuracy: 0.0001)
    }

    func testControlCenterAdjustmentInExistingSessionNotOverwrittenWhenNewSessionJoins() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        ReaderBrightnessPreferences.setFollowsSystem(false, defaults: defaults)
        ReaderBrightnessPreferences.setManualBrightness(0.30, defaults: defaults)

        let screen = MockReaderBrightnessScreen(brightness: 0.70)
        let center = NotificationCenter()
        var uptime: TimeInterval = 2_000.0
        let coordinator = makeCoordinator(defaults: defaults, screen: screen, center: center) {
            uptime
        }
        let window1 = UUID()
        let window2 = UUID()

        coordinator.activate(sessionID: window1, scenePhase: .active)
        XCTAssertEqual(screen.brightness, 0.30, accuracy: 0.0001)

        // 下拉控制中心触发 inactive 并调亮至 0.86
        coordinator.handleScenePhaseChange(sessionID: window1, phase: .inactive)
        uptime += 1.0
        screen.brightness = 0.86
        center.post(name: testNotification, object: nil)
        coordinator.handleScenePhaseChange(sessionID: window1, phase: .active)
        XCTAssertEqual(screen.brightness, 0.86, accuracy: 0.0001)

        // 此时新开第二窗口（或新阅读会话加入），不得无条件重新覆盖回 0.30
        coordinator.activate(sessionID: window2, scenePhase: .active)
        XCTAssertEqual(screen.brightness, 0.86, accuracy: 0.0001)
        XCTAssertEqual(coordinator.displayedBrightness, 0.86, accuracy: 0.0001)

        coordinator.deactivate(sessionID: window1)
        coordinator.deactivate(sessionID: window2)
        XCTAssertEqual(screen.brightness, 0.86, accuracy: 0.0001)
    }

    func testLastForegroundSessionExitingWithBackgroundSessionRemainingRestoresExternalBrightness() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        ReaderBrightnessPreferences.setFollowsSystem(false, defaults: defaults)
        ReaderBrightnessPreferences.setManualBrightness(0.22, defaults: defaults)

        let screen = MockReaderBrightnessScreen(brightness: 0.68)
        let coordinator = makeCoordinator(defaults: defaults, screen: screen)
        let foregroundWindow = UUID()
        let backgroundWindow = UUID()

        coordinator.activate(sessionID: foregroundWindow, scenePhase: .active)
        coordinator.activate(sessionID: backgroundWindow, scenePhase: .background)
        XCTAssertEqual(screen.brightness, 0.22, accuracy: 0.0001)
        XCTAssertEqual(screen.bindCount, 1)

        // 唯一前台会话退出，仅剩后台会话：立即恢复外部亮度 0.68，但保持绑定直至最后会话退出
        coordinator.deactivate(sessionID: foregroundWindow)
        XCTAssertEqual(screen.brightness, 0.68, accuracy: 0.0001)
        XCTAssertTrue(screen.isBound)
        XCTAssertEqual(screen.releaseCount, 0)

        // 后台会话回到前台：重新应用手动阅读亮度 0.22
        screen.brightness = 0.74
        coordinator.handleScenePhaseChange(sessionID: backgroundWindow, phase: .active)
        XCTAssertEqual(screen.brightness, 0.22, accuracy: 0.0001)

        // 最后会话退出：恢复 0.74 并释放绑定屏幕
        coordinator.deactivate(sessionID: backgroundWindow)
        XCTAssertEqual(screen.brightness, 0.74, accuracy: 0.0001)
        XCTAssertFalse(screen.isBound)
        XCTAssertEqual(screen.releaseCount, 1)
    }

    func testSetManualBrightnessWithoutActiveForegroundSessionDoesNotWriteScreen() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        ReaderBrightnessPreferences.setFollowsSystem(false, defaults: defaults)
        let screen = MockReaderBrightnessScreen(brightness: 0.70)
        let coordinator = makeCoordinator(defaults: defaults, screen: screen)

        // 1. 无任何活跃会话时调用：只更新偏好与显示值，不写入屏幕
        coordinator.setManualBrightness(0.35)
        XCTAssertEqual(ReaderBrightnessPreferences.storedManualBrightness(defaults: defaults) ?? -1, 0.35, accuracy: 0.0001)
        XCTAssertEqual(coordinator.displayedBrightness, 0.35, accuracy: 0.0001)
        XCTAssertTrue(screen.writtenValues.isEmpty)
        XCTAssertEqual(screen.brightness, 0.70, accuracy: 0.0001)

        // 2. 仅存在后台会话时调用：同样不写入屏幕
        let bgSession = UUID()
        coordinator.activate(sessionID: bgSession, scenePhase: .background)
        coordinator.setManualBrightness(0.45)
        XCTAssertEqual(ReaderBrightnessPreferences.storedManualBrightness(defaults: defaults) ?? -1, 0.45, accuracy: 0.0001)
        XCTAssertTrue(screen.writtenValues.isEmpty)
        XCTAssertEqual(screen.brightness, 0.70, accuracy: 0.0001)

        coordinator.deactivate(sessionID: bgSession)
    }

    func testRapidFollowsSystemTogglingAndExitRestoration() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let screen = MockReaderBrightnessScreen(brightness: 0.72)
        let center = NotificationCenter()
        let coordinator = makeCoordinator(defaults: defaults, screen: screen, center: center)
        let session = UUID()

        coordinator.activate(sessionID: session, scenePhase: .active)
        XCTAssertTrue(coordinator.followsSystemBrightness)

        // 快速连续切换：关 -> 开 -> 关 -> 调低 -> 开 -> 关 -> 退出
        coordinator.setFollowsSystemBrightness(false)
        coordinator.setFollowsSystemBrightness(true)
        XCTAssertEqual(screen.brightness, 0.72, accuracy: 0.0001)

        coordinator.setFollowsSystemBrightness(false)
        coordinator.setManualBrightness(0.28)
        XCTAssertEqual(screen.brightness, 0.28, accuracy: 0.0001)

        coordinator.setFollowsSystemBrightness(true)
        XCTAssertEqual(screen.brightness, 0.72, accuracy: 0.0001)
        XCTAssertEqual(coordinator.displayedBrightness, 0.72, accuracy: 0.0001)

        // 跟随期间系统亮度变为 0.55，再关闭跟随应用 0.28，退出恢复 0.55
        screen.brightness = 0.55
        center.post(name: testNotification, object: nil)
        XCTAssertEqual(coordinator.displayedBrightness, 0.55, accuracy: 0.0001)

        coordinator.setFollowsSystemBrightness(false)
        XCTAssertEqual(screen.brightness, 0.28, accuracy: 0.0001)

        coordinator.deactivate(sessionID: session)
        XCTAssertEqual(screen.brightness, 0.55, accuracy: 0.0001)
    }

    func testInactiveTransitionFromBackgroundWithBrightnessNotificationStillRestoresManualOverride() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        ReaderBrightnessPreferences.setFollowsSystem(false, defaults: defaults)
        ReaderBrightnessPreferences.setManualBrightness(0.26, defaults: defaults)

        let screen = MockReaderBrightnessScreen(brightness: 0.65)
        let center = NotificationCenter()
        var uptime: TimeInterval = 700.0
        let coordinator = makeCoordinator(defaults: defaults, screen: screen, center: center) {
            uptime
        }
        let session = UUID()

        coordinator.activate(sessionID: session, scenePhase: .active)
        XCTAssertEqual(screen.brightness, 0.26, accuracy: 0.0001)

        // 切后台恢复外部亮度 0.65，消费恢复写屏回声
        coordinator.handleScenePhaseChange(sessionID: session, phase: .background)
        XCTAssertEqual(screen.brightness, 0.65, accuracy: 0.0001)
        uptime += 0.1
        center.post(name: testNotification, object: nil)

        // 回前台途中先经 .inactive 并收到外部系统亮度通知，不能清除挂起的手动恢复标记
        coordinator.handleScenePhaseChange(sessionID: session, phase: .inactive)
        uptime += 1.0
        screen.brightness = 0.82
        center.post(name: testNotification, object: nil)

        // 最终进入 .active 时仍应恢复手动阅读亮度 0.26，退出时恢复最新外部亮度 0.82
        coordinator.handleScenePhaseChange(sessionID: session, phase: .active)
        XCTAssertEqual(screen.brightness, 0.26, accuracy: 0.0001)
        XCTAssertEqual(coordinator.displayedBrightness, 0.26, accuracy: 0.0001)

        coordinator.deactivate(sessionID: session)
        XCTAssertEqual(screen.brightness, 0.82, accuracy: 0.0001)
    }

    func testReactivatingExistingSessionRestoresSuspendedManualOverride() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        ReaderBrightnessPreferences.setFollowsSystem(false, defaults: defaults)
        ReaderBrightnessPreferences.setManualBrightness(0.28, defaults: defaults)

        let screen = MockReaderBrightnessScreen(brightness: 0.66)
        let coordinator = makeCoordinator(defaults: defaults, screen: screen)
        let session = UUID()

        coordinator.activate(sessionID: session, scenePhase: .active)
        XCTAssertEqual(screen.brightness, 0.28, accuracy: 0.0001)

        // 切后台挂起手动亮度后外部系统亮度变化
        coordinator.handleScenePhaseChange(sessionID: session, phase: .background)
        XCTAssertEqual(screen.brightness, 0.66, accuracy: 0.0001)
        screen.brightness = 0.78

        // 同一会话再次通过 onAppear 路径触发 activate(.active) 时，复用阶段更新逻辑并恢复手动亮度
        coordinator.activate(sessionID: session, scenePhase: .active)
        XCTAssertEqual(screen.brightness, 0.28, accuracy: 0.0001)
        XCTAssertEqual(coordinator.displayedBrightness, 0.28, accuracy: 0.0001)

        coordinator.deactivate(sessionID: session)
        XCTAssertEqual(screen.brightness, 0.78, accuracy: 0.0001)
    }

    func testBrightnessPreferencesRegisteredForBackup() {
        XCTAssertEqual(BackupConstants.settingKinds[ReaderBrightnessPreferences.followsSystemKey], .bool)
        XCTAssertEqual(BackupConstants.settingKinds[ReaderBrightnessPreferences.manualBrightnessKey], .double)
    }
}
