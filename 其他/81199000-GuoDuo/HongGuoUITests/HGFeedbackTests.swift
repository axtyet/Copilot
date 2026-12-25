import XCTest

/// 问题反馈（真提交到 oneduo.app，内容带「测试，请忽略」）：设置 → 问题反馈，机型 / 系统自动填好；
/// 带截图 + 视频（>10MB 自动压缩）+ 日志提交；回到「我的反馈」看到状态。
/// 开发者回写状态由外面的脚本做（FC_FEEDBACK_EXPECT_REPLY=1 时等「暂时没能复现」+ 补充）。
final class HGFeedbackTests: XCTestCase {
    func testFeedbackFlow() throws {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "mine"
        app.launchEnvironment["FC_FEEDBACK_VIDEO"] = "/tmp/hg-fb-h264.mov"
        app.launchEnvironment["FC_FEEDBACK_IMAGE"] = "/tmp/hg-fb-shot.png"
        app.launchEnvironment["FC_FEEDBACK_TEXT"] = "【测试，请忽略】推荐页划到第三部剧时画面卡住，声音还在继续播放，退出重进才好。"
        app.launch()

        let s = app.buttons["hg.mine.settings"]
        XCTAssertTrue(s.waitForExistence(timeout: 20))
        s.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        app.openSettingsGroup("help")
        let entry = app.buttons["hg.settings.feedback"]
        for _ in 0..<6 where !entry.isHittable { app.swipeUp() }
        shot(app, "1-设置入口")
        entry.tap()
        XCTAssertTrue(app.navigationBars["问题反馈"].waitForExistence(timeout: 5))

        let device = app.textFields["fc.feedback.device"]
        XCTAssertTrue(device.waitForExistence(timeout: 5))
        print("FB device=\(device.value ?? "")")

        let status = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "正在压缩")).firstMatch
        if status.waitForExistence(timeout: 8) { shot(app, "2-压缩中") }
        let done = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "已压缩")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 90), "视频没压完")
        print("FB video=\(done.label)")
        shot(app, "3-压缩完成")
        app.swipeUp()
        let sys = app.textFields["fc.feedback.system"]
        if sys.waitForExistence(timeout: 3) { print("FB system=\(sys.value ?? "")") }
        shot(app, "4-下半屏")

        // 服务端会丢掉打开页面 3 秒内的提交（防机器人）：压缩本身就超过 3 秒，这里再保险等一下
        sleep(3)
        let submit = app.buttons["fc.feedback.submit"]
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        let id = app.staticTexts["fc.feedback.doneID"]
        XCTAssertTrue(id.waitForExistence(timeout: 90), "提交没成功")
        print("FB submitted=\(id.label)")
        shot(app, "5-提交成功")
        app.buttons["fc.feedback.openMine"].tap()
        XCTAssertTrue(app.navigationBars["我的反馈"].waitForExistence(timeout: 5))
        shot(app, "6-我的反馈")

        guard ProcessInfo.processInfo.environment["FC_FEEDBACK_EXPECT_REPLY"] == "1" else { return }
        // 外面的脚本看到 FB submitted= 后把状态改成「暂时没能复现」并写回复：下拉刷新等它出现
        let pill = app.staticTexts["暂时没能复现"]
        XCTAssertTrue(pill.waitForExistence(timeout: 60), "没拉到开发者回写的状态")
        shot(app, "7-我的反馈-有新进度")
        app.cells.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["反馈详情"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["fc.feedback.reply"].waitForExistence(timeout: 5))
        shot(app, "8-反馈详情-回复")
        app.buttons["fc.feedback.supplement"].tap()
        XCTAssertTrue(app.navigationBars["补充说明"].waitForExistence(timeout: 5))
        let tv = app.textViews["fc.feedback.text"]
        tv.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { tv.tap() }
        tv.typeText("测试补充")
        app.toolbars.buttons["完成"].firstMatch.tap()
        shot(app, "9-补充说明")
        app.buttons["fc.feedback.submit"].tap()
        XCTAssertTrue(app.navigationBars["反馈详情"].waitForExistence(timeout: 60), "补充没提交成功")
        XCTAssertTrue(app.staticTexts["处理中"].waitForExistence(timeout: 5) || app.staticTexts["已关闭"].exists)
        shot(app, "10-补充后")
    }

    /// 不提交：直接进「我的反馈」，本机已有记录应拉到服务端的最新状态（跑过 testFeedbackFlow 后，那条已被关闭）
    func testMyFeedbackRefresh() throws {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "mine"
        app.launch()
        let s = app.buttons["hg.mine.settings"]
        XCTAssertTrue(s.waitForExistence(timeout: 20))
        s.tap()
        app.openSettingsGroup("help")
        let mine = app.buttons["hg.settings.myFeedback"]
        for _ in 0..<6 where !mine.isHittable { app.swipeUp() }
        mine.tap()
        XCTAssertTrue(app.navigationBars["我的反馈"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["已关闭"].waitForExistence(timeout: 30), "没拉到服务端状态")
        shot(app, "R-我的反馈-已关闭")
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }
}
