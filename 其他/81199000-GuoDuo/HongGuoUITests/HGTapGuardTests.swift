import XCTest

/// 防误触：单击画面只出暂停键，点键才暂停；关掉后单击恢复成直接暂停。
@MainActor
final class HGTapGuardTests: XCTestCase {
    private func launch(fold: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "discover"
        app.launchEnvironment["HG_DEMO_SERIES"] = "7697459724635098174"
        app.launchEnvironment["HG_DEMO_EP"] = "2"
        app.launchEnvironment["HG_GESTURE_GUIDE"] = "0"
        if fold { app.launchEnvironment["DOUDUO_FOLD"] = "1" }
        // 开关不能用启动参数固定：参数优先级高于 App 自己写的值，点了也切不动。靠全新安装保证初始为关
        app.launchArguments += ["-hg.immersive.auto.v2", "NO"]
        app.launch()
        return app
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways; add(a)
    }

    private func playing(_ app: XCUIApplication) -> Bool {
        (app.descendants(matching: .any)["hg.player.surface"].firstMatch.value as? String ?? "").hasPrefix("playing")
    }

    private func waitPlaying(_ app: XCUIApplication, _ want: Bool, _ timeout: TimeInterval, _ note: String) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if playing(app) == want { return }; usleep(200_000) }
        XCTFail(note)
    }

    func testPhone() throws {
        let app = launch(fold: false)
        let surface = app.descendants(matching: .any)["hg.player.surface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 40))
        waitPlaying(app, true, 40, "没有开始播放")
        let spot = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3))
        let key = app.buttons["hg.player.playKey"]

        spot.tap(); waitPlaying(app, false, 4, "关着时单击应直接暂停")
        XCTAssertFalse(key.exists)
        spot.tap(); waitPlaying(app, true, 4, "再单击应继续")

        app.descendants(matching: .any)["hg.nav.more"].firstMatch.tap()
        let item = app.descendants(matching: .any)["hg.more.tapGuard"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5)); sleep(1); shot("phone-more")
        item.tap(); sleep(2)

        spot.tap()
        XCTAssertTrue(key.waitForExistence(timeout: 2), "单击应出按钮"); shot("phone-key")
        XCTAssertTrue(playing(app), "单击不应暂停")
        XCTAssertTrue(key.waitForNonExistence(timeout: 6), "按钮应自动收起")
        XCTAssertTrue(playing(app))

        spot.tap(); XCTAssertTrue(key.waitForExistence(timeout: 2)); key.tap()
        waitPlaying(app, false, 4, "点按钮应暂停"); sleep(4)
        XCTAssertTrue(key.exists, "暂停时按钮应一直在"); shot("phone-paused")
        spot.tap(); sleep(1); XCTAssertFalse(playing(app), "暂停时点别处不应继续")
        key.tap(); waitPlaying(app, true, 4, "点按钮应继续")
        sleep(1); spot.doubleTap(); sleep(1); XCTAssertTrue(playing(app), "双击不应暂停")
    }

    /// 「更多」里没有返回格；左边缘右滑、点胶囊首页都能退出播放页
    func testMoreHasNoBack() throws {
        for way in ["edge", "home"] {
            let app = launch(fold: false)
            let surface = app.descendants(matching: .any)["hg.player.surface"].firstMatch
            XCTAssertTrue(surface.waitForExistence(timeout: 40))
            waitPlaying(app, true, 40, "没有开始播放")
            app.descendants(matching: .any)["hg.nav.more"].firstMatch.tap()
            XCTAssertTrue(app.descendants(matching: .any)["hg.more.side"].firstMatch.waitForExistence(timeout: 5))
            XCTAssertFalse(app.descendants(matching: .any)["hg.more.back"].firstMatch.exists)
            sleep(1); shot("noback-more")
            app.descendants(matching: .any)["hg.nav.more.close"].firstMatch.tap(); sleep(1)
            if way == "edge" {
                surface.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.4))
                    .press(forDuration: 0.05, thenDragTo: surface.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4)))
            } else {
                app.descendants(matching: .any)["hg.nav.tab.discover"].firstMatch.tap()
            }
            XCTAssertTrue(surface.waitForNonExistence(timeout: 6), "退不出播放页：\(way)")
            app.terminate()
        }
    }

    func testTrackpad() throws {
        let app = launch(fold: true)
        let pad = app.descendants(matching: .any)["hg.console.pad"].firstMatch
        XCTAssertTrue(pad.waitForExistence(timeout: 40))
        waitPlaying(app, true, 40, "没有开始播放")
        let spot = pad.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.25))
        let key = app.buttons["hg.player.playKey"]
        spot.tap(); waitPlaying(app, false, 4, "关着时单击应直接暂停")
        sleep(1); spot.tap(); waitPlaying(app, true, 4, "再单击应继续")

        let tile = app.buttons["hg.console.tapGuard"]
        for _ in 0..<4 where !tile.isHittable { app.buttons["hg.console.fill"].swipeLeft() }
        tile.tap(); sleep(2); shot("pad-on")

        spot.tap(); XCTAssertTrue(key.waitForExistence(timeout: 2), "单击应出按钮"); shot("pad-key")
        XCTAssertTrue(playing(app), "单击不应暂停")
        XCTAssertTrue(key.waitForNonExistence(timeout: 6), "按钮应自动收起")
        spot.tap(); XCTAssertTrue(key.waitForExistence(timeout: 2)); key.tap()
        waitPlaying(app, false, 4, "点按钮应暂停"); sleep(1); shot("pad-paused")
        XCTAssertEqual(app.buttons.matching(identifier: "hg.player.playKey").count, 1)
        key.tap(); waitPlaying(app, true, 4, "点按钮应继续")
        sleep(1); pad.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).doubleTap()
        sleep(1); XCTAssertTrue(playing(app), "双击不应暂停")
    }
}
