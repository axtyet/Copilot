import XCTest

/// 贴地址自动识别 → 首页专辑架选分类 → 播放。
/// 测试片源的地址从环境变量传，不写进仓库：TEST_RUNNER_HG_VOD_BASE（本机假片源）/ TEST_RUNNER_HG_VOD_URL（任意一个真地址）
@MainActor
final class HGVodSourceTests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private func shot(_ n: String) { let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a) }
    private func launch(_ tab: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = tab
        app.launchEnvironment["HG_GESTURE_GUIDE"] = "0"
        app.launchArguments += ["-hg.home.style.v1", "shelf", "-hg.home.style.migrated.v2", "YES"]
        app.launch()
        return app
    }
    /// 贴一个地址，返回识别结果那句话
    private func add(_ app: XCUIApplication, _ url: String, wait: TimeInterval = 60) -> String {
        let b = app.buttons["hg.sources.add"]; XCTAssertTrue(b.waitForExistence(timeout: 15)); b.tap()
        let f = app.textFields["hg.live.url"]; XCTAssertTrue(f.waitForExistence(timeout: 5)); f.tap(); f.typeText(url)
        app.buttons["hg.live.save"].tap()
        let m = app.staticTexts["hg.source.message"]
        let end = Date().addingTimeInterval(wait)
        var text = ""
        repeat { sleep(1); text = m.exists ? m.label : "" } while Date() < end && (text.isEmpty || text.hasPrefix("正在") || text.hasPrefix("试放") || text.contains("正在"))
        print("HGFOUND \(url) => \(text)")
        shot("found-\(text.prefix(12))")
        app.navigationBars.buttons.matching(NSPredicate(format: "label IN {'取消', '关闭'}")).firstMatch.tap()
        sleep(1)
        return text
    }
    private func openSources() -> XCUIApplication {
        let app = launch("mine")
        let row = app.descendants(matching: .any)["hg.mine.sources"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20)); row.tap()
        return app
    }

    func test1Detect() throws {
        guard let base = env["HG_VOD_BASE"] else { throw XCTSkip("没给 HG_VOD_BASE") }
        let app = openSources()
        for (path, want) in [("/jar.json", "安卓插件"), ("/parse/", "解析"), ("/dead/", "放不出来"), ("/live.m3u", "1 个频道"),
                             ("/xml/", "已添加 1 个站"), ("/", "已添加 1 个站"), ("/tvbox.json", "已添加 2 个站")] {
            let got = add(app, base + path)
            XCTAssertTrue(got.contains(want), "\(path) 得到：\(got)")
        }
        shot("list")
    }

    func test2ShelfPlay() throws {
        guard env["HG_VOD_BASE"] != nil else { throw XCTSkip("没给 HG_VOD_BASE") }
        let app = launch("discover")
        play(app, group: "好站", kind: "动作片", series: false)
        play(app, group: "好站", kind: "国产剧", series: true)
    }

    /// 贴 NAS 地址 → 自动跳到登录 → 挑影库放到首页 → 选题材播放
    func test4NAS() throws {
        guard let base = env["HG_VOD_BASE"] else { throw XCTSkip("没给 HG_VOD_BASE") }
        var app = openSources()
        let b = app.buttons["hg.sources.add"]; XCTAssertTrue(b.waitForExistence(timeout: 15))
        if !app.descendants(matching: .any)["hg.sources.nas.library"].firstMatch.waitForExistence(timeout: 3) {
            b.tap()
            let f = app.textFields["hg.live.url"]; XCTAssertTrue(f.waitForExistence(timeout: 5)); f.tap(); f.typeText(base + "/jf/")
            app.buttons["hg.live.save"].tap()
            let a = app.textFields["hg.nas.address"]; XCTAssertTrue(a.waitForExistence(timeout: 20), "没跳到 NAS 登录"); shot("nas-login")
            XCTAssertTrue((a.value as? String ?? "").contains("/jf"))
            app.buttons["密码登录"].firstMatch.tap()
            let u = app.textFields["用户名"]; XCTAssertTrue(u.waitForExistence(timeout: 5)); u.tap(); u.typeText("t")
            app.buttons["hg.nas.submit"].tap()
        }
        // 登录完自动弹出挑影库，默认全开；关掉第二个
        let done = app.buttons["hg.nas.pick.done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 20), "登录后没弹出挑影库")
        let picks = app.switches.matching(identifier: "hg.nas.pick")
        XCTAssertTrue(picks.element(boundBy: 1).waitForExistence(timeout: 20))
        XCTAssertEqual(picks.element(boundBy: 0).value as? String, "1"); XCTAssertEqual(picks.element(boundBy: 1).value as? String, "1")
        let off = picks.element(boundBy: 1)
        off.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap(); sleep(1); shot("nas-pick")
        XCTAssertEqual(off.value as? String, "0")
        done.tap(); sleep(2); shot("nas-library")
        app.terminate(); app = launch("discover")
        play(app, group: "大片库", kind: "动作", series: false)
        XCTAssertFalse(app.buttons["别的库"].exists)
    }

    func test3Real() throws {
        guard let url = env["HG_VOD_URL"] else { throw XCTSkip("没给 HG_VOD_URL") }
        _ = add(openSources(), url, wait: 120)
    }

    /// 真的点播源：贴地址 → 首页分组 → 选分类 → 播放
    func test5Archive() throws {
        guard let url = env["HG_ARCHIVE_URL"] else { throw XCTSkip("没给 HG_ARCHIVE_URL") }
        var app = openSources()
        let got = add(app, url, wait: 120)
        XCTAssertTrue(got.contains("已添加 1 个站"), got)
        app.terminate(); app = launch("discover")
        play(app, group: "互联网档案馆", kind: env["HG_ARCHIVE_KIND"] ?? "国产老片", series: false, wait: 40)
    }

    /// 和短剧同一个播放页：横滑快进、长按 2 倍速下滑锁定都要能用
    private func gestures(_ app: XCUIApplication, _ kind: String) {
        let s = app.descendants(matching: .any)["hg.player.surface"].firstMatch
        XCTAssertTrue(s.waitForExistence(timeout: 5), "不是同一个播放页")
        if (s.value as? String)?.hasPrefix("playing") != true { app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).tap(); sleep(2) }
        XCTAssertTrue((s.value as? String ?? "").hasPrefix("playing"), "没在播")
        let p = { (x: Double, y: Double) in app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        p(0.4, 0.35).press(forDuration: 1.2, thenDragTo: p(0.4, 0.6), withVelocity: 300, thenHoldForDuration: 0.2)
        let badge = app.staticTexts["hg.player.boostBadge"].firstMatch
        XCTAssertTrue(badge.waitForExistence(timeout: 3), "长按倍速没反应"); shot("boost-\(kind)")
        p(0.4, 0.6).press(forDuration: 1.2, thenDragTo: p(0.4, 0.35), withVelocity: 300, thenHoldForDuration: 0.2)
        XCTAssertTrue(badge.waitForNonExistence(timeout: 4), "上滑没解锁")
        p(0.3, 0.45).press(forDuration: 0.05, thenDragTo: p(0.6, 0.45), withVelocity: 400, thenHoldForDuration: 0.5)
        sleep(1); shot("seek-\(kind)")
        XCTAssertTrue((s.value as? String ?? "").hasPrefix("playing"), "快进后没接着放")
    }

    private func play(_ app: XCUIApplication, group: String, kind: String, series: Bool, wait: UInt32 = 12) {
        // 全新安装第一次打开会弹通知，先关掉再点
        let notice = app.buttons["知道了"].firstMatch
        if notice.waitForExistence(timeout: 8) { notice.tap(); sleep(1) }
        let dock = app.descendants(matching: .any).matching(NSPredicate(format: "label MATCHES %@", ".+, [0-9]+/[0-9]+")).firstMatch
        XCTAssertTrue(dock.waitForExistence(timeout: 30), "没有分类胶囊")
        let ok = app.buttons["知道了"].firstMatch
        if ok.waitForExistence(timeout: 5) { ok.tap(); _ = ok.waitForNonExistence(timeout: 5) }
        dock.tap(); sleep(1)
        let g = app.buttons[group].firstMatch; XCTAssertTrue(g.waitForExistence(timeout: 5), "没有分组 \(group)"); g.tap(); sleep(1)
        shot("dock-\(kind)")
        let k = app.buttons[kind].firstMatch; XCTAssertTrue(k.waitForExistence(timeout: 5), "没有分类 \(kind)"); k.tap()
        sleep(4); shot("shelf-\(kind)")
        XCTAssertTrue(dock.label.hasPrefix(kind), dock.label)
        // 横屏时盒子更靠上
        let wide = app.frame.width > app.frame.height
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: wide ? 0.25 : 0.42)).tap()
        if series {
            let e = app.buttons.matching(identifier: "hg.vod.episode").element(boundBy: 1)
            XCTAssertTrue(e.waitForExistence(timeout: 10), "没进选集页"); shot("detail"); e.tap()
        }
        sleep(wait); shot("playing-\(kind)")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); sleep(1); shot("controls-\(kind)")
        XCTAssertFalse(app.alerts.firstMatch.exists, "没放出来")
        gestures(app, kind)
        let s = app.descendants(matching: .any)["hg.player.surface"].firstMatch
        let p = { (x: Double, y: Double) in app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        if series {   // 从第 2 集进来，上滑到第 3 集
            p(0.4, 0.7).press(forDuration: 0.02, thenDragTo: p(0.4, 0.2), withVelocity: 1200, thenHoldForDuration: 0)
            let third = NSPredicate(format: "value == 'playing-3'")
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: third, object: s)], timeout: 15), .completed, "上滑没换集：\(s.value ?? "")")
            shot("next-\(kind)")
        }
        // 暂停出菜单：没有清晰度、弹幕、投屏这些短剧才有的
        let more = app.descendants(matching: .any)["hg.nav.more"].firstMatch
        // 播放中菜单 5 秒后自己藏，先停住再点
        if (s.value as? String ?? "").hasPrefix("playing") { p(0.4, 0.5).tap(); sleep(1) }
        XCTAssertEqual(s.value as? String, "idle", "单击没暂停")
        XCTAssertTrue(more.waitForExistence(timeout: 5), "菜单没出来"); sleep(1); more.tap(); sleep(1); shot("more-\(kind)")
        XCTAssertTrue(app.descendants(matching: .any)["hg.more.rate"].firstMatch.exists, "更多里没有倍速")
        XCTAssertFalse(app.descendants(matching: .any)["hg.more.quality"].firstMatch.exists)
        app.descendants(matching: .any)["hg.nav.more.close"].firstMatch.tap(); sleep(1)
        // 左缘右滑退出
        p(0.005, 0.5).press(forDuration: 0.02, thenDragTo: p(0.8, 0.5), withVelocity: 1200, thenHoldForDuration: 0)
        XCTAssertTrue(s.waitForNonExistence(timeout: 6), "退不出播放页"); sleep(1)
        if series { shot("detail-after") }
    }
}
