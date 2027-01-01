import XCTest

/// iPad 右上角的时间 + 进度圈：只在沉浸时显示、「更多」里能开关；菜单胶囊按大屏放大。先卸载 App 再跑，保证是默认值。
@MainActor
final class HGPadClockTests: XCTestCase {
    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways; add(a)
    }

    private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func waitPlaying(_ app: XCUIApplication, _ timeout: TimeInterval) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if (el(app, "hg.player.surface").value as? String ?? "").hasPrefix("playing") { return }
            usleep(200_000)
        }
        XCTFail("没有开始播放")
    }

    func testSeries() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "discover"
        app.launchEnvironment["HG_DEMO_SERIES"] = "7697459724635098174"
        app.launchEnvironment["HG_DEMO_EP"] = "2"
        app.launchEnvironment["HG_GESTURE_GUIDE"] = "0"
        app.launch()
        XCTAssertTrue(el(app, "hg.player.surface").waitForExistence(timeout: 40))
        waitPlaying(app, 40)
        let clock = el(app, "hg.player.clock"), more = el(app, "hg.nav.more"), item = el(app, "hg.more.clock")
        // 首页也有一根同名胶囊压在播放页底下，菜单在不在看播放页自己的底部一排
        let bar = el(app, "hg.rail")
        let spot = el(app, "hg.player.surface").coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3))
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        // 启动慢的机器查到这里可能已经自动进沉浸：只断言两者不同时出现（先查时间再查菜单）
        let early = clock.exists
        XCTAssertFalse(early && bar.exists, "菜单和时间不应同时出现"); shot("pad-menu")
        XCTAssertGreaterThan(more.frame.width, 58, "胶囊应放大")

        XCTAssertTrue(clock.waitForExistence(timeout: 15), "进沉浸应出现"); sleep(1); shot("pad-immersive")
        XCTAssertFalse(bar.exists, "沉浸时菜单应藏起")
        let win = app.windows.firstMatch.frame
        XCTAssertGreaterThan(clock.frame.minX, win.width * 0.8); XCTAssertLessThan(clock.frame.maxY, 100)

        spot.tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 5)); sleep(1); XCTAssertFalse(clock.exists, "暂停出菜单应收起")
        more.tap(); XCTAssertTrue(item.waitForExistence(timeout: 5)); sleep(1); shot("pad-more")
        item.tap(); sleep(2); spot.tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 15), "应再次进沉浸"); sleep(1)
        XCTAssertFalse(clock.exists, "关掉后沉浸也不显示"); shot("pad-off")

        spot.tap(); XCTAssertTrue(bar.waitForExistence(timeout: 5)); sleep(1)
        more.tap(); XCTAssertTrue(item.waitForExistence(timeout: 5)); item.tap(); sleep(2)
        XCUIDevice.shared.orientation = .portrait; sleep(3); shot("pad-portrait-menu")
        spot.tap()
        XCTAssertTrue(clock.waitForExistence(timeout: 15), "再开应回来"); sleep(1); shot("pad-portrait")
        XCTAssertGreaterThan(clock.frame.minX, app.windows.firstMatch.frame.width * 0.75)
    }

    func testHome() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "discover"
        for (o, n) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            XCUIDevice.shared.orientation = o
            app.launch()
            XCTAssertTrue(el(app, "hg.nav.more").waitForExistence(timeout: 30)); sleep(8); shot("pad-home-" + n)
        }
    }

    func testFeed() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "feed"
        app.launchEnvironment["HG_GESTURE_GUIDE"] = "0"
        app.launch()
        XCTAssertTrue(el(app, "hg.player.surface").waitForExistence(timeout: 60))
        waitPlaying(app, 60)
        let clock = el(app, "hg.player.clock")
        XCTAssertTrue(clock.waitForExistence(timeout: 20)); shot("pad-feed")
        app.swipeUp(); sleep(2); waitPlaying(app, 40)
        XCTAssertTrue(clock.waitForExistence(timeout: 20)); shot("pad-feed-next")
    }

    /// 手机不受影响：胶囊还是 50 宽，「更多」里没有这一格，沉浸时不出时间
    func testPhoneUnchanged() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "discover"
        app.launchEnvironment["HG_DEMO_SERIES"] = "7697459724635098174"
        app.launchEnvironment["HG_DEMO_EP"] = "2"
        app.launchEnvironment["HG_GESTURE_GUIDE"] = "0"
        app.launch()
        XCTAssertTrue(el(app, "hg.player.surface").waitForExistence(timeout: 40)); waitPlaying(app, 40)
        XCTAssertEqual(el(app, "hg.nav.more").frame.width, 50, accuracy: 0.6)
        el(app, "hg.nav.more").tap()
        XCTAssertTrue(el(app, "hg.more.side").waitForExistence(timeout: 5)); sleep(1); shot("phone-more")
        XCTAssertFalse(el(app, "hg.more.clock").exists)
        el(app, "hg.nav.more.close").tap()
        XCTAssertTrue(el(app, "hg.rail").waitForNonExistence(timeout: 15)); sleep(1); shot("phone-immersive")
        XCTAssertFalse(el(app, "hg.player.clock").exists)
    }
}
