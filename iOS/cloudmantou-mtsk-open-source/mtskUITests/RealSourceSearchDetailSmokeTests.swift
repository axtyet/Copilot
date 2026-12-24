import XCTest

/// 真实书源全链路测试：导入真实书源（七猫红笺版）→ 真实搜索 → 点书进详情页。
/// 目的：复现 iOS 16 真机"搜书点书进详情闪退"。fixture 书太简单无法触发，
/// 真实书源带 JS 规则和真实解析，是用户闪退的完整场景。
/// 崩溃时 XCUITest 直接失败并在日志里留下崩溃堆栈。
///
/// URL scheme 的投递方式：UI 测试目标用 iOS Simulator SDK 编译，不能实例化
/// Foundation.Process（只支持 macOS / Mac Catalyst）。改为把 scheme 写进启动环境变量
/// MTSK_UI_TEST_BOOT_DEEPLINK，由 App 启动后喂给同一套 handleOpenURL 逻辑。
final class RealSourceSearchDetailSmokeTests: XCTestCase {
    private var app: XCUIApplication!

    /// 分支里托管的书源文件（公开 raw 链接，模拟器可直接下载）。
    private static let sourceURL = "https://raw.githubusercontent.com/huaxiaoyanga/mtsk-open-source/codex/ios16-search-slow-source-upstream/test-sources/qimao-hongjian.json"
    /// 搜索关键字：七猫站点的热门书（URL 编码后的"斗破苍穹"）。
    private static let searchURL = "mtsk://search?q=%E6%96%97%E7%A0%B4%E8%8B%8D%E7%A9%B9"

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "mtsk-realsource-\(UUID().uuidString).sqlite"
        app.launchInSimplifiedChinese()
    }

    override func tearDownWithError() throws {
        if testRun?.failureCount ?? 0 > 0 {
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = "Real source search-detail crash"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        app.terminate()
    }

    @MainActor
    func testImportRealSourceSearchAndOpenDetailWithoutCrash() throws {
        // 1. 启动并投递书源导入 scheme（App 启动后从环境变量读取并处理）。
        Self.launch(app, withDeeplink: "mtsk://import?src=\(Self.sourceURL)")

        let importConfirm = app.buttons["source.import.confirmSelected.button"]
        XCTAssertTrue(
            importConfirm.waitForExistence(timeout: 30),
            "导入预览未出现：书源下载失败或链接不可达"
        )
        importConfirm.tap()

        // 2. 等导入预览关闭（导入完成）。
        let sheetGone = NSPredicate { [app] _, _ in
            !(app?.buttons["source.import.confirmSelected.button"].exists ?? true)
        }
        let goneExpectation = XCTNSPredicateExpectation(predicate: sheetGone, object: nil)
        XCTWaiter.wait(for: [goneExpectation], timeout: 30)

        // 3. 重启并投递搜索 scheme（栈根路由直接带关键字）。
        Self.launch(app, withDeeplink: Self.searchURL)
        let searchScope = app.buttons["search.scope.menu"]
        XCTAssertTrue(searchScope.waitForExistence(timeout: 15), "搜索页未打开")

        // 4. 等真实搜索结果（真实网络 + 书源解析，给足时间）。
        let anyResult = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'search.result.'"))
            .firstMatch
        XCTAssertTrue(
            anyResult.waitForExistence(timeout: 90),
            "真实书源搜索 90 秒内无结果：书源失效、网络被拒或搜索解析崩溃（见日志）"
        )
        XCTAssertEqual(app.state, .runningForeground, "搜索过程中 App 退出前台：疑似闪退")

        // 5. 点书进详情页——闪退高发点。
        anyResult.tap()
        let appeared = Self.waitForAnyDetailElement(in: app, timeout: 20)
        XCTAssertEqual(
            app.state, .runningForeground,
            "点击书籍后 App 已不在前台：详情页闪退复现（详见崩溃日志附件）"
        )
        XCTAssertTrue(appeared, "详情页元素未出现：push 失败或崩溃")
    }

    /// 用启动环境变量把 URL scheme 交给 App，替代 Process/simctl（iOS 测试目标不可编译 Process）。
    private static func launch(_ app: XCUIApplication, withDeeplink url: String) {
        if app.state != .notRunning { app.terminate() }
        app.launchEnvironment["MTSK_UI_TEST_BOOT_DEEPLINK"] = url
        app.launch()
    }

    /// 详情页标识随外观主题不同而不同，任一出现即视为进入成功。
    private static func waitForAnyDetailElement(in app: XCUIApplication, timeout: TimeInterval) -> Bool {
        let identifiers = [
            "detail.yelan.title",
            "detail.startReading.button",
            "detail.catalog.button",
            "detail.back.button",
            "detail.switchSource.button",
        ]
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            for id in identifiers where app.descendants(matching: .any)[id].firstMatch.exists {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        return false
    }
}
