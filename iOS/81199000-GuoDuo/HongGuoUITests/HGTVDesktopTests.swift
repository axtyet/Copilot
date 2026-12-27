import XCTest

/// 「我的 → 设置 → 电视桌面 / 电视壁纸」。连真设备的用例要给环境变量，没给就跳过：
/// `TEST_RUNNER_HG_DESK_ADDR`（ip:端口，会真的装 Aerial 并改默认桌面，只对测试机用）、`TEST_RUNNER_HG_WALL_URL`（Aerial 手机设置地址）。
final class HGTVDesktopTests: XCTestCase {
    private func shot(_ app: XCUIApplication, _ n: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a)
    }

    private func open(_ id: String, env: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        for (k, v) in env { app.launchEnvironment[k] = v }
        app.launchEnvironment["HG_START_TAB"] = "mine"
        app.launch()
        let settings = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "设置")).firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 20)); settings.tap()
        app.openSettingsGroup("tv")
        let link = app.buttons[id].firstMatch
        for _ in 0..<6 where !(link.exists && link.isHittable) { app.swipeUp() }
        XCTAssertTrue(link.waitForExistence(timeout: 5), "设置里没有入口 \(id)")
        shot(app, "settings"); link.tap()
        return app
    }

    private func type(_ app: XCUIApplication, _ id: String, _ text: String) {
        let f = app.textFields[id]
        for _ in 0..<4 where !(f.exists && f.isHittable) { app.swipeUp() }
        XCTAssertTrue(f.waitForExistence(timeout: 8)); f.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { f.tap(); _ = app.keyboards.firstMatch.waitForExistence(timeout: 3) }
        f.typeText(text)
    }

    /// 连接会记在钥匙串里：先断开上次连的电视，回到输入地址的页面
    private func forgetTV(_ app: XCUIApplication) {
        if app.textFields["dtv.wall.address"].waitForExistence(timeout: 3) { return }
        let off = app.buttons["断开这台电视"].firstMatch
        for _ in 0..<12 where !(off.exists && off.isHittable) { app.swipeUp() }
        XCTAssertTrue(off.exists, "没找到断开按钮"); off.tap()
        XCTAssertTrue(app.textFields["dtv.wall.address"].waitForExistence(timeout: 5))
    }

    private func any(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    private func waitNote(_ app: XCUIApplication, _ text: String, _ seconds: Double, _ name: String) {
        let ok = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch, bad = any(app, "dtv.desk.error")
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !ok.exists, !bad.exists { usleep(400_000) }
        shot(app, name)
        XCTAssertTrue(ok.exists, "没等到「\(text)」 \(bad.exists ? bad.label : "")")
    }

    func testBadInput() throws {
        let app = open("settings.tvDesktop")
        type(app, "dtv.desk.ip", "abc"); app.buttons["dtv.desk.connect"].tap()
        XCTAssertTrue(app.staticTexts["IP 格式不对，应类似 192.168.1.20"].waitForExistence(timeout: 3))
        shot(app, "desk-bad-ip"); app.terminate()
        let app2 = open("settings.tvWallpaper")
        forgetTV(app2)
        shot(app2, "wall-connect")
        type(app2, "dtv.wall.address", "http://8.8.8.8:8790/abcd2345/"); app2.buttons["dtv.wall.connect"].tap()
        XCTAssertTrue(app2.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "这不是 Aerial 的地址")).firstMatch.waitForExistence(timeout: 3))
        shot(app2, "wall-bad-address")
    }

    func testInstallTakeOverRestore() throws {
        guard let addr = ProcessInfo.processInfo.environment["HG_DESK_ADDR"] else { throw XCTSkip("没给 HG_DESK_ADDR") }
        let app = open("settings.tvDesktop")
        shot(app, "desk-pick")
        type(app, "dtv.desk.ip", addr); app.buttons["dtv.desk.connect"].tap()
        let install = app.buttons["dtv.desk.install"]
        XCTAssertTrue(install.waitForExistence(timeout: 40)); shot(app, "desk-not-installed"); install.tap()
        waitNote(app, "已装好 Aerial", 240, "desk-installed")
        app.buttons["dtv.desk.takeover"].tap()
        XCTAssertTrue(app.buttons["设为默认桌面"].firstMatch.waitForExistence(timeout: 5)); shot(app, "desk-takeover-ask")
        app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "设为默认桌面", "dtv.desk.takeover")).firstMatch.tap()
        waitNote(app, "设好了", 90, "desk-takeover")
        app.buttons["dtv.desk.restore"].tap()
        let keep = app.buttons["恢复，保留 Aerial"].firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 5)); shot(app, "desk-restore-ask"); keep.tap()
        waitNote(app, "已恢复原来的桌面", 90, "desk-restored")
    }

    func testSendWallpaper() throws {
        guard let url = ProcessInfo.processInfo.environment["HG_WALL_URL"] else { throw XCTSkip("没给 HG_WALL_URL") }
        let app = open("settings.tvWallpaper")
        forgetTV(app)
        type(app, "dtv.wall.address", url); app.buttons["dtv.wall.connect"].tap()
        let pick = app.buttons["dtv.wall.pick"].firstMatch
        XCTAssertTrue(pick.waitForExistence(timeout: 15)); sleep(2); shot(app, "wall-list"); pick.tap()
        sleep(4); shot(app, "wall-picker")
        let cells = app.images.matching(NSPredicate(format: "identifier == %@", "PXGGridLayout-Info"))
        XCTAssertTrue(cells.firstMatch.waitForExistence(timeout: 15), "相册没出来")
        // 相册按新到旧排：跑之前往模拟器相册加一张图片、一段视频，它们就是最前面两个
        for i in 0..<2 { cells.element(boundBy: i).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        shot(app, "wall-picked")
        let add = app.buttons.matching(NSPredicate(format: "label IN %@", ["添加", "完成", "Add", "Done"])).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5)); add.tap()
        let note = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "已传到电视")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 90)); sleep(2); shot(app, "wall-sent")
        XCTAssertEqual(note.label, "已传到电视 2 个")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "手机视频")).firstMatch.exists, "列表里没有刚传的视频")
        app.swipeUp(); shot(app, "wall-mine")
    }

    /// 粘贴抖音链接 → 下载 → 传到电视。先把链接放进模拟器剪贴板（simctl pbcopy），再给 `TEST_RUNNER_HG_WALL_URL`；
    /// `TEST_RUNNER_HG_PASTE_EXPECT` 是应出现的提示文字；给 `TEST_RUNNER_HG_PASTE_CROP` 就关掉「竖屏完整显示」再传
    func testPasteDouyin() throws {
        let e = ProcessInfo.processInfo.environment
        guard let url = e["HG_WALL_URL"], let want = e["HG_PASTE_EXPECT"] else { throw XCTSkip("没给 HG_WALL_URL / HG_PASTE_EXPECT") }
        let app = open("settings.tvWallpaper")
        forgetTV(app)
        type(app, "dtv.wall.address", url); app.buttons["dtv.wall.connect"].tap()
        XCTAssertTrue(app.buttons["dtv.wall.pick"].firstMatch.waitForExistence(timeout: 15)); sleep(2); shot(app, "paste-before")
        if e["HG_PASTE_CROP"] != nil {
            let s = app.switches["dtv.wall.whole"].firstMatch
            if s.value as? String == "1" { s.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
            XCTAssertEqual(s.value as? String, "0")
        }
        any(app, "dtv.wall.paste").tap(); sleep(2); shot(app, "paste-working")
        let hit = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", want)).firstMatch
        let ok = hit.waitForExistence(timeout: 150); shot(app, "paste-done")
        XCTAssertTrue(ok, any(app, "dtv.wall.error").exists ? any(app, "dtv.wall.error").label : "没等到「\(want)」")
    }

    /// 审核接口（只连本机测试后台）
    private func admin(_ base: String, _ key: String, _ path: String, _ body: [String: String]? = nil) throws -> [String: Any] {
        var r = URLRequest(url: URL(string: base + "/api/tvwall-admin/" + path)!)
        r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        if let body { r.httpMethod = "POST"; r.httpBody = try JSONSerialization.data(withJSONObject: body) }
        var out: Data?
        let done = expectation(description: path)
        URLSession.shared.dataTask(with: r) { d, _, _ in out = d; done.fulfill() }.resume()
        wait(for: [done], timeout: 20)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(out)) as? [String: Any])
    }

    /// 只存了链接的作品：封面、标题由手机取。本机后台里先放好两条，标题用 HG_PLAZA_TITLE 给出
    func testPlazaLinkOnly() throws {
        let e = ProcessInfo.processInfo.environment
        guard let base = e["HG_PLAZA_BASE"], e["HG_PLAZA_LINKONLY"] != nil, base.contains("127.0.0.1") else { throw XCTSkip("没给本机广场后台") }
        let app = open("settings.tvPlaza", env: ["DTV_PLAZA_BASE": base])
        let cell = app.buttons["dtv.plaza.item"].firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 15)); sleep(8); shot(app, "link-list")
        XCTAssertFalse(app.staticTexts["抖音视频"].exists, "标题没取到")
        cell.tap()
        XCTAssertTrue(any(app, "dtv.plaza.player").waitForExistence(timeout: 20)); sleep(3); shot(app, "link-detail")
        let report = app.buttons["dtv.plaza.report"]
        for _ in 0..<5 where !(report.exists && report.isHittable) { app.swipeUp() }
        XCTAssertTrue(any(app, "dtv.plaza.rights").label.contains("版权归原作者所有")); shot(app, "rights")
        report.tap()
        let copyright = app.buttons["侵犯版权或肖像"].firstMatch
        XCTAssertTrue(copyright.waitForExistence(timeout: 5)); XCTAssertTrue(app.buttons["违规、广告或其他"].firstMatch.exists); sleep(1); shot(app, "report")
        copyright.tap()
        XCTAssertTrue(any(app, "dtv.plaza.note").waitForExistence(timeout: 10), "举报没成功"); shot(app, "reported")
    }

    /// 粘贴抖音链接分享到广场 → 不用审核就出现 → 点进去播放 → 设为电视壁纸。
    /// 先把链接放进模拟器剪贴板（simctl pbcopy），环境变量同 testPlaza
    func testShareDouyin() throws {
        let e = ProcessInfo.processInfo.environment
        guard let base = e["HG_PLAZA_BASE"], let key = e["HG_PLAZA_KEY"], let wall = e["HG_WALL_URL"], base.contains("127.0.0.1") else { throw XCTSkip("没给本机广场后台") }
        var app = open("settings.tvWallpaper")
        forgetTV(app)
        type(app, "dtv.wall.address", wall); app.buttons["dtv.wall.connect"].tap()
        XCTAssertTrue(app.buttons["dtv.wall.pick"].firstMatch.waitForExistence(timeout: 15))
        app.terminate()
        app = open("settings.tvPlaza", env: ["DTV_PLAZA_BASE": base])
        let add = app.buttons["dtv.plaza.add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10)); add.tap()
        XCTAssertTrue(app.buttons["dtv.plaza.share"].waitForExistence(timeout: 5)); shot(app, "share-menu"); app.buttons["dtv.plaza.share"].tap()
        XCTAssertTrue(any(app, "dtv.plaza.paste").waitForExistence(timeout: 5)); shot(app, "share-empty"); any(app, "dtv.plaza.paste").tap()
        let shared = any(app, "dtv.plaza.shared").waitForExistence(timeout: 40)
        sleep(1); shot(app, "share-done"); XCTAssertTrue(shared, any(app, "dtv.plaza.shareerror").exists ? any(app, "dtv.plaza.shareerror").label : "没分享成功")
        app.buttons["完成"].firstMatch.tap(); sleep(1)

        let live = try XCTUnwrap(try admin(base, key, "list?status=live")["items"] as? [[String: Any]]).filter { ($0["link"] as? String)?.isEmpty == false }
        let first = try XCTUnwrap(live.first), name = try XCTUnwrap(first["name"] as? String)
        app.buttons["抖音"].firstMatch.tap()
        let cell = app.staticTexts[name].firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 15), "没出现在广场"); sleep(1); shot(app, "share-list"); cell.tap()
        if first["kind"] as? String == "video" { XCTAssertTrue(any(app, "dtv.plaza.player").waitForExistence(timeout: 30), any(app, "dtv.plaza.loaderror").exists ? any(app, "dtv.plaza.loaderror").label : "没播放") }
        sleep(5); shot(app, "share-playing"); sleep(2); shot(app, "share-playing-2")
        let send = app.buttons["dtv.plaza.send"].firstMatch
        for _ in 0..<4 where !(send.exists && send.isHittable) { app.swipeUp() }
        send.tap()
        let ok = any(app, "dtv.plaza.note").waitForExistence(timeout: 180)
        shot(app, "share-sent"); XCTAssertTrue(ok, any(app, "dtv.plaza.senderror").exists ? any(app, "dtv.plaza.senderror").label : "没传到电视")
    }

    /// 超过 60 秒、处理后超过 32MB 的视频也能传（分片）。相册里最新一个放这段视频，环境变量同 testPlaza（不用电视）
    func testPlazaBigVideo() throws {
        let e = ProcessInfo.processInfo.environment
        guard let base = e["HG_PLAZA_BASE"], let key = e["HG_PLAZA_KEY"], e["HG_PLAZA_BIG"] != nil, base.contains("127.0.0.1") else { throw XCTSkip("没给本机广场后台") }
        let name = "大\(Int(Date().timeIntervalSince1970) % 100_000)"
        let app = open("settings.tvPlaza", env: ["DTV_PLAZA_BASE": base])
        XCTAssertTrue(app.buttons["dtv.plaza.add"].firstMatch.waitForExistence(timeout: 15)); app.buttons["dtv.plaza.add"].firstMatch.tap()
        XCTAssertTrue(app.buttons["dtv.plaza.upload"].waitForExistence(timeout: 5)); app.buttons["dtv.plaza.upload"].tap()
        XCTAssertTrue(app.buttons["dtv.plaza.pick"].firstMatch.waitForExistence(timeout: 5)); shot(app, "big-upload"); app.buttons["dtv.plaza.pick"].firstMatch.tap()
        let cells = app.images.matching(NSPredicate(format: "identifier == %@", "PXGGridLayout-Info"))
        XCTAssertTrue(cells.firstMatch.waitForExistence(timeout: 20)); sleep(1)
        cells.element(boundBy: 0).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let ready = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "×")).firstMatch
        let ok = ready.waitForExistence(timeout: 240); shot(app, "big-ready")
        XCTAssertTrue(ok, any(app, "dtv.plaza.uperror").exists ? any(app, "dtv.plaza.uperror").label : "没处理好")
        type(app, "dtv.plaza.name", name + "\n")
        app.switches["dtv.plaza.own"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        app.buttons["dtv.plaza.submit"].tap()
        let done = any(app, "dtv.plaza.submitted").waitForExistence(timeout: 180); shot(app, "big-submitted")
        XCTAssertTrue(done, any(app, "dtv.plaza.uperror").exists ? any(app, "dtv.plaza.uperror").label : "没提交成功")
        let rows = try XCTUnwrap(try admin(base, key, "list?status=pending")["items"] as? [[String: Any]])
        let r = try XCTUnwrap(rows.first { $0["name"] as? String == name })
        XCTAssertGreaterThan(try XCTUnwrap(r["duration"] as? Double), 60)
        XCTAssertGreaterThan(try XCTUnwrap(r["bytes"] as? Int), 32 * 1024 * 1024)
        XCTAssertFalse((r["preview"] as? String ?? "").isEmpty, "没有审核小样")
    }

    /// 上传图片和视频 → 待审时广场看不到 → 审核通过 → 出现在广场 → 传到电视。
    /// 要给 `TEST_RUNNER_HG_PLAZA_BASE`、`TEST_RUNNER_HG_PLAZA_KEY`（本机后台）和 `TEST_RUNNER_HG_WALL_URL`
    func testPlaza() throws {
        let e = ProcessInfo.processInfo.environment
        guard let base = e["HG_PLAZA_BASE"], let key = e["HG_PLAZA_KEY"], let wall = e["HG_WALL_URL"], base.contains("127.0.0.1") else { throw XCTSkip("没给本机广场后台") }
        var app = open("settings.tvWallpaper")
        forgetTV(app)
        type(app, "dtv.wall.address", wall); app.buttons["dtv.wall.connect"].tap()
        XCTAssertTrue(app.buttons["dtv.wall.pick"].firstMatch.waitForExistence(timeout: 15))
        app.terminate()
        let tag = String(Int(Date().timeIntervalSince1970) % 100_000)
        app = open("settings.tvPlaza", env: ["DTV_PLAZA_BASE": base])
        XCTAssertTrue(app.buttons["dtv.plaza.add"].firstMatch.waitForExistence(timeout: 10)); sleep(2); shot(app, "plaza-before")
        for (i, name) in ["甲\(tag)", "乙\(tag)"].enumerated() {
            app.buttons["dtv.plaza.add"].firstMatch.tap(); XCTAssertTrue(app.buttons["dtv.plaza.upload"].waitForExistence(timeout: 5)); app.buttons["dtv.plaza.upload"].tap()
            let pick = app.buttons["dtv.plaza.pick"].firstMatch
            XCTAssertTrue(pick.waitForExistence(timeout: 5)); if i == 0 { shot(app, "plaza-upload") }; pick.tap()
            let cells = app.images.matching(NSPredicate(format: "identifier == %@", "PXGGridLayout-Info"))
            XCTAssertTrue(cells.firstMatch.waitForExistence(timeout: 15)); sleep(1)
            cells.element(boundBy: i).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let ready = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "×")).firstMatch
            if !ready.waitForExistence(timeout: 90) { shot(app, "plaza-prepare-failed"); XCTFail("没处理好 \(any(app, "dtv.plaza.uperror").exists ? any(app, "dtv.plaza.uperror").label : "")") }
            type(app, "dtv.plaza.name", name + "\n")
            XCTAssertFalse(app.buttons["dtv.plaza.submit"].isEnabled, "没勾选授权也能提交")
            let own = app.switches["dtv.plaza.own"].firstMatch
            own.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            shot(app, "plaza-ready-\(i)"); app.buttons["dtv.plaza.submit"].tap()
            let ok = any(app, "dtv.plaza.submitted").waitForExistence(timeout: 90)
            shot(app, "plaza-submitted-\(i)"); XCTAssertTrue(ok, any(app, "dtv.plaza.uperror").exists ? any(app, "dtv.plaza.uperror").label : "没提交成功")
            app.buttons["完成"].firstMatch.tap(); sleep(1)
        }
        app.buttons["dtv.plaza.mine"].tap()
        XCTAssertTrue(app.staticTexts["等待审核"].firstMatch.waitForExistence(timeout: 10)); shot(app, "plaza-mine-pending")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertFalse(app.staticTexts["甲\(tag)"].waitForExistence(timeout: 3), "没审核就公开了")

        let rows = try XCTUnwrap(try admin(base, key, "list?status=pending")["items"] as? [[String: Any]]).filter { ($0["name"] as? String)?.hasSuffix(tag) == true }
        XCTAssertEqual(Set(rows.compactMap { $0["kind"] as? String }), ["photo", "video"])
        for r in rows { XCTAssertEqual(try admin(base, key, "approve", ["id": XCTUnwrap(r["id"] as? String)])["ok"] as? Bool, true) }
        app.terminate()
        app = open("settings.tvPlaza", env: ["DTV_PLAZA_BASE": base])
        for (i, name) in ["甲\(tag)", "乙\(tag)"].enumerated() {
            let cell = app.staticTexts[name].firstMatch
            XCTAssertTrue(cell.waitForExistence(timeout: 15), "审核通过后没出现"); sleep(1); if i == 0 { shot(app, "plaza-live") }; cell.tap()
            let send = app.buttons["dtv.plaza.send"].firstMatch
            XCTAssertTrue(send.waitForExistence(timeout: 10)); app.buttons["dtv.plaza.like"].tap(); sleep(3); shot(app, "plaza-detail-\(i)"); send.tap()
            let ok = any(app, "dtv.plaza.note").waitForExistence(timeout: 120)
            shot(app, "plaza-sent-\(i)"); XCTAssertTrue(ok, any(app, "dtv.plaza.senderror").exists ? any(app, "dtv.plaza.senderror").label : "没传到电视")
            app.buttons["关闭"].firstMatch.tap(); sleep(1)
        }
        shot(app, "plaza-after")
    }

    /// 点了允许但原连接不回应的电视：要能自己往下走；一直不点的电视：能取消、能返回
    func testApproval() throws {
        let e = ProcessInfo.processInfo.environment
        guard let silent = e["HG_ADB_SILENT"], let never = e["HG_ADB_NEVER"] else { throw XCTSkip("没给假电视") }
        let app = open("settings.tvDesktop")
        type(app, "dtv.desk.ip", never); app.buttons["dtv.desk.connect"].tap()
        let ask = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "请看电视屏幕")).firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 15), "没提示去电视上点允许")
        XCTAssertTrue(app.navigationBars["电视桌面"].buttons.firstMatch.isHittable, "等授权时没有返回按钮"); shot(app, "approval-waiting")
        let cancel = app.buttons["dtv.desk.cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 3)); cancel.tap()
        XCTAssertTrue(app.textFields["dtv.desk.ip"].waitForExistence(timeout: 5), "取消后没回到选电视"); shot(app, "approval-cancelled")
        let f = app.textFields["dtv.desk.ip"]
        for _ in 0..<4 where !f.isHittable { app.swipeUp() }
        f.tap()
        if let old = f.value as? String, old == never { f.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count)) }
        f.typeText(silent); app.buttons["dtv.desk.connect"].tap()
        XCTAssertTrue(ask.waitForExistence(timeout: 15))
        XCTAssertTrue(ask.waitForNonExistence(timeout: 20), "点了允许还卡着")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "FAKE TV")).firstMatch.waitForExistence(timeout: 10)); shot(app, "approval-passed")
    }

    /// 默认匿名；选了账号，后台和广场都要看到昵称、头像
    func testPlazaSign() throws {
        let e = ProcessInfo.processInfo.environment
        guard let base = e["HG_PLAZA_BASE"], let key = e["HG_PLAZA_KEY"], let face = e["HG_PLAZA_FACE"], base.contains("127.0.0.1") else { throw XCTSkip("没给本机广场后台") }
        let env = ["DTV_PLAZA_BASE": base, "DTV_PLAZA_SIGN": "测试昵称", "DTV_PLAZA_FACE": face]
        let tag = String(Int(Date().timeIntervalSince1970) % 100_000)
        var app = open("settings.tvPlaza", env: env)
        for name in ["匿\(tag)", "名\(tag)"] {
            XCTAssertTrue(app.buttons["dtv.plaza.add"].firstMatch.waitForExistence(timeout: 15)); app.buttons["dtv.plaza.add"].firstMatch.tap()
            XCTAssertTrue(app.buttons["dtv.plaza.upload"].waitForExistence(timeout: 5)); app.buttons["dtv.plaza.upload"].tap()
            let pick = app.buttons["dtv.plaza.pick"].firstMatch
            XCTAssertTrue(pick.waitForExistence(timeout: 5)); pick.tap()
            let cells = app.images.matching(NSPredicate(format: "identifier == %@", "PXGGridLayout-Info"))
            XCTAssertTrue(cells.firstMatch.waitForExistence(timeout: 20)); sleep(1)
            cells.element(boundBy: 0).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "×")).firstMatch.waitForExistence(timeout: 60))
            type(app, "dtv.plaza.name", name + "\n")
            let sign = any(app, "dtv.plaza.sign")
            for _ in 0..<4 where !(sign.exists && sign.isHittable) { app.swipeUp() }
            if name.hasPrefix("名") {
                sign.tap()
                let me = app.buttons["红果 · 测试昵称"].firstMatch
                XCTAssertTrue(me.waitForExistence(timeout: 5), "没有账号可选"); shot(app, "sign-menu"); me.tap(); sleep(1)
            }
            shot(app, "sign-\(name.prefix(1))")
            let own = app.switches["dtv.plaza.own"].firstMatch
            for _ in 0..<4 where !(own.exists && own.isHittable) { app.swipeUp() }
            own.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            app.buttons["dtv.plaza.submit"].tap()
            let ok = any(app, "dtv.plaza.submitted").waitForExistence(timeout: 60)
            XCTAssertTrue(ok, any(app, "dtv.plaza.uperror").exists ? any(app, "dtv.plaza.uperror").label : "没提交成功")
            app.buttons["完成"].firstMatch.tap(); sleep(1)
        }
        let rows = try XCTUnwrap(try admin(base, key, "list?status=pending")["items"] as? [[String: Any]]).filter { ($0["name"] as? String)?.hasSuffix(tag) == true }
        XCTAssertEqual(rows.count, 2)
        for r in rows {
            let signed = (r["name"] as? String)?.hasPrefix("名") == true
            XCTAssertEqual(r["author"] as? String, signed ? "测试昵称" : ""); XCTAssertEqual(r["author_from"] as? String, signed ? "hongguo" : "")
            XCTAssertEqual((r["avatar"] as? String ?? "").isEmpty, !signed, "头像不对")
            XCTAssertEqual(try admin(base, key, "approve", ["id": XCTUnwrap(r["id"] as? String)])["ok"] as? Bool, true)
        }
        app.terminate()
        app = open("settings.tvPlaza", env: env)
        let cell = app.staticTexts["名\(tag)"].firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 15)); sleep(2); shot(app, "sign-list"); cell.tap()
        let by = any(app, "dtv.plaza.by")
        XCTAssertTrue(by.waitForExistence(timeout: 10)); XCTAssertTrue(by.label.contains("测试昵称") && by.label.contains("红果"), by.label); sleep(2); shot(app, "sign-detail")
    }

    /// 「下载到手机」：拒绝权限有提示；允许后图片、视频进相册；下载中能取消。相册里的文件由外面的脚本逐字节核对
    func testPlazaSave() throws {
        guard let base = ProcessInfo.processInfo.environment["HG_PLAZA_BASE"], base.contains("127.0.0.1") else { throw XCTSkip("没给本机广场后台") }
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let env = ["DTV_PLAZA_BASE": base]
        XCUIApplication().resetAuthorizationStatus(for: .photos)
        var app = open("settings.tvPlaza", env: env)
        func enter(_ name: String) {
            let t = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            XCTAssertTrue(app.buttons["dtv.plaza.add"].firstMatch.waitForExistence(timeout: 15)); sleep(1)
            for _ in 0..<5 where !(t.exists && t.isHittable) { app.swipeUp() }
            XCTAssertTrue(t.waitForExistence(timeout: 5), "列表里没有 \(name)"); t.tap()
            let b = app.buttons["dtv.plaza.save"]
            XCTAssertTrue(b.waitForExistence(timeout: 10))
            for _ in 0..<4 where !b.isHittable { app.swipeUp() }
            b.tap()
        }
        func answer(_ names: [String]) {
            for n in names { let b = board.buttons[n].firstMatch; if b.waitForExistence(timeout: 4) { b.tap(); return } }
            XCTFail("没弹相册权限")
        }
        func close() { app.buttons["关闭"].firstMatch.tap(); sleep(1) }
        enter("测试图片"); answer(["Don’t Allow", "Don't Allow", "不允许"])
        let err = any(app, "dtv.plaza.senderror")
        XCTAssertTrue(err.waitForExistence(timeout: 8)); XCTAssertTrue(err.label.contains("相册权限"), err.label); shot(app, "save-denied")
        app.terminate(); XCUIApplication().resetAuthorizationStatus(for: .photos)
        app = open("settings.tvPlaza", env: env)
        var first = true
        for n in ["测试图片", "测试视频", "测试外壳"] {
            enter(n); if first { answer(["Allow", "允许", "好", "OK"]); first = false }
            let ok = any(app, "dtv.plaza.note")
            XCTAssertTrue(ok.waitForExistence(timeout: 30), "\(n)：" + (err.exists ? err.label : "没提示存好")); XCTAssertEqual(ok.label, "已存到手机相册"); shot(app, "save-\(n)"); close()
        }
        enter("测试大片")
        let stop = app.buttons["dtv.plaza.savecancel"]
        XCTAssertTrue(stop.waitForExistence(timeout: 8)); sleep(2); shot(app, "save-progress")
        XCTAssertFalse(app.buttons["dtv.plaza.save"].isEnabled); stop.tap()
        XCTAssertTrue(stop.waitForNonExistence(timeout: 8), "取消不掉"); sleep(1)
        XCTAssertFalse(any(app, "dtv.plaza.note").exists); XCTAssertFalse(err.exists, err.exists ? err.label : ""); XCTAssertTrue(app.buttons["dtv.plaza.save"].isEnabled); shot(app, "save-cancelled"); close()
        guard let dy = ProcessInfo.processInfo.environment["HG_PLAZA_DOUYIN"] else { return }
        enter(dy)
        let ok = any(app, "dtv.plaza.note")
        XCTAssertTrue(ok.waitForExistence(timeout: 90), "抖音：" + (err.exists ? err.label : "没提示存好")); shot(app, "save-douyin")
    }
}
