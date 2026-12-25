import XCTest

/// 定时关闭：到点暂停；看完本集停在下一集开头；操作台也能设。
@MainActor
final class HGSleepTimerTests: XCTestCase {
    private func launch(fold: Bool = false, seconds: Int? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "discover"
        app.launchEnvironment["HG_DEMO_SERIES"] = "7697459724635098174"
        app.launchEnvironment["HG_DEMO_EP"] = "2"
        app.launchEnvironment["HG_GESTURE_GUIDE"] = "0"
        if fold { app.launchEnvironment["DOUDUO_FOLD"] = "1" }
        if let seconds { app.launchEnvironment["HG_SLEEP_SECONDS"] = "\(seconds)" }
        app.launchArguments += ["-hg.immersive.auto.v2", "NO"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        return app
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways; add(a)
    }

    private func surface(_ app: XCUIApplication) -> String {
        app.descendants(matching: .any)["hg.player.surface"].firstMatch.value as? String ?? ""
    }

    private func wait(_ timeout: TimeInterval, _ note: String, _ ok: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if ok() { return }; usleep(300_000) }
        shot("fail"); XCTFail(note)
    }

    /// 下胶囊「⋯」→ 气泡里的「定时关闭」→ 打开设置面板
    private func openSleep(_ app: XCUIApplication) {
        let more = app.buttons["hg.nav.more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 30)); more.tap()
        let item = app.buttons["hg.more.sleep"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 8), "更多里没有定时关闭")
        item.tap()
    }

    private func closeSheet(_ app: XCUIApplication) {
        let sheet = app.descendants(matching: .any)["hg.more.sheet"].firstMatch
        for _ in 0..<3 where sheet.exists { sheet.swipeDown(velocity: .fast); sleep(1) }
    }

    func testMinutesPauses() {
        let app = launch(seconds: 20)
        wait(90, "没有开播") { surface(app).hasPrefix("playing") }
        openSleep(app)
        app.buttons["15 分"].firstMatch.tap()
        sleep(1)
        XCTAssertEqual(app.buttons["15 分"].firstMatch.value as? String, "on")
        shot("sleep-sheet")
        closeSheet(app)
        wait(40, "到点没有暂停") { surface(app) == "idle" }
        shot("sleep-fired")
        sleep(6)
        XCTAssertEqual(surface(app), "idle", "暂停后又自己放起来了")
    }

    func testStopAfterThisEpisode() {
        let app = launch()
        wait(90, "没有开播") { surface(app) == "playing-2" }
        openSleep(app)
        app.buttons["本集"].firstMatch.tap()
        sleep(1)
        shot("sleep-sheet-episode")
        closeSheet(app)
        // 等这一集自然放完
        wait(420, "本集放完没有停") { surface(app) == "idle" }
        let third = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '第 3 集' OR label CONTAINS '第3集'"))
        wait(30, "没有停在第 3 集") { third.count > 0 }
        sleep(10)
        shot("sleep-episode-end")
        XCTAssertEqual(surface(app), "idle", "本集放完后下一集还在播")
    }

    func testConsoleEntry() {
        let app = launch(fold: true)
        let item = app.buttons["hg.console.sleep"]
        XCTAssertTrue(item.waitForExistence(timeout: 90), "操作台没有定时关闭")
        for _ in 0..<4 where !item.isHittable { app.buttons["hg.console.quality"].swipeLeft() }
        item.tap()
        let e2 = app.buttons["hg.console.sleep.e2"]
        XCTAssertTrue(e2.waitForExistence(timeout: 8))
        e2.tap(); sleep(1)
        XCTAssertTrue(item.label.contains("剩 2 集"), "按钮上没显示剩余：\(item.label)")
        shot("sleep-console")
    }
}
