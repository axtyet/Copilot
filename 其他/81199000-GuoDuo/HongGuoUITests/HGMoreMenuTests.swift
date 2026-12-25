import XCTest

/// 「更多」气泡：清晰度 / 倍速 / 弹幕 / 定时关闭 / 投到电视 都在气泡里换页，不再弹底部老面板
@MainActor
final class HGMoreMenuTests: XCTestCase {
    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways; add(a)
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "discover"
        app.launchEnvironment["HG_DEMO_SERIES"] = "7697459724635098174"
        app.launchEnvironment["HG_DEMO_EP"] = "2"
        app.launchEnvironment["HG_GESTURE_GUIDE"] = "0"
        app.launchArguments += ["-hg.immersive.auto.v2", "NO"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        return app
    }

    private func walk(_ app: XCUIApplication, _ tag: String) {
        let any = app.descendants(matching: .any)
        let more = any["hg.nav.more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 40)); more.tap()
        XCTAssertTrue(app.buttons["hg.more.quality"].firstMatch.waitForExistence(timeout: 8), "气泡没打开")
        sleep(1); shot("\(tag)-root")
        for id in ["hg.more.like", "hg.more.comments", "hg.more.favorite"] {
            XCTAssertTrue(app.buttons[id].firstMatch.exists, "少了 \(id)")
        }
        let back = app.buttons["hg.nav.more.back"].firstMatch
        for (id, title) in [("quality", "清晰度"), ("rate", "倍速"), ("danmaku", "弹幕"), ("sleep", "定时关闭"), ("tv", "投到电视")] {
            let item = app.buttons["hg.more.\(id)"].firstMatch
            for _ in 0..<4 where !item.isHittable { app.buttons["hg.more.rate"].firstMatch.swipeUp(); usleep(500_000) }
            item.tap()
            XCTAssertTrue(back.waitForExistence(timeout: 5), "\(title) 没在气泡里打开")
            XCTAssertTrue(back.label.contains(title), "标题不对：\(back.label)")
            XCTAssertFalse(any["hg.more.sheet"].firstMatch.exists, "\(title) 又弹了老面板")
            if id == "rate" {
                let r = app.buttons["hg.more.rate.1.5"].firstMatch
                r.tap(); usleep(600_000)
                XCTAssertEqual(r.value as? String, "on", "倍速没生效")
                XCTAssertTrue(back.exists, "选完倍速气泡不该关")
                shot("\(tag)-rate-picked")
                app.buttons["hg.more.rate.1.0"].firstMatch.tap()
            }
            if id == "tv" { sleep(3) }
            usleep(700_000); shot("\(tag)-\(id)")
            back.tap()
            XCTAssertTrue(app.buttons["hg.more.quality"].firstMatch.waitForExistence(timeout: 5), "没退回第一层")
        }
        let f = more.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 60, dy: max(120, f.minY - 420))).tap()
        sleep(1)
    }

    func testPortrait() { let app = launch(); sleep(8); walk(app, "p") }

    func testLandscape() {
        let app = launch(); sleep(8)
        // 用菜单里的「横屏」转，跟手动用一样；没转过来不算数
        app.descendants(matching: .any)["hg.nav.more"].firstMatch.tap()
        let r = app.buttons["hg.more.rotate"].firstMatch
        XCTAssertTrue(r.waitForExistence(timeout: 8)); r.tap(); sleep(4)
        let w = app.windows.firstMatch.frame
        XCTAssertGreaterThan(w.width, w.height, "没转成横屏：\(w)")
        walk(app, "l")
        XCUIDevice.shared.orientation = .portrait
    }

    func testEpisodes() {
        let app = launch(); sleep(8)
        app.descendants(matching: .any)["hg.nav.more"].firstMatch.tap()
        let e = app.buttons["hg.more.episodes"].firstMatch
        XCTAssertTrue(e.waitForExistence(timeout: 8)); e.tap()
        sleep(2); shot("episodes")
    }

    /// 半折：操作台点「选集」弹出的列表
    func testFoldEpisodes() {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "discover"
        app.launchEnvironment["HG_DEMO_SERIES"] = "7697459724635098174"
        app.launchEnvironment["HG_DEMO_EP"] = "2"
        app.launchEnvironment["HG_GESTURE_GUIDE"] = "0"
        app.launchEnvironment["DOUDUO_FOLD"] = "1"
        app.launchArguments += ["-hg.immersive.auto.v2", "NO"]
        app.launch()
        let b = app.buttons["hg.console.episodes"].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 40)); sleep(5)
        b.tap(); sleep(2); shot("fold-episodes")
        XCTAssertFalse(b.isHittable, "选集列表没弹出来")
    }
}
