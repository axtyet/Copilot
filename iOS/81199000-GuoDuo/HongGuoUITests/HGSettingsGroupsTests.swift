import XCTest

extension XCUIApplication {
    /// 设置首页 → 某个分类页（playback / danmaku / menu / tv / help）
    func openSettingsGroup(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let g = buttons["hg.settings.group.\(id)"].firstMatch
        for _ in 0..<6 where !(g.exists && g.isHittable) { swipeUp() }
        XCTAssertTrue(g.waitForExistence(timeout: 5), "设置里没有分类 \(id)", file: file, line: line)
        g.tap()
    }
}

/// 设置首页只留常用项 + 分类入口；每个分类页都能进、细项都在、能退回
final class HGSettingsGroupsTests: XCTestCase {
    private func shot(_ n: String) { let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a) }

    func testGroups() throws {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "mine"
        app.launch()
        let ok = app.buttons["知道了"].firstMatch
        if ok.waitForExistence(timeout: 6) { ok.tap(); _ = ok.waitForNonExistence(timeout: 5) }
        let s = app.buttons["hg.mine.settings"].firstMatch
        XCTAssertTrue(s.waitForExistence(timeout: 20)); s.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5)); sleep(2); shot("home")
        let groups: [(String, String, [String])] = [
            ("playback", "播放与沉浸", ["hg.settings.quality", "hg.settings.rate", "hg.settings.fill", "hg.settings.ambient", "hg.settings.nowPlayingCard", "hg.settings.watchCare", "hg.settings.autoImmersive", "hg.settings.cameraRing", "hg.settings.ringTint"]),
            ("danmaku", "弹幕", ["hg.settings.danmakuPlacement", "hg.settings.danmakuLines"]),
            ("menu", "菜单与手势", ["hg.settings.navTint", "hg.settings.capsuleSide", "hg.settings.navInset", "hg.settings.twoUp", "hg.settings.twoDown", "hg.settings.gestureGuide"]),
            ("tv", "电视与壁纸", ["settings.tvnow", "settings.tvInstall", "settings.tvDesktop", "settings.tvWallpaper", "settings.tvPlaza"]),
            ("help", "反馈与通知", ["hg.settings.feedback", "hg.settings.myFeedback", "hg.settings.notices"]),
        ]
        for (id, title, rows) in groups {
            app.openSettingsGroup(id)
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), "\(title) 没打开")
            sleep(1); shot("group-\(id)")
            for r in rows {
                let e = app.descendants(matching: .any).matching(identifier: r).firstMatch
                for _ in 0..<4 where !e.exists { app.swipeUp() }
                XCTAssertTrue(e.exists, "\(title) 里没有 \(r)")
            }
            if id == "menu" {
                app.buttons["hg.settings.gestureGuide"].firstMatch.tap(); sleep(1); shot("gesture-guide")
                let done = app.buttons["知道了"].firstMatch
                XCTAssertTrue(done.waitForExistence(timeout: 5), "手势说明没弹出来"); done.tap(); sleep(1)
            }
            back(app)
            XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5), "\(title) 退不回设置")
        }
        app.swipeUp(); sleep(1); shot("home-bottom")
        XCTAssertTrue(app.buttons["hg.about.entry"].exists)
    }

    private func back(_ app: XCUIApplication) {
        let b = app.buttons.matching(NSPredicate(format: "identifier == 'BackButton' OR label IN {'返回', 'Back', '设置'}"))
        for i in 0..<b.count where b.element(boundBy: i).isHittable { b.element(boundBy: i).tap(); return }
        XCTFail("找不到返回键")
    }
}
