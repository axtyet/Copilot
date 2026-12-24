import XCTest

final class AppLaunchDiscoverSmokeTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui.homeDock.mode.v2", "2", "-ui-test-discover-fixture", "-discover.displayMode", "list"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "mtsk-discover-\(UUID().uuidString).sqlite"
        app.launchInSimplifiedChinese()
    }

    override func tearDownWithError() throws {
        if testRun?.failureCount ?? 0 > 0 {
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = "Discover navigation failure"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        app.terminate()
    }

    @MainActor
    func testModernRootDiscoverRoundTripKeepsAppForegroundAndResponsive() throws {
        for iteration in 0..<20 {
            let rootModePicker = app.descendants(matching: .any)["home.mode.picker"].firstMatch
            XCTAssertTrue(
                rootModePicker.waitForExistence(timeout: 8),
                "Root mode picker missing before iteration \(iteration)"
            )
            let discoverButton = rootModePicker.buttons["发现"]
            XCTAssertTrue(
                waitUntilHittable(discoverButton, timeout: 5),
                "Discover button is not hittable at iteration \(iteration)"
            )
            discoverButton.tap()

            let discoverModePicker = app.buttons["discover.mode.ranking"]
            XCTAssertTrue(
                discoverModePicker.waitForExistence(timeout: 5),
                "Discover page missing at iteration \(iteration)"
            )

            if iteration == 0 || iteration == 19 {
                XCTAssertTrue(
                    waitUntilHittable(discoverModePicker, timeout: 5),
                    "Discover ranking mode is not interactive at iteration \(iteration)"
                )
                if iteration == 0 {
                    discoverModePicker.tap()
                }
                let sourceButton = app.buttons["discover.source.ui-test-discover"]
                XCTAssertTrue(
                    sourceButton.waitForExistence(timeout: 5),
                    "Discover source control did not load the deterministic fixture"
                )
                XCTAssertTrue(
                    waitUntilHittable(sourceButton, timeout: 5),
                    "Discover source control is not interactive"
                )
            }

            XCTAssertEqual(app.state, .runningForeground)
            XCTAssertFalse(
                app.buttons["root.back.button"].exists,
                "Discover must stay a peer home, not a pushed page"
            )
            let bookshelfButton = app.buttons["root.discover.back.button"]
            XCTAssertTrue(
                waitUntilHittable(bookshelfButton, timeout: 5),
                "Bookshelf mode is not hittable at iteration \(iteration)"
            )
            bookshelfButton.tap()
            XCTAssertTrue(
                rootModePicker.waitForExistence(timeout: 5),
                "Bookshelf did not recover at iteration \(iteration)"
            )
            XCTAssertTrue(rootModePicker.isHittable)
            XCTAssertEqual(app.state, .runningForeground)
        }
    }

    private func waitUntilHittable(
        _ element: XCUIElement,
        timeout: TimeInterval
    ) -> Bool {
        let predicate = NSPredicate { _, _ in
            element.exists && element.isHittable
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
