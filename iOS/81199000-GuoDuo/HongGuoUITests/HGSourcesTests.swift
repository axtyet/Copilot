import XCTest

/// 我的片源：添加直播源 → 选台播放；连接 NAS（快速连接）→ 点片播放。
/// 地址从环境变量传，不写进仓库：TEST_RUNNER_HG_LIVE_URL / TEST_RUNNER_HG_NAS_URL
final class HGSourcesTests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private func shot(_ n: String) { let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a) }
    private func open() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "mine"
        app.launch()
        let row = app.descendants(matching: .any)["hg.mine.sources"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20)); shot("1-mine"); row.tap()
        XCTAssertTrue(app.buttons["hg.sources.add"].waitForExistence(timeout: 10)); shot("2-sources")
        return app
    }

    func testLive() throws {
        guard let url = env["HG_LIVE_URL"] else { throw XCTSkip("没给 HG_LIVE_URL") }
        let app = open()
        app.buttons["hg.sources.add"].tap()
        let f = app.textFields["hg.live.url"]; XCTAssertTrue(f.waitForExistence(timeout: 5)); f.tap(); f.typeText(url)
        app.buttons["hg.live.save"].tap()
        let m = app.staticTexts["hg.source.message"]
        let done = expectation(for: NSPredicate(format: "label CONTAINS '已添加'"), evaluatedWith: m)
        wait(for: [done], timeout: 60)
        app.buttons["hg.live.save"].tap()
        let s = app.descendants(matching: .any)["hg.sources.live"].firstMatch
        XCTAssertTrue(s.waitForExistence(timeout: 10)); sleep(3); shot("3-added")
        s.tap()
        // 可以指定一个台（要在第一屏里）：TEST_RUNNER_HG_LIVE_CHANNEL
        let all = app.buttons.matching(identifier: "hg.channel")
        let c = env["HG_LIVE_CHANNEL"].map { all.matching(NSPredicate(format: "label CONTAINS %@", $0)).firstMatch } ?? all.firstMatch
        XCTAssertTrue(c.waitForExistence(timeout: 30)); sleep(3); shot("4-channels"); c.tap()
        sleep(18); shot("5-playing")
        XCTAssertFalse(app.alerts.firstMatch.exists, "没放出来：\(app.alerts.firstMatch.staticTexts.allElementsBoundByIndex.map(\.label))")
        XCTAssertFalse(c.isHittable, "播放器没打开")
    }

    func testNAS() throws {
        guard let url = env["HG_NAS_URL"] else { throw XCTSkip("没给 HG_NAS_URL") }
        let app = open()
        app.buttons["hg.sources.connect"].tap()
        let f = app.textFields["hg.nas.address"]; XCTAssertTrue(f.waitForExistence(timeout: 5)); f.tap(); f.typeText(url)
        app.buttons["hg.nas.submit"].tap()
        let code = app.staticTexts["hg.nas.code"]
        XCTAssertTrue(code.waitForExistence(timeout: 20)); shot("3-code")
        print("HGCODE=\(code.label)=")
        let nas = app.descendants(matching: .any)["hg.sources.nas"].firstMatch
        XCTAssertTrue(nas.waitForExistence(timeout: 120)); sleep(1); nas.tap()
        let all = app.descendants(matching: .any)["hg.nas.all"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 20)); all.tap()
        let items = app.buttons.matching(identifier: "hg.nas.item")
        XCTAssertTrue(items.firstMatch.waitForExistence(timeout: 20)); sleep(2); shot("4-grid")
        print("HGITEMS \(items.allElementsBoundByIndex.map { "\($0.label) \($0.frame)" })")
        // 一部能直接放的、一部要 NAS 转的（名字里带 MKV）
        for (i, kind) in ["MKV", "HEVC", "HI10P", "MP4"].enumerated() {
            let cell = items.matching(NSPredicate(format: "label CONTAINS %@", kind)).firstMatch
            guard cell.exists else { continue }
            cell.tap(); sleep(22); shot("5-play-\(i)")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); sleep(1); shot("6-controls-\(i)")
            let close = app.buttons.matching(NSPredicate(format: "label IN {'Close', '关闭', 'Done', '完成'} OR identifier CONTAINS[c] 'close'")).firstMatch
            if !close.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
            XCTAssertTrue(close.waitForExistence(timeout: 5)); close.tap(); sleep(3)
        }
        app.navigationBars.buttons.firstMatch.tap(); sleep(3); shot("7-resume")
    }
}
