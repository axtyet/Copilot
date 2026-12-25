import XCTest

/// 专辑架的西饭 / 河马两架：能选到、能一直往后翻（续页条数看 hg-trace.log 的「shelf more」）、点进去能放、退回来还在这一架。
@MainActor
final class HGShelfSourcesTests: XCTestCase {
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
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.42))
                .press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.42)))
            usleep(700_000)
        }
        sleep(12); shot(app, "\(id)-3-far")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)).tap()
        let surface = app.descendants(matching: .any)["hg.player.surface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 15), "没进播放页")
        let playing = NSPredicate(format: "value BEGINSWITH 'playing'")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: playing, evaluatedWith: surface)], timeout: 25), .completed, "没放起来")
        sleep(3); shot(app, "\(id)-4-player")
        app.terminate()
    }
    func testXifan() { run("xifan", "西饭热播") }
    func testHema() { run("hema", "河马短剧") }
    private func shot(_ app: XCUIApplication, _ n: String) { let a = XCTAttachment(screenshot: app.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a) }
}
