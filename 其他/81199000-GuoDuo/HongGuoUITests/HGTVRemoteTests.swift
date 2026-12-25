import XCTest

/// 电视遥控：设置 → 电视遥控 → 手输地址连上真电视 → 遥控页；更多面板有「投到电视」
/// 需要局域网里开着果多 TV：TEST_RUNNER_HG_TVR=192.168.1.100:8765；没给就只测页面
final class HGTVRemoteTests: XCTestCase {
    private func shot(_ n: String) { let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a) }

    func testRemotePage() throws {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "mine"
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let settings = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "设置")).firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 20)); settings.tap()
        app.openSettingsGroup("tv")
        let entry = app.buttons["settings.tvnow"].firstMatch
        for _ in 0..<6 where !entry.exists { app.swipeUp() }
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "设置里没有电视遥控"); entry.tap()
        XCTAssertTrue(app.navigationBars["电视遥控器"].waitForExistence(timeout: 5))
        sleep(5); shot("remote-list")
        guard let addr = ProcessInfo.processInfo.environment["HG_TVR"] else { return }
        app.addTV(addr)
        let open = app.buttons["tvnow.remote"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 15), "填了地址没列出电视"); shot("remote-found"); open.tap()
        let ok = app.buttons["tvpad.key.ok"].waitForExistence(timeout: 15)
        if !ok {
            app.navigationBars.firstMatch.tap()
            print("TVR texts=\(app.staticTexts.allElementsBoundByIndex.map(\.label))")
            shot("remote-fail")
        }
        XCTAssertTrue(ok, "没进遥控器")
        sleep(3); shot("remote-pad")
    }

    func testMoreHasCast() throws {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "feed"
        app.launchArguments += ["-hg.gestureGuide.v2", "YES", "-hg.immersive.auto.v2", "NO"]   // 首次的手势说明会挡住按钮
        app.launch()
        let more = app.descendants(matching: .any)["hg.nav.more"].firstMatch
        let notice = app.buttons["知道了"].firstMatch
        if notice.waitForExistence(timeout: 10) { notice.tap(); _ = notice.waitForNonExistence(timeout: 5) }
        XCTAssertTrue(more.waitForExistence(timeout: 40)); sleep(3); more.tap()
        XCTAssertTrue(app.descendants(matching: .any)["hg.more.tv"].firstMatch.waitForExistence(timeout: 5), "更多里没有投到电视")
        sleep(1); shot("more-white")
    }

    /// 老版本存过、没有令牌的电视：升级后「投到电视」直接投给它，不弹普通投屏
    func testOldTVStillCasts() throws {
        guard let addr = ProcessInfo.processInfo.environment["HG_TVR_OLD"] else { throw XCTSkip("没给假电视") }
        let p = addr.split(separator: ":")
        let old = "[{\"id\":\"old-tv\",\"name\":\"老版本存的电视\",\"host\":\"\(p[0])\",\"port\":\(p[1])}]"
        let hex = Data(old.utf8).map { String(format: "%02x", $0) }.joined()
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "feed"
        app.launchArguments += ["-hg.gestureGuide.v2", "YES", "-hg.immersive.auto.v2", "NO", "-hg.tvremote.devices.v1", "<\(hex)>"]
        app.launch()
        let more = app.descendants(matching: .any)["hg.nav.more"].firstMatch
        let notice = app.buttons["知道了"].firstMatch
        if notice.waitForExistence(timeout: 10) { notice.tap(); _ = notice.waitForNonExistence(timeout: 5) }
        XCTAssertTrue(more.waitForExistence(timeout: 40)); sleep(3); more.tap()
        XCTAssertTrue(app.descendants(matching: .any)["hg.more.tv"].firstMatch.waitForExistence(timeout: 5)); app.descendants(matching: .any)["hg.more.tv"].firstMatch.tap()
        sleep(4); shot("old-cast")
    }

    /// 真电视闭环：推荐页 更多 → 投到电视（打印手机进度，外面用 curl 核对电视）→ 设置 → 电视遥控 → 接到手机
    func testCastAndPull() throws {
        guard ProcessInfo.processInfo.environment["HG_TVR"] != nil else { throw XCTSkip("没给电视地址") }
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "feed"
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let more = app.buttons["hg.rail.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 40))
        sleep(12)   // 播一会儿，有进度
        more.tap()
        XCTAssertTrue(app.descendants(matching: .any)["hg.more.tv"].firstMatch.waitForExistence(timeout: 5)); app.descendants(matching: .any)["hg.more.tv"].firstMatch.tap()
        let done = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "已投到")).firstMatch
        let ok = done.waitForExistence(timeout: 25)
        print("CAST toast=\(app.staticTexts.allElementsBoundByIndex.map(\.label).filter { $0.contains("投") || $0.contains("电视") })")
        shot("cast-done")
        XCTAssertTrue(ok, "没投成功")
        sleep(4)
        // 回到我的 → 设置 → 电视遥控 → 我的电视 → 接到手机
        app.buttons["hg.player.close"].tap()
        sleep(2)
        app.buttons["我的"].firstMatch.tap()
        let settings = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "设置")).firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 10)); settings.tap()
        app.openSettingsGroup("tv")
        let entry = app.buttons["settings.tvnow"].firstMatch
        for _ in 0..<6 where !entry.exists { app.swipeUp() }
        entry.tap()
        let pull = app.buttons["tvnow.pull"]
        XCTAssertTrue(pull.waitForExistence(timeout: 10), "遥控页没显示电视在播")
        sleep(2); shot("pad-playing")
        pull.tap()
        XCTAssertTrue(app.buttons["hg.rail.more"].waitForExistence(timeout: 20) || app.otherElements["hg.player.surface"].waitForExistence(timeout: 5), "没接到手机")
        sleep(5)
        print("PULL surface=\(app.otherElements["hg.player.surface"].value as? String ?? "?") ep=\(app.staticTexts.allElementsBoundByIndex.map(\.label).filter { $0.contains("第") }.prefix(3))")
        shot("pulled")
    }

    /// 设了密码的电视：先问密码，进去后方向键、暂停、下一集都要发到电视（外面看假电视日志核对）
    /// `TEST_RUNNER_HG_TVR_LOCKED` = 带密码 1234 的假电视
    func testPasswordAndKeys() throws {
        guard let addr = ProcessInfo.processInfo.environment["HG_TVR_LOCKED"] else { throw XCTSkip("没给带密码的假电视") }
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "mine"
        app.launch()
        let settings = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "设置")).firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 20)); settings.tap()
        app.openSettingsGroup("tv")
        XCTAssertTrue(app.buttons["settings.tvnow"].firstMatch.waitForExistence(timeout: 5)); app.buttons["settings.tvnow"].firstMatch.tap()
        app.addTV(addr)
        let ask = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "密码")).firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 12), "没提示要密码"); shot("locked"); ask.tap()
        let f = app.alerts.secureTextFields.firstMatch
        XCTAssertTrue(f.waitForExistence(timeout: 5)); f.typeText("1234")
        app.alerts.buttons.allElementsBoundByIndex.first { $0.label != "取消" }?.tap()
        let open = app.buttons["tvnow.remote"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 12), "密码对了没解锁"); open.tap()
        XCTAssertTrue(app.buttons["tvpad.key.ok"].waitForExistence(timeout: 10))
        for k in ["tvpad.toggle", "tvpad.next", "tvpad.key.up", "tvpad.key.ok", "tvpad.key.back"] { app.buttons[k].firstMatch.tap(); sleep(2) }
        shot("keys"); XCTAssertFalse(app.staticTexts["tvpad.note"].exists, "按键报错")
    }

    /// 老版本存过的电视，换成共用模块后还在：列表里要能看到它
    func testOldPairedTVKept() throws {
        guard let addr = ProcessInfo.processInfo.environment["HG_TVR_OLD"] else { throw XCTSkip("没给假电视") }
        let p = addr.split(separator: ":")
        let old = "[{\"id\":\"old-tv\",\"name\":\"老版本存的电视\",\"host\":\"\(p[0])\",\"port\":\(p[1]),\"model\":\"X\"}]"
        let hex = Data(old.utf8).map { String(format: "%02x", $0) }.joined()
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "mine"
        app.launchArguments += ["-hg.tvremote.devices.v1", "<\(hex)>"]
        app.launch()
        let settings = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "设置")).firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 20)); settings.tap()
        app.openSettingsGroup("tv")
        let entry = app.buttons["settings.tvnow"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5)); entry.tap()
        let kept = app.staticTexts["老版本存的电视"].waitForExistence(timeout: 12); shot("old-kept")
        XCTAssertTrue(kept, "老版本存过的电视不见了")
    }
}

extension XCUIApplication {
    /// 遥控器列表 → 手动填电视地址
    func addTV(_ addr: String) {
        let manual = buttons["tvnow.manual"].firstMatch
        for _ in 0..<5 where !(manual.exists && manual.isHittable) { swipeUp() }
        manual.tap()
        let f = alerts.textFields.firstMatch
        XCTAssertTrue(f.waitForExistence(timeout: 5)); f.typeText(addr)
        alerts.buttons.allElementsBoundByIndex.first { $0.label != "取消" }?.tap()
        for _ in 0..<3 { swipeDown() }
    }
}
