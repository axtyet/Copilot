import XCTest

/// 「更多 → 壁纸广场」和设置的分类二级页
final class DDSettingsGroupsTests: XCTestCase {
    private func shot(_ app: XCUIApplication, _ n: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a)
    }

    private func launch(_ mode: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DOUDUO_CHROME_MODE"] = mode
        app.launchEnvironment["OD_NOTICE_OFF"] = "1"
        app.launchEnvironment["DOUDUO_HASHTAG_FIXTURE"] = "1"
        app.launchArguments = ["-douyin_muted_v1", "YES", "-douyin_autoplay_v1", "NO", "-douduo_dismissed_update_v1", "9.9.9", "-duoduomain_tab_v1", "首页"]
        app.launch()
        let news = app.buttons["whatsnew.close"].firstMatch
        if news.waitForExistence(timeout: 8) { news.tap(); _ = news.waitForNonExistence(timeout: 5) }
        for _ in 0..<3 {
            let ok = app.buttons["知道了"].firstMatch
            guard ok.waitForExistence(timeout: 4) else { break }
            ok.tap(); sleep(1)
        }
        return app
    }

    private func openMore(_ app: XCUIApplication) {
        let q = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["douyin.more", "douyin.concept.more"]))
        XCTAssertTrue(q.firstMatch.waitForExistence(timeout: 30)); sleep(1)
        (q.allElementsBoundByIndex.first { $0.isHittable } ?? q.firstMatch)
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    private func plazaFromMore(_ mode: String) {
        let app = launch(mode)
        openMore(app)
        let plaza = app.buttons["douyin.plaza"].firstMatch
        XCTAssertTrue(plaza.waitForExistence(timeout: 8), "\(mode)「更多」里没有壁纸广场")
        sleep(1); shot(app, "more-\(mode)")
        XCTAssertTrue(plaza.isHittable); plaza.tap()
        XCTAssertTrue(app.navigationBars["壁纸广场"].waitForExistence(timeout: 8), "\(mode) 没打开壁纸广场")
        sleep(2); shot(app, "plaza-\(mode)")
        app.buttons["dtv.plaza.done"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["壁纸广场"].waitForNonExistence(timeout: 5))
        app.terminate()
    }

    /// 概念模式：「电视」只在连过电视后出现，「壁纸广场」一直都在。要 iOS 27.1 以上，低版本没有概念界面
    private func tvInMore(_ mode: String, tv: Bool) {
        let app = XCUIApplication()
        app.launchEnvironment = ["DOUDUO_CHROME_MODE": mode, "DOUDUO_TV_FIXTURE": tv ? "1" : "0"]
        app.launchArguments = ["-douyin_muted_v1", "YES", "-douyin_autoplay_v1", "NO"]
        app.launch()
        defer { app.terminate() }
        let more = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["douyin.more", "douyin.concept.more"])).firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 30), "\(mode) 没有更多按钮")
        more.tap()
        XCTAssertTrue(app.buttons["douyin.plaza"].firstMatch.waitForExistence(timeout: 8), "\(mode) tv=\(tv) 没有壁纸广场")
        XCTAssertEqual(app.buttons["douyin.tvnow"].firstMatch.exists, tv, "\(mode) tv=\(tv)")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "more-\(mode)-\(tv)"; shot.lifetime = .keepAlways; add(shot)
    }
    func testTVInMoreConcept() throws {
        guard #available(iOS 27.1, *) else { throw XCTSkip("概念界面要 iOS 27.1") }
        tvInMore("conceptRail", tv: false); tvInMore("conceptRail", tv: true)
    }

    func testPlazaFromMoreClassic() { plazaFromMore("duoClassic") }
    func testPlazaFromMoreConcept() { plazaFromMore("conceptRail") }

    func testSettingsGroups() {
        let app = launch("conceptRail")
        openMore(app)
        let settings = app.buttons["设置"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 8)); settings.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 8)); sleep(2)
        shot(app, "settings-home")
        for (id, title) in [("capsule", "胶囊与状态栏"), ("playback", "播放与清晰度"), ("danmaku", "弹幕与手势"), ("feed", "推荐内容"),
                            ("messages", "私信与续火花"), ("tv", "电视与壁纸"), ("help", "反馈与通知")] {
            let row = app.buttons["settings.group.\(id)"].firstMatch
            for _ in 0..<5 where !(row.exists && row.isHittable) { app.swipeUp() }
            XCTAssertTrue(row.exists, "没有分类 \(title)"); row.tap()
            let bar = app.navigationBars[title]
            XCTAssertTrue(bar.waitForExistence(timeout: 5), "没打开 \(title)"); sleep(1); shot(app, "group-\(id)")
            // Duo 的系统返回键在右侧时间下面，不在标题栏第一个；按标识找，找不到就按位置点
            let back = app.buttons.matching(NSPredicate(format: "identifier == 'BackButton' OR label IN %@", ["返回", "Back"])).firstMatch
            if back.exists { back.tap() } else { app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.895, dy: 0.292)).tap() }
            XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5), "\(title) 退不回设置")
        }
        shot(app, "settings-home-bottom")
        // 二级页的「完成」要一次关掉整个设置
        app.buttons["settings.group.help"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["反馈与通知"].waitForExistence(timeout: 5))
        app.navigationBars["反馈与通知"].buttons["settings.done"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["反馈与通知"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["设置"].exists, "完成只退了一层")
    }

    // MARK: 「更多」自定义显示 + 画中画

    private func openMoreSettings(_ app: XCUIApplication) {
        openMore(app)
        let settings = app.buttons["douyin.settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 8), "「更多」里没有设置")
        for _ in 0..<4 where !settings.isHittable { app.swipeUp() }
        settings.tap()
        let row = app.buttons["settings.group.more"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), "设置里没有「更多」菜单"); sleep(1)
        row.tap()
        XCTAssertTrue(app.navigationBars["「更多」菜单"].waitForExistence(timeout: 5)); sleep(1)
    }

    private func flip(_ app: XCUIApplication, _ id: String, to on: Bool) {
        let sw = app.switches["settings.more." + id].firstMatch
        for _ in 0..<12 where !(sw.exists && sw.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(sw.exists, "没有开关 \(id)")
        if (sw.value as? String == "1") != on { sw.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); sleep(1) }
        XCTAssertEqual(sw.value as? String, on ? "1" : "0", "\(id) 没切过去")
    }

    private func moreMenuCustomize(_ mode: String) {
        var app = launch(mode)
        openMore(app)
        XCTAssertTrue(app.buttons["douyin.quick.pip"].firstMatch.waitForExistence(timeout: 8), "\(mode)「更多」里没有画中画")
        XCTAssertTrue(app.buttons["douyin.quick.bgplay"].firstMatch.exists)
        XCTAssertFalse(app.buttons["douyin.extra.letterbox"].firstMatch.exists, "设置项默认不该出现")
        sleep(1); shot(app, "more-default-\(mode)")
        app.terminate()

        app = launch(mode)
        openMoreSettings(app); shot(app, "more-settings-\(mode)")
        flip(app, "douyin.quick.bgplay", to: false)
        flip(app, "douyin.extra.letterbox", to: true); shot(app, "more-settings-extra-\(mode)")
        app.terminate()

        app = launch(mode)   // 重启后还记得
        openMore(app)
        let extra = app.buttons["douyin.extra.letterbox"].firstMatch
        XCTAssertTrue(extra.waitForExistence(timeout: 8), "\(mode) 加进来的设置项没出现")
        XCTAssertFalse(app.buttons["douyin.quick.bgplay"].firstMatch.exists, "\(mode) 藏掉的听书还在")
        sleep(1); shot(app, "more-custom-\(mode)")
        let before = extra.value as? String
        extra.tap(); sleep(1)
        XCTAssertNotEqual(extra.value as? String, before, "\(mode) 面板里点设置项没变")
        extra.tap(); sleep(1)
        app.terminate()

        app = launch(mode)
        openMoreSettings(app)
        let reset = app.buttons["settings.more.reset"].firstMatch
        for _ in 0..<12 where !(reset.exists && reset.isHittable) { app.swipeUp() }
        reset.tap(); sleep(1)
        XCTAssertFalse(reset.isEnabled)
        app.terminate()

        app = launch(mode)
        openMore(app)
        XCTAssertTrue(app.buttons["douyin.quick.bgplay"].firstMatch.waitForExistence(timeout: 8), "\(mode) 恢复默认没生效")
        XCTAssertFalse(app.buttons["douyin.extra.letterbox"].firstMatch.exists)
        app.terminate()
    }
    func testMoreMenuCustomizeConcept() throws {
        guard #available(iOS 27.1, *) else { throw XCTSkip("概念界面要 iOS 27.1") }
        moreMenuCustomize("conceptRail")
    }
    func testMoreMenuCustomizeRail() { moreMenuCustomize("rail") }

    /// 要先把 search-playback-fixture.mp4 放进 App 的 Documents
    func testPictureInPictureSwitch() throws {
        let app = XCUIApplication()
        app.launchEnvironment = ["DOUDUO_CHROME_MODE": "rail", "OD_NOTICE_OFF": "1", "DOUDUO_HASHTAG_FIXTURE": "1", "DOUDUO_PLAYBACK_FIXTURE": "1"]
        app.launchArguments = ["-douyin_muted_v1", "NO", "-douyin_autoplay_v1", "NO", "-douduo_dismissed_update_v1", "9.9.9"]
        app.launch()
        let news = app.buttons["whatsnew.close"].firstMatch
        if news.waitForExistence(timeout: 8) { news.tap(); _ = news.waitForNonExistence(timeout: 5) }
        for _ in 0..<3 {   // 手势说明盖在上面时，点「更多」只会关掉它
            let ok = app.buttons["知道了"].firstMatch
            guard ok.waitForExistence(timeout: 4) else { break }
            ok.tap(); sleep(1)
        }
        let pip = app.staticTexts["douyin.video.pipState"].firstMatch, play = app.staticTexts["douyin.video.playback"].firstMatch
        XCTAssertTrue(pip.waitForExistence(timeout: 30))
        func wait(_ e: XCUIElement, _ label: String, _ t: TimeInterval = 10) -> Bool {
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: e)], timeout: t) == .completed
        }
        try XCTSkipIf(pip.label == "unsupported", "这台模拟器不支持画中画")
        XCTAssertTrue(wait(play, "playing", 20), "测试视频没播起来")
        func set(_ on: Bool) {
            openMore(app)
            let item = app.buttons["douyin.quick.pip"].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5)); XCTAssertEqual(item.value as? String, on ? "关" : "开")
            item.tap(); sleep(2)
            XCTAssertEqual(item.value as? String, on ? "开" : "关", "开关没切过去")
            XCTAssertNotEqual(pip.label, "active", "点开关不该当场开小窗")
            shot(app, "pip-switch-\(on)")
            app.buttons["douyin.more.close"].firstMatch.tap()
            XCTAssertTrue(item.waitForNonExistence(timeout: 5)); sleep(1)
            XCTAssertEqual(play.label, "playing")
        }
        func leaveAndReturn(_ name: String) {
            XCUIDevice.shared.press(.home); sleep(5)
            let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
            app.activate(); sleep(3)
            XCTAssertNotEqual(pip.label, "active", "回到 App 小窗没收回")
        }
        set(true); leaveAndReturn("pip-home-on")
        XCTAssertEqual(play.label, "playing", "回到 App 后视频停了")
        set(false); leaveAndReturn("pip-home-off")
    }
}
