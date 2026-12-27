import XCTest

/// 来回翻集：往回翻到没预备好的集，再往前翻，画面层不能在两页之间来回抢。
/// 这里只断言每次翻集都能起播并留截图；有没有互相抢，看 hg-trace.log 里 layer ready= 每秒的次数（正常是个位数）。
/// 两页在同一帧交接播放器的时序靠滑动不一定碰得到，通过不代表那种时序一定没问题。
@MainActor
final class HGSwipeBackForthTests: XCTestCase {
    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways; add(a)
    }

    private func wait(_ e: XCUIElement, _ v: String, _ t: TimeInterval = 30) {
        let x = expectation(for: NSPredicate(format: "value == %@", v), evaluatedWith: e)
        XCTAssertEqual(XCTWaiter().wait(for: [x], timeout: t), .completed, "没等到 \(v)，现在是 \(e.value ?? "-")")
    }

    func testBackThenForward() throws {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "discover"
        app.launchEnvironment["HG_DEMO_SERIES"] = "7697459724635098174"
        app.launchEnvironment["HG_DEMO_EP"] = "10"
        app.launchEnvironment["HG_GESTURE_GUIDE"] = "0"
        app.launchArguments += ["-hg.immersive.auto.v2", "NO"]
        app.launch()
        let surface = app.descendants(matching: .any)["hg.player.surface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 40))
        wait(surface, "playing-10", 40)
        sleep(3)
        for round in 1...3 {
            // 往回两集（第二次多半要现装片源），再往前两集
            for ep in [9, 8] { surface.swipeDown(velocity: .fast); wait(surface, "playing-\(ep)"); sleep(1) }
            for ep in [9, 10] { surface.swipeUp(velocity: .fast); wait(surface, "playing-\(ep)"); sleep(1) }
            sleep(2)
            shot("round\(round)-ep10")
        }
    }

    /// 快速来回翻：不等起播，翻完马上接着翻
    func testRapidBackAndForth() throws {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "discover"
        app.launchEnvironment["HG_DEMO_SERIES"] = "7697459724635098174"
        app.launchEnvironment["HG_DEMO_EP"] = "10"
        app.launchEnvironment["HG_GESTURE_GUIDE"] = "0"
        app.launchArguments += ["-hg.immersive.auto.v2", "NO"]
        app.launch()
        let surface = app.descendants(matching: .any)["hg.player.surface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 40))
        wait(surface, "playing-10", 40)
        sleep(2)
        let up = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.7))
        let down = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.3))
        func next() { up.press(forDuration: 0.01, thenDragTo: down, withVelocity: .fast, thenHoldForDuration: 0) }
        func prev() { down.press(forDuration: 0.01, thenDragTo: up, withVelocity: .fast, thenHoldForDuration: 0) }
        for round in 1...5 {
            prev(); prev(); next(); next(); prev(); prev(); next()
            usleep(1_500_000)
            shot("rapid\(round)")
        }
    }
}
