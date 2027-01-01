import XCTest

/// 旋转片塔：往哪个方向都能滑、上下只动一列、每列各记位置、底部胶囊选分类和片源、停下来自动预览、点封面播放、双指缩放、胶囊进详情
@MainActor
final class HGWallTests: XCTestCase {
    private func shot(_ n: String) { let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a) }
    private func launch(_ category: String, zoom: String = "1", style: String = "wall") -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "discover"
        app.launchEnvironment["HG_GESTURE_GUIDE"] = "0"
        app.launchArguments += ["-hg.home.style.v1", style, "-hg.home.style.migrated.v2", "YES", "-hg.offline.mode", "NO"]
        app.launchArguments += ["-hg.tower.zoom", zoom]
        // 启动参数会盖住之后选的分类，所以只在给了的时候传
        if !category.isEmpty { app.launchArguments += ["-hg.shelf.category", category] }
        app.launch()
        let ok = app.buttons["知道了"].firstMatch
        if ok.waitForExistence(timeout: 8) { ok.tap(); _ = ok.waitForNonExistence(timeout: 5) }
        XCTAssertTrue(app.buttons[category.isEmpty ? "hg.tower.category" : "hg.shelf.detail"].firstMatch.waitForExistence(timeout: 40), "塔上没有片")
        sleep(4)
        return app
    }
    private func category(_ app: XCUIApplication) -> String { app.buttons["hg.tower.category"].firstMatch.label }
    private func focused(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "hg.tower.tile").matching(NSPredicate(format: "selected == true")).firstMatch
    }
    private func drag(_ app: XCUIApplication, _ dx: CGFloat, _ dy: CGFloat) {
        let f = focused(app).frame
        let a = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX - app.frame.minX, dy: f.midY - app.frame.minY))
        a.press(forDuration: 0.02, thenDragTo: a.withOffset(CGVector(dx: dx, dy: dy))); sleep(3)
    }
    private func pick(_ app: XCUIApplication, _ id: String) {
        app.buttons["hg.tower.category"].firstMatch.tap(); sleep(1)
        // 上次停在别的片源：先切回短剧那一组
        let g = app.buttons.matching(identifier: "hg.shelf.group").matching(NSPredicate(format: "label == '短剧'")).firstMatch
        if g.exists { g.tap(); sleep(1) }
        app.buttons["hg.shelf.pick.\(id)"].firstMatch.tap(); sleep(4)
    }

    func testTower() {
        let app = launch("")
        pick(app, "hot"); shot("1-tower")
        XCTAssertEqual(category(app), "今日热播")
        let first = focused(app).label
        drag(app, 12, -230); shot("2-down")
        let second = focused(app).label
        XCTAssertNotEqual(second, first, "上下滑没换片"); XCTAssertEqual(category(app), "今日热播", "上下滑换了分类")
        drag(app, -190, 14); shot("3-turn")
        XCTAssertEqual(category(app), "为你推荐", "左滑没换到下一个分类")
        drag(app, 190, -14)
        XCTAssertEqual(category(app), "今日热播"); XCTAssertEqual(focused(app).label, second, "转回来没停在原位")
        for _ in 0..<4 { app.swipeUp(velocity: .fast) }
        sleep(4); shot("4-fling")
        app.buttons["hg.tower.category"].firstMatch.tap(); sleep(1); shot("5-pick")
        app.buttons["hg.shelf.pick.comic"].firstMatch.tap(); sleep(5); shot("6-picked")
        XCTAssertEqual(category(app), "漫剧推荐")
        // 点下面露出来的那张：转到正中并直接播它
        let mid = focused(app), was = mid.label, f = mid.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.maxY + 55)).tap()
        waitPlaying(app); closePlayer(app)
        XCTAssertNotEqual(focused(app).label, was, "点旁边的没转到正中")
    }

    private func row(_ app: XCUIApplication) -> String { focused(app).label }
    /// 甩一下连转几列；每列各记各的位置；斜着拖只动按着的那列
    func testFree() {
        let app = launch("")      // 启动参数会锁死分类，这里要来回换
        pick(app, "hot")
        for _ in 0..<3 { drag(app, 0, -230) }
        let deep = row(app); shot("30-deep")
        drag(app, -190, 0); XCTAssertEqual(category(app), "为你推荐")
        let first = row(app)
        drag(app, 0, -230); let next = row(app); shot("31-next")
        XCTAssertNotEqual(next, first)
        drag(app, 190, 0); XCTAssertEqual(category(app), "今日热播"); XCTAssertEqual(row(app), deep, "转回来不在原位")
        drag(app, -190, 0); XCTAssertEqual(row(app), next, "转过去不在它自己的位置")
        app.swipeRight(velocity: .fast); sleep(4); shot("32-spun")
        let spun = category(app); print("HGFOUND 甩到 \(spun)")
        XCTAssertFalse(["今日热播", "为你推荐"].contains(spun), "甩一下只转了一列")
        pick(app, "hot"); let top = row(app)
        drag(app, -170, -200); shot("33-diagonal")
        XCTAssertEqual(category(app), "为你推荐", "斜着拖没换列"); XCTAssertEqual(row(app), next, "斜着拖带动了别的列")
        drag(app, 190, 0)
        XCTAssertNotEqual(row(app), top, "斜着拖没换部")
    }

    /// 旁边几列每张封面的片名和位置
    private func sides(_ app: XCUIApplication) -> [String] {
        let mid = focused(app).frame
        return app.descendants(matching: .any).matching(identifier: "hg.tower.tile").allElementsBoundByIndex
            .map { ($0.label, $0.frame) }.filter { abs($0.1.midX - mid.midX) > mid.width * 0.4 }
            .map { "\($0.0) \(Int($0.1.midX.rounded())),\(Int($0.1.midY.rounded()))" }.sorted()
    }
    private func solo(_ zoom: String, _ n: String) {
        let app = launch("hot", zoom: zoom); sleep(4)
        let was = sides(app), film = row(app); shot("40-\(n)-before")
        XCTAssertGreaterThanOrEqual(was.count, 2, "旁边没露出别的列，比不了")
        for i in 0..<3 {
            drag(app, 0, -200)
            XCTAssertEqual(sides(app), was, "上下滑第 \(i + 1) 次，旁边的列跟着动了")
        }
        XCTAssertNotEqual(row(app), film); shot("41-\(n)-after")
    }
    func testSolo() { solo("1", "normal") }
    func testSoloSmall() { solo("0.5", "small") }

    /// 底部就是专辑那颗胶囊：点开 / 上拉选分类和片源，横拖换分类
    func testDock() {
        let app = launch("")
        pick(app, "hot")
        let dock = app.descendants(matching: .any)["hg.shelf.category"].firstMatch
        dock.tap(); sleep(1); shot("34-dock")
        app.buttons["hg.shelf.pick.comic"].firstMatch.tap(); sleep(4)
        XCTAssertEqual(category(app), "漫剧推荐"); XCTAssertTrue(dock.label.hasPrefix("漫剧推荐"), dock.label)
        let c = dock.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        c.press(forDuration: 0.05, thenDragTo: c.withOffset(CGVector(dx: 0, dy: -90))); sleep(1)
        let tabs = app.buttons.matching(identifier: "hg.shelf.group")
        XCTAssertTrue(app.buttons["hg.shelf.pick.hot"].firstMatch.isHittable, "上拉没展开")
        if tabs.count > 1 {
            tabs.element(boundBy: 1).tap(); sleep(1); shot("35-source")
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hg.shelf.pick.'")).firstMatch.tap(); sleep(6); shot("36-source-tower")
            XCTAssertNotEqual(category(app), "漫剧推荐", "没切到别的片源")
            pick(app, "comic")
        } else { print("HGFOUND 没有别的片源"); app.buttons["hg.shelf.pick.comic"].firstMatch.tap(); sleep(2) }
        let was = category(app)
        c.press(forDuration: 0.05, thenDragTo: c.withOffset(CGVector(dx: -110, dy: 0))); sleep(4)
        XCTAssertNotEqual(category(app), was, "胶囊横拖没换分类")
    }

    private func waitPlaying(_ app: XCUIApplication) {
        let surface = app.descendants(matching: .any)["hg.player.surface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 25), "没进播放页")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "value BEGINSWITH 'playing'"), evaluatedWith: surface)], timeout: 25), .completed, "没放起来")
    }
    private func closePlayer(_ app: XCUIApplication) {
        let surface = app.descendants(matching: .any)["hg.player.surface"].firstMatch
        let close = app.descendants(matching: .any)["hg.player.close"].firstMatch
        if close.exists && close.isHittable { close.tap() } else {
            // 返回键自动收起了：左边缘右滑退出
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)))
        }
        XCTAssertTrue(surface.waitForNonExistence(timeout: 10), "没退出播放页"); sleep(1)
    }
    private func previewing(_ app: XCUIApplication, _ on: Bool, _ why: String, timeout: TimeInterval = 25) {
        let p = NSPredicate { _, _ in MainActor.assumeIsolated { (self.focused(app).value as? String == "预览中") == on } }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: p, evaluatedWith: nil)], timeout: timeout), .completed, why)
    }

    /// 停下来自动预览；胶囊上能静音、关自动播放；点封面接着放，退回来还在放
    func testPreview() {
        let app = launch("hot")
        let auto = app.buttons["hg.shelf.autoplay"].firstMatch, sound = app.buttons["hg.shelf.sound"].firstMatch
        if auto.label == "自动播放关" { auto.tap() }
        previewing(app, true, "停下来没自动预览"); sleep(2); shot("20-preview")
        let before = sound.label
        sound.tap(); sleep(1); XCTAssertNotEqual(sound.label, before, "静音没切换"); sound.tap()
        auto.tap(); previewing(app, false, "关了自动播放还在放", timeout: 6)
        drag(app, 0, -230); sleep(4); previewing(app, false, "关了自动播放，换一部又放了", timeout: 3)
        auto.tap(); previewing(app, true, "重新打开没放")
        focused(app).tap(); waitPlaying(app); shot("21-player")
        closePlayer(app); previewing(app, true, "退回来没接着放", timeout: 10); shot("22-back")
        XCTAssertTrue(app.buttons["hg.shelf.detail"].firstMatch.isHittable)
    }

    func testPinch() {
        let app = launch("hot")
        let was = focused(app).label, start = focused(app).frame.width
        focused(app).pinch(withScale: 3, velocity: 3); sleep(2); shot("23-big")
        let big = focused(app).frame.width
        XCTAssertGreaterThan(big, start * 1.15, "放大没变大")
        focused(app).pinch(withScale: 0.3, velocity: -2); sleep(4); shot("24-small")
        let small = focused(app).frame.width
        XCTAssertLessThan(small, big * 0.7, "捏小没变小")
        XCTAssertEqual(focused(app).label, was, "缩放时换了片")
        XCTAssertFalse(app.descendants(matching: .any)["hg.player.surface"].firstMatch.exists, "缩放误点进了播放")
        for _ in 0..<2 { drag(app, 0, -200) }
        shot("25-small-down")
        XCUIDevice.shared.orientation = .landscapeLeft; sleep(5); shot("26-small-landscape")
        XCUIDevice.shared.orientation = .portrait; sleep(3)
    }

    func testDetail() {
        let app = launch("hot")
        app.buttons["hg.shelf.detail"].firstMatch.tap(); sleep(4); shot("7-detail")
        XCTAssertFalse(app.descendants(matching: .any)["hg.player.surface"].firstMatch.exists, "点详情就播了")
        XCTAssertFalse(app.buttons["hg.shelf.detail"].firstMatch.isHittable, "没进详情")
    }

    /// 专辑用的是同一颗胶囊：横竖屏都有「详情」，点了进详情不播放；分类照样能点开选
    func testShelfDetail() {
        let app = launch("hot", style: "shelf")
        let detail = app.buttons["hg.shelf.detail"].firstMatch, dock = app.descendants(matching: .any)["hg.shelf.category"].firstMatch
        shot("50-shelf")
        dock.tap(); sleep(1); shot("51-shelf-open")
        XCTAssertTrue(app.buttons["hg.shelf.pick.comic"].firstMatch.isHittable, "分类没展开"); dock.tap(); sleep(1)
        XCUIDevice.shared.orientation = .landscapeLeft; sleep(5); shot("52-shelf-landscape")
        XCTAssertTrue(detail.isHittable, "横屏点不到详情")
        XCUIDevice.shared.orientation = .portrait; sleep(4)
        detail.tap(); sleep(4); shot("53-shelf-detail")
        XCTAssertFalse(app.descendants(matching: .any)["hg.player.surface"].firstMatch.exists, "点详情就播了")
        XCTAssertFalse(detail.isHittable, "没进详情")
    }

    /// 各种屏幕横竖各一张
    func testLayouts() {
        let app = launch("hot")
        shot("8-portrait")
        XCUIDevice.shared.orientation = .landscapeLeft; sleep(4); shot("9-landscape")
        XCTAssertTrue(app.buttons["hg.shelf.detail"].firstMatch.isHittable, "横屏点不到详情")
        XCTAssertTrue(focused(app).isHittable)
        XCUIDevice.shared.orientation = .portrait; sleep(3)
        XCTAssertTrue(app.buttons["hg.shelf.detail"].firstMatch.isHittable, "转回来点不到详情")
    }

    /// 横封面为主的 NAS 影库（先跑过 HGVodSourceTests/test4NAS）：TEST_RUNNER_HG_WALL_CATEGORY=分类编号
    func testNAS() throws {
        guard let c = ProcessInfo.processInfo.environment["HG_WALL_CATEGORY"] else { throw XCTSkip("没给 HG_WALL_CATEGORY") }
        let app = launch(c)
        shot("12-nas")
        app.buttons["hg.shelf.detail"].firstMatch.tap(); sleep(3); shot("13-nas-info")
        app.buttons["播放"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["hg.player.surface"].firstMatch.waitForExistence(timeout: 25), "没进播放页")
    }

    func testSetting() {
        let app = XCUIApplication()
        app.launchEnvironment["HG_GESTURE_GUIDE"] = "0"
        app.launch()
        let mine = app.buttons["hg.nav.tab.mine"].firstMatch
        XCTAssertTrue(mine.waitForExistence(timeout: 20)); sleep(3); mine.tap()
        let entry = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "设置")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 20)); entry.tap()
        let b = app.buttons["片塔"].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 8)); b.tap(); sleep(1); shot("11-setting")
        XCTAssertTrue(b.isSelected)
    }
}
