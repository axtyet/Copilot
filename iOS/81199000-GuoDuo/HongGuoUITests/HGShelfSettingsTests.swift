import XCTest

/// 专辑架上打开设置要停住盒面视频，关掉从原处接着放。
/// 停的位置和接着放的位置写在 App 的 hg-trace.log 里（「shelf 打开设置 / 关掉设置」），跑完对照两行秒数。
@MainActor
final class HGShelfSettingsTests: XCTestCase {
    private func run(waitBefore: UInt32, name: String) {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "discover"
        app.launchArguments += ["-hg.home.style.v1", "shelf", "-hg.home.style.migrated.v2", "YES", "-hg.shelf.autoplay", "YES"]
        app.launch()
        let more = app.descendants(matching: .any)["hg.nav.more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 30), "没有更多按钮")
        // 通知弹窗会盖住按钮：等的时候出来了就先关掉
        let ok = app.buttons["知道了"].firstMatch
        if waitBefore > 0, ok.waitForExistence(timeout: 8) { ok.tap(); _ = ok.waitForNonExistence(timeout: 5) }
        sleep(waitBefore); shot(app, name + "-before")
        more.tap()
        let bar = app.navigationBars["设置"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 8), "设置没打开")
        sleep(12); shot(app, name + "-settings")
        for _ in 0..<3 where bar.exists {
            bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
                .press(forDuration: 0.05, thenDragTo: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
            sleep(1)
        }
        XCTAssertFalse(bar.exists, "设置没关掉")
        sleep(5); shot(app, name + "-after")
        // 再开一次：位置应比上次往前走，证明关掉后确实在放
        more.tap(); XCTAssertTrue(bar.waitForExistence(timeout: 8)); sleep(1)
        app.terminate()
    }
    func testPlaying() { run(waitBefore: 15, name: "playing") }
    func testLoading() { run(waitBefore: 0, name: "loading") }
    private func shot(_ app: XCUIApplication, _ n: String) { let a = XCTAttachment(screenshot: app.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a) }
}
