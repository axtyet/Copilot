import XCTest

/// 遥控整个电视（网络调试）。要给测试机地址才跑，会真的按键、待机：
/// `TEST_RUNNER_HG_DESK_ADDR`（ip:调试端口）；`TEST_RUNNER_HG_TVR`（ip:果多 TV 端口，可选）。只对测试机用。
/// 电视有没有反应在外面用 adb 看（前台 App / 亮屏 / 音量），每次按键耗时在 App 的 hg-trace.log 里（tvsys）。
final class HGTVSystemRemoteTests: XCTestCase {
    private func shot(_ app: XCUIApplication, _ n: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a)
    }
    private func openRemote(args: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "mine"
        app.launchArguments += args; app.launch()
        let ok = app.buttons["知道了"].firstMatch
        if ok.waitForExistence(timeout: 6) { ok.tap(); _ = ok.waitForNonExistence(timeout: 5) }
        let settings = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "设置")).firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 20)); settings.tap()
        app.openSettingsGroup("tv")
        let link = app.buttons["settings.tvnow"].firstMatch
        for _ in 0..<6 where !(link.exists && link.isHittable) { app.swipeUp() }
        XCTAssertTrue(link.waitForExistence(timeout: 5)); link.tap()
        XCTAssertTrue(app.navigationBars["电视遥控器"].waitForExistence(timeout: 5))
        return app
    }
    private func openPicker(_ app: XCUIApplication) {
        let other = app.descendants(matching: .any).matching(identifier: "tvnow.other").firstMatch
        for _ in 0..<5 where !(other.exists && other.isHittable) { app.swipeUp() }
        other.tap(); XCTAssertTrue(app.navigationBars["遥控其他电视"].waitForExistence(timeout: 5))
    }
    private func type(_ app: XCUIApplication, _ id: String, _ text: String) {
        let f = app.textFields[id]
        for _ in 0..<6 where !(f.exists && f.isHittable) { app.swipeUp() }
        XCTAssertTrue(f.waitForExistence(timeout: 5)); f.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { f.tap(); _ = app.keyboards.firstMatch.waitForExistence(timeout: 3) }
        f.typeText(text)
    }
    private func waitReady(_ app: XCUIApplication, _ name: String) {
        let ok = app.staticTexts["正在控制整个电视"].waitForExistence(timeout: 20)
        shot(app, name); XCTAssertTrue(ok, "没连上整个电视")
    }
    private func press(_ app: XCUIApplication, _ k: String, _ times: Int = 1, wait: UInt32 = 3) {
        let b = app.buttons["tvpad.key.\(k)"].firstMatch
        for _ in 0..<4 where !(b.exists && b.isHittable) { app.swipeUp() }
        XCTAssertTrue(b.exists, "没有按键 \(k)")
        for _ in 0..<times { b.tap() }
        sleep(wait)
    }

    /// 只走网络调试，电视上不需要果多 TV
    func testSystemOnly() throws {
        guard let addr = ProcessInfo.processInfo.environment["HG_DESK_ADDR"] else { throw XCTSkip("没给 HG_DESK_ADDR") }
        let app = openRemote()
        openPicker(app); type(app, "tvpick.address", "abc"); app.buttons["tvpick.connect"].tap()
        XCTAssertTrue(app.staticTexts["IP 格式不对，应类似 192.168.1.20"].waitForExistence(timeout: 3))
        let f = app.textFields["tvpick.address"]
        f.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3) + addr)
        shot(app, "sys-list"); app.buttons["tvpick.connect"].tap()
        waitReady(app, "sys-ready")
        press(app, "home"); press(app, "down", 3); press(app, "right", 5); press(app, "ok"); press(app, "back"); press(app, "menu"); press(app, "back")
        press(app, "vol_up", 3); press(app, "vol_down", 2); press(app, "mute"); press(app, "mute")
        press(app, "power", wait: 5); press(app, "power", wait: 5)
        shot(app, "sys-keys")
        // 切到后台再回来要自动接上
        XCUIApplication(bundleIdentifier: "com.apple.Preferences").activate(); sleep(5); app.activate()
        waitReady(app, "sys-resume"); press(app, "home")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["电视遥控器"].waitForExistence(timeout: 5)); shot(app, "sys-recent")
    }

    /// 连不上：给原因和重试，按键不可点
    func testUnreachable() throws {
        let app = openRemote(args: ["-hg.tvremote.devices.v1", "<5b5d>"])   // 空列表，免得同地址的假电视混进来
        openPicker(app); type(app, "tvpick.address", "127.0.0.1:5999"); app.buttons["tvpick.connect"].tap()
        XCTAssertTrue(app.staticTexts["没连上电视"].waitForExistence(timeout: 20)); shot(app, "sys-fail")
        XCTAssertFalse(app.buttons["tvpad.key.ok"].isEnabled)
        XCTAssertTrue(app.buttons["tvpad.system.on"].exists)
    }

    /// 绑了果多 TV、又连过网络调试：进去自动控制整个电视，「打开果多」能把果多叫回来
    func testWithGuoDuo() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["HG_DESK_ADDR"] != nil, let tvr = env["HG_TVR"] else { throw XCTSkip("没给地址") }
        let app = openRemote()
        // 一律手输：局域网发现会把「我的电视」的地址刷成模拟器内部地址（10.0.2.x），手机访问不到
        app.addTV(tvr); app.buttons["tvnow.remote"].firstMatch.tap()
        waitReady(app, "both-ready")
        press(app, "home", wait: 5); shot(app, "both-home")
        press(app, "app", wait: 8); press(app, "down", 2); press(app, "back"); shot(app, "both-guoduo")
    }
}
