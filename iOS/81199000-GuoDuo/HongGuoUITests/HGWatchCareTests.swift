import XCTest

/// 久看提醒：连续看满 1 小时在顶上提示一次，不暂停；歇够 10 分钟重新计时；设置里能关。
/// 计时用启动参数垫到「差几秒满点」，不用真等一小时
@MainActor
final class HGWatchCareTests: XCTestCase {
    /// watchedMs：已经连续看了多久；idleSeconds：上次心跳是多久以前；reminded：已经提醒过几次
    private func launch(watchedMs: Int, idleSeconds: Int = 0, reminded: Int = 0, on: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "discover"
        app.launchEnvironment["HG_DEMO_SERIES"] = "7697459724635098174"
        app.launchEnvironment["HG_DEMO_EP"] = "2"
        app.launchEnvironment["HG_GESTURE_GUIDE"] = "0"
        let tick = Int(Date().timeIntervalSince1970 * 1000) - idleSeconds * 1000
        app.launchArguments += ["-hg.immersive.auto.v2", "NO",
                                "-hg.watchCare.v1", on ? "YES" : "NO",
                                "-hg.watchCare.ms", "\(watchedMs)", "-hg.watchCare.tick", "\(tick)", "-hg.watchCare.shown", "\(reminded)"]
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

    private func waitPlaying(_ app: XCUIApplication) {
        let end = Date().addingTimeInterval(90)
        while Date() < end { if surface(app).hasPrefix("playing") { return }; usleep(300_000) }
        shot("fail"); XCTFail("没有开播")
    }

    private func notice(_ app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '已连续观看'")).firstMatch
    }

    func testRemindsAtOneHourAndKeepsPlaying() {
        // 起播前等片源的那几十秒不算观看；开播后再补上最后 12 秒
        let app = launch(watchedMs: 3_600_000 - 12_000)
        waitPlaying(app)
        let n = notice(app)
        XCTAssertTrue(n.waitForExistence(timeout: 40), "满 1 小时没有提示")
        XCTAssertEqual(n.label, "已连续观看 1 小时，请适当休息")
        shot("care-1h")
        XCTAssertTrue(surface(app).hasPrefix("playing"), "提示出来时不该暂停")
        XCTAssertTrue(n.waitForNonExistence(timeout: 12), "提示没有自己收掉")
        XCTAssertTrue(surface(app).hasPrefix("playing"), "提示收掉后应该还在放")
    }

    func testSecondHourSaysTwoHours() {
        let app = launch(watchedMs: 7_200_000 - 12_000, reminded: 1)
        waitPlaying(app)
        let n = notice(app)
        XCTAssertTrue(n.waitForExistence(timeout: 40), "满 2 小时没有提示")
        XCTAssertEqual(n.label, "已连续观看 2 小时，请适当休息")
        shot("care-2h")
    }

    func testBreakResetsCount() {
        // 上次看是 11 分钟前：算休息过了，从头计时，不该提示
        let app = launch(watchedMs: 3_600_000 - 12_000, idleSeconds: 11 * 60)
        waitPlaying(app)
        XCTAssertFalse(notice(app).waitForExistence(timeout: 30), "歇了 10 分钟以上还在接着算")
        shot("care-after-break")
    }

    func testSwitchOffStaysQuiet() {
        let app = launch(watchedMs: 3_600_000 - 12_000, on: false)
        waitPlaying(app)
        XCTAssertFalse(notice(app).waitForExistence(timeout: 30), "关了还在提示")
    }
}
