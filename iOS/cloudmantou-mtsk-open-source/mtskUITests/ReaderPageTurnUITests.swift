import XCTest

/// 从发现页进入真实阅读器。只在 C15 测试库中注入系统动效输入，不替换手势或翻页实现。
@MainActor
final class ReaderPageTurnUITests: XCTestCase {
    private let app = XCUIApplication()

    private struct Page: Equatable {
        let chapter: Int
        let index: Int
        let count: Int
        let offset: Int
        let text: String

        init?(text: String, value: String, policy: String) {
            guard value.hasPrefix(policy) else { return nil }
            let parts = value.dropFirst(policy.count).split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count == 4, let chapter = Int(parts[0]), let index = Int(parts[1]),
                  let count = Int(parts[2]), let offset = Int(parts[3]),
                  chapter >= 0, index >= 0, index < count, offset >= 0 else { return nil }
            guard !text.isEmpty else { return nil }
            self.chapter = chapter
            self.index = index
            self.count = count
            self.offset = offset
            self.text = text
        }
    }

    private var expectedPolicy = ""

    func testReaderBackgroundManagerOffersXMSExport() throws {
        app.launchEnvironment["MTSK_UI_XMS_FIXTURE"] = "1"
        _ = try openReader(mode: 0, reduced: false)
        let canvas = try XCTUnwrap(canvases.first(where: { $0.isHittable }))
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let settings = app.buttons["设置"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let theme = app.buttons["更多主题"].firstMatch
        XCTAssertTrue(theme.waitForExistence(timeout: 5))
        theme.tap()
        let manager = app.buttons["reader.appearance.manageBackgrounds"].firstMatch
        XCTAssertTrue(manager.waitForExistence(timeout: 5))
        manager.tap()
        XCTAssertTrue(app.buttons["reader.appearance.importTheme"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["reader.appearance.importBackground"].exists)
        app.buttons["reader.appearance.done"].tap()
        XCTAssertTrue(manager.waitForExistence(timeout: 5))
        manager.tap()
        let customTheme = app.buttons["reader.appearance.theme.-1"].firstMatch
        XCTAssertTrue(customTheme.waitForExistence(timeout: 5))
        customTheme.press(forDuration: 1)
        XCTAssertTrue(app.buttons["导出 XMS 主题"].waitForExistence(timeout: 5))
    }

    private func openReader(mode: Int, reduced: Bool, follows: Bool = true,
                            tapAnimation: Bool = true, longChapters: Bool = true, paragraphs: Bool = false,
                            flakyParagraphs: Bool = false) throws -> Page {
        try enterReader(mode: mode, reduced: reduced, follows: follows, tapAnimation: tapAnimation,
                        longChapters: longChapters, paragraphs: paragraphs, flakyParagraphs: flakyParagraphs)
        let page = try waitForPage(chapter: 0, index: 0, timeout: 20)
        XCTAssertTrue(page.text.contains("第一章正文"))
        if longChapters { XCTAssertGreaterThanOrEqual(page.count, 4) }
        return page
    }

    private func enterReader(mode: Int, reduced: Bool, follows: Bool, tapAnimation: Bool,
                             longChapters: Bool, paragraphs: Bool, scrollDatabase: String? = nil,
                             jsParagraphs: Bool = false, flakyParagraphs: Bool = false) throws {
        continueAfterFailure = false
        let layout: [String: Any] = [
            "tr_turnPageType": mode, "tr_fontSize": 22,
            "reader.page.turn.animation": tapAnimation,
            "reader.page.turn.followSystemReduceMotion": follows,
            "reader.tutorial.completed": true, "reader.tutorial.never.show": true
        ]
        let data = try JSONSerialization.data(withJSONObject: layout)
        app.launchArguments = ["-ui-testing", "-ui-test-reading-fixture", "-ui-test-collection-fixture",
                               "-app.skin", "refined", "-app.theme", "builtin.refined",
                               "-ui.homeDock.mode.v2", "1",
                               "-discover.displayMode", "curated"]
        if longChapters { app.launchArguments.append("-ui-test-long-reader-pages") }
        if jsParagraphs { app.launchArguments.append("-ui-test-js-paragraph-fixture") }
        if paragraphs { app.launchArguments.append("-ui-test-paragraph-fixture") }
        if flakyParagraphs { app.launchArguments.append("-ui-test-paragraph-flaky-fixture") }
        if scrollDatabase != nil { app.launchArguments.append("-ui-test-scroll-stability-fixture") }
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = scrollDatabase ?? "mtsk-reading-flow-\(UUID().uuidString).sqlite"
        app.launchEnvironment["MTSK_UI_READER_LAYOUT"] = String(decoding: data, as: UTF8.self)
        app.launchEnvironment["MTSK_UI_PAGE_TURN_REDUCE_MOTION"] = reduced ? "1" : "0"
        let swipe = reduced && follows ? "reduced" : "native"
        let tap = tapAnimation && !(reduced && follows) ? "animated" : "instant"
        expectedPolicy = "page|\(mode)|\(swipe)|\(tap)|"
        app.launchInSimplifiedChinese()
        addTeardownBlock { [app] in
            await MainActor.run { app.terminate() }
        }

        let discover: XCUIElement
        if #available(iOS 26.0, *) {
            discover = app.dockItem("home.dock.discover")
        } else {
            let picker = app.descendants(matching: .any)["home.mode.picker"].firstMatch
            discover = picker.buttons["发现"]
        }
        XCTAssertTrue(discover.waitForExistence(timeout: 10))
        discover.tap()
        XCTAssertTrue(app.buttons["discover.source.c15-reading-flow"].waitForExistence(timeout: 10))
        let book = app.descendants(matching: .any)["dengxia.discover.hero.0"].firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 10))
        book.tap()
        let start = app.buttons["detail.startReading.button"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        let ready = expectation(for: NSPredicate(format: "enabled == YES AND hittable == YES"), evaluatedWith: start)
        wait(for: [ready], timeout: 10)
        start.tap()
    }

    // 转场可能同时暴露预加载的相邻页。只接受唯一可触达且连续稳定的正文。
    private func waitForPage(chapter: Int, index: Int, timeout: TimeInterval = 8,
                             file: StaticString = #filePath, line: UInt = #line) throws -> Page {
        let deadline = Date().addingTimeInterval(timeout)
        var candidate: Page?
        var since = Date()
        var lastValues = [String]()
        repeat {
            let visible = canvases.filter { $0.isHittable }
            lastValues = visible.compactMap { $0.value as? String }
            var current: Page?
            if visible.count == 1, let value = lastValues.first,
               let page = Page(text: visible[0].label, value: value, policy: expectedPolicy),
               page.chapter == chapter, page.index == index {
                current = page
            }
            if current != candidate {
                candidate = current
                since = Date()
            } else if let current, Date().timeIntervalSince(since) >= 0.45 {
                XCTAssertEqual(app.state, .runningForeground, file: file, line: line)
                return current
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        } while Date() < deadline

        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Expected chapter \(chapter) page \(index)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        return try XCTUnwrap(nil as Page?, "期望 \(expectedPolicy)\(chapter)|\(index)，实际 \(lastValues)",
                             file: file, line: line)
    }

    private var canvases: [XCUIElement] {
        app.staticTexts.matching(identifier: "reader.canvas.left").allElementsBoundByIndex
    }

    private func drag(forward: Bool = true, vertical: Bool = false, short: Bool = false) throws {
        let canvas = try XCTUnwrap(canvases.first(where: { $0.isHittable }))
        let start: CGFloat = forward ? 0.82 : 0.18
        let length = vertical ? canvas.frame.height : canvas.frame.width
        let distance = short ? 20 / length : 0.64
        let end = start + (forward ? -distance : distance)
        func point(_ position: CGFloat) -> XCUICoordinate {
            canvas.coordinate(withNormalizedOffset: vertical
                ? CGVector(dx: 0.48, dy: position) : CGVector(dx: position, dy: 0.48))
        }
        point(start).press(forDuration: 0.04, thenDragTo: point(end),
                           withVelocity: short ? .slow : .fast, thenHoldForDuration: short ? 0.18 : 0)
    }

    private func checkRoundTrip(mode: Int, reduced: Bool, follows: Bool = true,
                                tapAnimation: Bool = true) throws {
        let first = try openReader(mode: mode, reduced: reduced, follows: follows, tapAnimation: tapAnimation)
        try drag(vertical: mode == 2)
        let next = try waitForPage(chapter: 0, index: 1)
        XCTAssertEqual(next.count, first.count)
        XCTAssertGreaterThan(next.offset, first.offset)
        XCTAssertNotEqual(next.text, first.text)
        try drag(forward: false, vertical: mode == 2)
        let restored = try waitForPage(chapter: 0, index: 0)
        XCTAssertEqual(restored, first)
    }

    func testScrollModeSameSliceSettleAndRelaunchPersistence() throws {
        let database = "mtsk-reading-flow-scroll-\(UUID().uuidString).sqlite"
        func launch() throws {
            try enterReader(mode: 3, reduced: false, follows: true, tapAnimation: true,
                            longChapters: true, paragraphs: false, scrollDatabase: database)
        }
        func waitForPosition(after offset: Int, requireSave: Bool) throws -> (chapter: String, slice: Int, offset: Int) {
            let probe = app.descendants(matching: .any)["reader.scroll.position"].firstMatch
            let deadline = Date().addingTimeInterval(20)
            var last = ""
            repeat {
                if probe.exists, let value = probe.value as? String {
                    last = value
                    let parts = value.split(separator: "|")
                    if parts.count == 4, let slice = Int(parts[1]), let current = Int(parts[2]),
                       current > offset, parts[3] != "active", !requireSave || parts[3] == "saved" {
                        return (String(parts[0]), slice, current)
                    }
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            } while Date() < deadline
            throw NSError(domain: "ReaderScrollProbe", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "未等到确认位置，最后一次读数 \(last)"
            ])
        }

        try launch()
        let initial = try waitForPosition(after: -1, requireSave: false)
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.43))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        let moved = try waitForPosition(after: initial.offset, requireSave: true)
        XCTAssertEqual(moved.chapter, initial.chapter)
        XCTAssertEqual(moved.slice, initial.slice)
        app.terminate()
        try launch()
        let restored = try waitForPosition(after: initial.offset, requireSave: false)
        XCTAssertEqual(restored.chapter, moved.chapter)
        XCTAssertEqual(restored.slice, moved.slice)
        XCTAssertEqual(restored.offset, moved.offset)
    }

    func testJSParagraphReviewRepliesPaginationAndClose() throws {
        try enterReader(mode: 0, reduced: false, follows: true, tapAnimation: true,
                        longChapters: true, paragraphs: false, jsParagraphs: true)
        let page = try waitForPage(chapter: 0, index: 0, timeout: 20)
        XCTAssertTrue(page.text.contains("第一章正文"))
        let bubble = app.buttons["reader.paragraph.0"].firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["reader.paragraph.1"].exists)
        bubble.tap()
        let comment = app.buttons["paragraph.replies"].firstMatch
        XCTAssertTrue(comment.waitForExistence(timeout: 8))
        XCTAssertTrue(comment.label.contains("林中客"))
        XCTAssertTrue(comment.label.contains("窗前有雨"))
        XCTAssertTrue(comment.isHittable)
        XCTAssertFalse(app.staticTexts["第二页短评"].exists)
        comment.tap()
        XCTAssertTrue(app.staticTexts["也听见屋檐下的雨了"].waitForExistence(timeout: 8))
        app.buttons["paragraph.more"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["第二页短评"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["paragraph.more"].exists)
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = "js-paragraph-replies"
        image.lifetime = .keepAlways
        add(image)
        app.buttons["关闭"].firstMatch.tap()
        XCTAssertEqual(try waitForPage(chapter: 0, index: 0), page)
    }

    func testJSChapterReviewsFromSourceMenu() throws {
        try enterReader(mode: 0, reduced: false, follows: true, tapAnimation: true,
                        longChapters: true, paragraphs: false, jsParagraphs: true)
        let page = try waitForPage(chapter: 0, index: 0, timeout: 20)
        XCTAssertTrue(app.buttons["reader.paragraph.0"].waitForExistence(timeout: 12))
        let sources = app.buttons["reader.floating.paragraphReviews"].firstMatch
        if !sources.exists || !sources.isHittable {
            let canvas = try XCTUnwrap(canvases.first(where: { $0.isHittable }))
            canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(sources.waitForExistence(timeout: 6))
        sources.tap()
        let current = app.buttons["当前书源的段评"].firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 8))
        current.tap()
        XCTAssertTrue(app.navigationBars["章评"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["整章的短评"].waitForExistence(timeout: 8))
        app.navigationBars["章评"].buttons["关闭"].firstMatch.tap()
        XCTAssertTrue(current.waitForExistence(timeout: 8))
        app.navigationBars["段评来源"].buttons["关闭"].firstMatch.tap()
        XCTAssertEqual(try waitForPage(chapter: 0, index: 0), page)
    }

    func testXBSParagraphReviewWithoutRepagination() throws {
        let page = try openReader(mode: 0, reduced: false, paragraphs: true)
        let bubble = app.buttons["reader.paragraph.0"].firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 12))
        XCTAssertTrue(bubble.isHittable)
        XCTAssertFalse(app.buttons["reader.paragraph.1"].exists)
        func capture(_ name: String) {
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        capture("xbs-reader")
        bubble.tap()
        XCTAssertTrue(app.navigationBars["段评"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["纸上春天"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["读到这里，刚好下起了雨。"].exists)
        let excerpt = app.descendants(matching: .any)["paragraph.excerpt"].firstMatch
        XCTAssertTrue(excerpt.label.contains("第一章正文"))
        capture("xbs-sheet")
        app.buttons["关闭"].firstMatch.tap()
        XCTAssertEqual(try waitForPage(chapter: 0, index: 0), page)
        try drag(vertical: false)
        let next = try waitForPage(chapter: 0, index: 1)
        XCTAssertEqual(next.count, page.count)
        XCTAssertFalse(bubble.exists && bubble.isHittable)
    }

    /// 回归：段评不能只在刚打开的那一章有。连续翻页进第二章后，
    /// 气泡仍要出现，点开看到的摘录应是第二章正文。
    func testXBSParagraphReviewAfterCrossingChapter() throws {
        var last = try openReader(mode: 0, reduced: false, longChapters: false, paragraphs: true)
        let bubble = app.buttons["reader.paragraph.0"].firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 12))
        for index in 1..<last.count {
            try drag()
            last = try waitForPage(chapter: 0, index: index)
        }
        try drag()
        let second = try waitForPage(chapter: 1, index: 0, timeout: 15)
        XCTAssertTrue(second.text.contains("第二章正文"))
        XCTAssertTrue(bubble.waitForExistence(timeout: 12))
        XCTAssertTrue(bubble.isHittable)
        bubble.tap()
        XCTAssertTrue(app.navigationBars["段评"].waitForExistence(timeout: 8))
        let excerpt = app.descendants(matching: .any)["paragraph.excerpt"].firstMatch
        XCTAssertTrue(excerpt.label.contains("第二章正文"))
    }

    /// 回归：下一章预查计数首次失败（模拟暂时网络错误）不能被当成功缓存；
    /// 网络恢复后翻入第二章（正文版本不变）应重新请求并显示气泡。
    func testXBSParagraphReviewRetriesAfterPrefetchFailure() throws {
        var last = try openReader(mode: 0, reduced: false, longChapters: false,
                                  paragraphs: true, flakyParagraphs: true)
        let bubble = app.buttons["reader.paragraph.0"].firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 12))
        for index in 1..<last.count {
            try drag()
            last = try waitForPage(chapter: 0, index: index)
        }
        try drag()
        let second = try waitForPage(chapter: 1, index: 0, timeout: 15)
        XCTAssertTrue(second.text.contains("第二章正文"))
        XCTAssertTrue(bubble.waitForExistence(timeout: 12))
        XCTAssertTrue(bubble.isHittable)
    }

    func testXBSParagraphReviewWhileScrolling() throws {
        try enterReader(mode: 3, reduced: false, follows: true, tapAnimation: true, longChapters: true, paragraphs: true)
        let bubble = app.buttons["reader.paragraph.0"].firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 20))
        bubble.tap()
        XCTAssertTrue(app.navigationBars["段评"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["读到这里，刚好下起了雨。"].waitForExistence(timeout: 8))
    }

    func testCurlSwipeWithTapAnimationOff() throws {
        try checkRoundTrip(mode: 1, reduced: false, tapAnimation: false)
    }

    func testPaperSwipe() throws {
        try checkRoundTrip(mode: 4, reduced: false)
    }

    func testLightWipeSwipe() throws {
        try checkRoundTrip(mode: 5, reduced: false)
    }

    func testReducedMotionCurlStillSwipes() throws {
        try checkRoundTrip(mode: 1, reduced: true)
    }

    func testReducedMotionPaperStillSwipes() throws {
        try checkRoundTrip(mode: 4, reduced: true)
    }

    func testReducedMotionLightWipeStillSwipes() throws {
        try checkRoundTrip(mode: 5, reduced: true)
    }

    func testReducedMotionVerticalSwipe() throws {
        try checkRoundTrip(mode: 2, reduced: true, tapAnimation: false)
    }

    func testReaderOptOutKeepsInteractiveSwipe() throws {
        try checkRoundTrip(mode: 1, reduced: true, follows: false)
    }

    func testShortDragCancelsAndNextSwipeStillWorks() throws {
        let first = try openReader(mode: 0, reduced: false)
        try drag(short: true)
        let cancelled = try waitForPage(chapter: 0, index: 0)
        XCTAssertEqual(cancelled, first)
        try drag()
        let next = try waitForPage(chapter: 0, index: 1)
        XCTAssertGreaterThan(next.offset, first.offset)
    }

    func testConsecutiveSwipesReturnToSameAnchor() throws {
        let first = try openReader(mode: 0, reduced: false)
        var pages = [first]
        for index in 1...3 {
            try drag()
            let page = try waitForPage(chapter: 0, index: index)
            XCTAssertGreaterThan(page.offset, pages[index - 1].offset)
            XCTAssertNotEqual(page.text, pages[index - 1].text)
            pages.append(page)
        }
        for index in (0...2).reversed() {
            try drag(forward: false)
            let page = try waitForPage(chapter: 0, index: index)
            XCTAssertEqual(page, pages[index])
        }
    }

    func testCrossChapterAndReturnToLastPage() throws {
        var last = try openReader(mode: 0, reduced: false, longChapters: false)
        for index in 1..<last.count {
            try drag()
            last = try waitForPage(chapter: 0, index: index)
        }
        try drag()
        let second = try waitForPage(chapter: 1, index: 0, timeout: 15)
        XCTAssertTrue(second.text.contains("第二章正文"))
        try drag(forward: false)
        let returned = try waitForPage(chapter: 0, index: last.index, timeout: 15)
        XCTAssertEqual(returned, last)
    }
}
