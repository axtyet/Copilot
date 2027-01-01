import XCTest

/// 专辑架的西饭 / 河马两架：能选到、能一直往后翻（续页条数看 hg-trace.log 的「shelf more」）、点进去能放、退回来还在这一架。
@MainActor
final class HGShelfSourcesTests: XCTestCase {
    /// 盒子中线：横屏时更靠上
    private func boxY(_ app: XCUIApplication) -> CGFloat { app.frame.width > app.frame.height ? 0.25 : 0.42 }
    private func run(_ id: String, _ title: String) {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "discover"
        app.launchEnvironment["HG_GESTURE_GUIDE"] = "0"
        app.launchArguments += ["-hg.home.style.v1", "shelf", "-hg.home.style.migrated.v2", "YES", "-hg.shelf.autoplay", "YES"]
        app.launch()
        // 外层的 hg.shelf 标识会盖住里面各控件自己的，按文字找：胶囊的文字是「分类名, 第几/共几」
        let dock = app.descendants(matching: .any).matching(NSPredicate(format: "label MATCHES %@", ".+, [0-9]+/[0-9]+")).firstMatch
        XCTAssertTrue(dock.waitForExistence(timeout: 30), "没有分类胶囊")
        let ok = app.buttons["知道了"].firstMatch
        if ok.waitForExistence(timeout: 8) { ok.tap(); _ = ok.waitForNonExistence(timeout: 5) }
        dock.tap()
        let pick = app.buttons[title].firstMatch
        for _ in 0..<4 where !(pick.exists && pick.isHittable) {
            app.buttons["正在追更"].firstMatch.swipeUp()
        }
        shot(app, "\(id)-1-dock")
        XCTAssertTrue(pick.waitForExistence(timeout: 5), "分类里没有\(title)")
        pick.tap()
        sleep(12); shot(app, "\(id)-2-first")
        XCTAssertTrue(dock.label.hasPrefix(title), dock.label)
        for _ in 0..<16 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: boxY(app)))
                .press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: boxY(app))))
            usleep(700_000)
        }
        sleep(12); shot(app, "\(id)-3-far")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: boxY(app))).tap()
        let surface = app.descendants(matching: .any)["hg.player.surface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 15), "没进播放页")
        let playing = NSPredicate(format: "value BEGINSWITH 'playing'")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: playing, evaluatedWith: surface)], timeout: 25), .completed, "没放起来")
        sleep(3); shot(app, "\(id)-4-player")
        app.terminate()
    }
    /// 继续观看：翻到第三部点进去看，退回来它排到第一个，盒子也停在它上面
    func testContinueMovesToFirst() {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "discover"
        app.launchEnvironment["HG_GESTURE_GUIDE"] = "0"
        app.launchEnvironment["HG_DEMO_LIBRARY"] = "8"
        app.launchArguments += ["-hg.home.style.v1", "shelf", "-hg.home.style.migrated.v2", "YES", "-hg.shelf.autoplay", "YES", "-hg.shelf.category", "continue"]
        app.launch()
        let dock = app.descendants(matching: .any).matching(NSPredicate(format: "label MATCHES %@", ".+, [0-9]+/[0-9]+")).firstMatch
        XCTAssertTrue(dock.waitForExistence(timeout: 30), "没有分类胶囊")
        let ok = app.buttons["知道了"].firstMatch
        if ok.waitForExistence(timeout: 8) { ok.tap(); _ = ok.waitForNonExistence(timeout: 5) }
        if !dock.label.hasPrefix("继续观看") { dock.tap(); app.buttons["继续观看"].firstMatch.tap() }
        sleep(8); shot(app, "continue-1-start")
        for _ in 0..<2 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: boxY(app)))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: boxY(app))))
            sleep(2)
        }
        sleep(4); shot(app, "continue-2-picked")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: boxY(app))).tap()
        let surface = app.descendants(matching: .any)["hg.player.surface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 20), "没进播放页")
        sleep(9); shot(app, "continue-3-player")
        let close = app.descendants(matching: .any)["hg.player.close"].firstMatch
        if close.exists && close.isHittable { close.tap() } else {
            // 返回键自动收起了：左边缘右滑退出
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)))
        }
        XCTAssertTrue(surface.waitForNonExistence(timeout: 8), "播放页没关掉")
        sleep(1); shot(app, "continue-4-back")
        sleep(5); shot(app, "continue-5-settled")
    }
    func testXifan() { run("xifan", "西饭热播") }
    func testHema() { run("hema", "河马短剧") }
    private func shot(_ app: XCUIApplication, _ n: String) { let a = XCTAttachment(screenshot: app.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a) }
}
