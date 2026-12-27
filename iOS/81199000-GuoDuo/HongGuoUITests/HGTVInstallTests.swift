import XCTest

/// 「我的 → 安装到电视」：局域网找到电视 → 点安装 → 下载 → 推送 → 装完。
/// 需要真电视在线：`TEST_RUNNER_HG_TV_IP` 指定其 IP；没给就跳过。默认走线上清单，调试可用 `TEST_RUNNER_HG_TV_MANIFEST` 覆盖。
final class HGTVInstallTests: XCTestCase {
    private func shot(_ app: XCUIApplication, _ n: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a)
    }

    private func openPage(_ app: XCUIApplication) {
        // 入口在「我的 → 设置 → 设备」（2026-11-26 合进设置页重排）
        let settings = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "设置")).firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 20), "「我的」里没有设置入口"); settings.tap()
        app.openSettingsGroup("tv")
        let link = app.buttons["settings.tvInstall"].firstMatch
        for _ in 0..<6 where !link.exists { app.swipeUp() }
        XCTAssertTrue(link.waitForExistence(timeout: 5), "设置里没有「安装到电视」入口")
        link.tap()
    }

    func testManualIPValidation() throws {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "mine"
        app.launchArguments += ["-hg.tv.tutorialSeen", "YES"]   // 首次进页会弹教程盖住输入框
        app.launch()
        openPage(app)
        let ip = app.textFields["dtv.tv.ip"]
        XCTAssertTrue(ip.waitForExistence(timeout: 8))
        // 页面在 sheet 里推进来，刚出现时点一下可能还没拿到焦点，等键盘出来再输
        ip.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { ip.tap(); _ = app.keyboards.firstMatch.waitForExistence(timeout: 3) }
        ip.typeText("abc")
        app.buttons["dtv.tv.connect"].tap()
        XCTAssertTrue(app.staticTexts["IP 格式不对，应类似 192.168.1.20"].waitForExistence(timeout: 3), "非法 IP 没有提示")
        shot(app, "tv-bad-ip")
    }

    /// 列表跟官网后台走：`TEST_RUNNER_HG_TV_CATALOG` 清单地址，`TEST_RUNNER_HG_TV_EXPECT` 应出现的应用名，逗号分隔
    func testCatalog() throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["HG_TV_CATALOG"], let names = env["HG_TV_EXPECT"] else { throw XCTSkip("没给 HG_TV_CATALOG") }
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "mine"
        app.launchArguments += ["-hg.tv.tutorialSeen", "YES", "-hg.tv.catalog.url", url]
        app.launch()
        openPage(app)
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dtv.tv.app.'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 12), "没有应用列表")
        sleep(2)
        shot(app, "tv-catalog")
        XCTAssertEqual(rows.count, names.split(separator: ",").count)
        for (i, n) in names.split(separator: ",").enumerated() {
            let row = rows.element(boundBy: i)
            XCTAssertTrue(row.label.contains(n), "第 \(i + 1) 个是 \(row.label)")
            row.tap(); XCTAssertTrue(row.isSelected, "点了没选中")
        }
    }

    /// 选清单里的一个应用，手填地址装过去：`TEST_RUNNER_HG_TV_CATALOG`、`TEST_RUNNER_HG_TV_APP`（清单里的 id）、`TEST_RUNNER_HG_TV_ADDR`（IP:端口）
    func testInstallFromCatalog() throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["HG_TV_CATALOG"], let id = env["HG_TV_APP"], let addr = env["HG_TV_ADDR"] else { throw XCTSkip("没给 HG_TV_APP / HG_TV_ADDR") }
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "mine"
        app.launchArguments += ["-hg.tv.tutorialSeen", "YES", "-hg.tv.catalog.url", url]
        app.launch()
        openPage(app)
        let row = app.buttons["dtv.tv.app.\(id)"]
        XCTAssertTrue(row.waitForExistence(timeout: 12), "清单里没有 \(id)"); row.tap()
        let ip = app.textFields["dtv.tv.ip"]
        for _ in 0..<4 where !ip.isHittable { app.swipeUp() }
        ip.tap(); _ = app.keyboards.firstMatch.waitForExistence(timeout: 3)
        ip.typeText(addr); app.buttons["dtv.tv.connect"].tap()
        let done = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH '已安装到电视' OR label CONTAINS '已更新到'")).firstMatch
        let ok = done.waitForExistence(timeout: 120)
        shot(app, "tv-catalog-install")
        XCTAssertTrue(ok, "没装成功")
    }

    func testDiscoverAndInstall() throws {
        let env = ProcessInfo.processInfo.environment
        guard let tvIP = env["HG_TV_IP"] else { throw XCTSkip("没给 HG_TV_IP") }
        let manifest = env["HG_TV_MANIFEST"]   // 不给就走线上清单（真实用户路径）
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "mine"
        app.launchArguments += ["-hg.tv.tutorialSeen", "YES"]
        if let manifest { app.launchArguments += ["-hg.tv.manifest.guoduo", manifest] }
        app.launch()
        openPage(app)
        // 局域网扫描应当自己找到这台电视（不靠手填）
        let row = app.buttons["dtv.tv.device.\(tvIP)"]
        let found = row.waitForExistence(timeout: 25)
        shot(app, "tv-list")
        XCTAssertTrue(found, "Bonjour 没扫到电视 \(tvIP)")
        row.tap()
        let done = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH '已安装到电视'")).firstMatch, upd = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已更新到'")).firstMatch
        let fail = app.staticTexts["没装成功"].firstMatch
        let end = Date().addingTimeInterval(90)
        var sawProgress = false
        while Date() < end, !done.exists, !upd.exists, !fail.exists {
            if app.progressIndicators.count > 0 { sawProgress = true }
            usleep(300_000)
        }
        XCTAssertTrue(app.staticTexts["已在电视上打开，用遥控器就能用了。"].waitForExistence(timeout: 15), "装完没有把电视版拉起来")
        shot(app, "tv-result")
        XCTAssertFalse(fail.exists, "安装失败")
        XCTAssertTrue(done.exists || upd.exists, "90 秒内没装完")
        XCTAssertTrue(sawProgress)
    }
}
