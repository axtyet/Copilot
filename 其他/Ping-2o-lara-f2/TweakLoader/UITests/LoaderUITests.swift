import XCTest

final class LoaderUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launchEnvironment["LOADER_TEST_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.buttons["host"].waitForExistence(timeout: 15))
        status("Not applied · 0 active")
    }

    private func toggle(_ name: String, expectedValue: String = "1") {
        let element = app.switches[name].firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 4), name)
        let control = element.switches.firstMatch
        if control.exists {
            control.press(forDuration: 0.16)
        } else {
            element.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: -28, dy: 0)).press(forDuration: 0.16)
        }
        let check = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expectedValue), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [check], timeout: 6), .completed, name)
    }

    private func status(_ value: String) {
        let element = app.staticTexts["status"]
        let expected = NSPredicate(format: "label CONTAINS %@", value)
        let check = XCTNSPredicateExpectation(predicate: expected, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [check], timeout: 5), .completed, app.debugDescription)
    }

    private func tapApply() {
        let button = app.buttons["apply"]
        XCTAssertTrue(button.waitForExistence(timeout: 4))
        XCTAssertTrue(button.isEnabled)
        button.press(forDuration: 0.16)
    }

    private func tapRevert() {
        let button = app.buttons["revert"]
        XCTAssertTrue(button.waitForExistence(timeout: 4))
        XCTAssertTrue(button.isEnabled)
        button.press(forDuration: 0.16)
    }

    private func assertApplyBarHidden() {
        XCTAssertFalse(app.buttons["revert"].exists)
        XCTAssertFalse(app.buttons["apply"].exists)
    }

    private func assertHostApplyCount(_ expected: String) {
        app.buttons["host"].press(forDuration: 0.16)
        XCTAssertTrue(app.buttons["reapply"].waitForExistence(timeout: 4))
        let row = app.descendants(matching: .any)["applyCount"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 4), app.debugDescription)
        let hasText = NSPredicate(format: "label CONTAINS %@ OR value == %@", expected, expected)
        XCTAssertTrue(hasText.evaluate(with: row) || app.staticTexts[expected].exists, app.debugDescription)
        app.buttons["Done"].press(forDuration: 0.16)
        XCTAssertTrue(app.buttons["reapply"].waitForNonExistence(timeout: 5))
    }

    private func addMenu(_ title: String) {
        app.buttons["add"].press(forDuration: 0.15)
        let command = app.buttons[title]
        XCTAssertTrue(command.waitForExistence(timeout: 6))
        command.press(forDuration: 0.16)
    }

    private func moreMenu(_ identifierOrTitle: String) {
        let more = app.buttons["more"]
        XCTAssertTrue(more.waitForExistence(timeout: 4))
        more.press(forDuration: 0.15)
        let command = app.buttons[identifierOrTitle]
        XCTAssertTrue(command.waitForExistence(timeout: 6))
        command.press(forDuration: 0.16)
    }

    private func capture(_ title: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = title
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testPreviewBeforeEnabling() {
        // Apply/Revert bar stays hidden when there are no unapplied changes.
        assertApplyBarHidden()
        app.buttons["more"].press(forDuration: 0.15)
        let savedApply = app.buttons["apply"]
        XCTAssertTrue(savedApply.waitForExistence(timeout: 4))
        XCTAssertTrue(savedApply.isEnabled)
        let quickReapply = app.buttons["quickReapply"]
        XCTAssertTrue(quickReapply.exists)
        XCTAssertFalse(quickReapply.isEnabled)
        // Dismiss menu before continuing.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).press(forDuration: 0.1)
        XCTAssertTrue(savedApply.waitForNonExistence(timeout: 4))

        assertHostApplyCount("0")
        app.buttons["expand.lara.snow"].press(forDuration: 0.16)
        let preview = app.staticTexts["previewTitle"]
        XCTAssertTrue(preview.waitForExistence(timeout: 4))
        XCTAssertEqual(preview.label, "Preview · Snow")
        XCTAssertEqual(app.switches["enable.lara.snow"].firstMatch.value as? String, "0")
        status("Not applied · 0 active")
        capture("Disabled recipe preview")
        app.buttons["host"].press(forDuration: 0.16)
        XCTAssertTrue(app.buttons["reapply"].waitForExistence(timeout: 4))
        capture("Host controls")
        app.buttons["Done"].press(forDuration: 0.16)
        app.buttons["expand.lara.snow"].press(forDuration: 0.16)
        XCTAssertEqual(preview.label, "Home preview")
        status("Not applied · 0 active")
    }

    func testDraftRevertAndReapply() {
        assertApplyBarHidden()
        toggle("enable.lara.snow")
        status("Unapplied")
        XCTAssertTrue(app.buttons["revert"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["revert"].isEnabled)
        XCTAssertTrue(app.buttons["apply"].isEnabled)
        assertHostApplyCount("0")

        tapRevert()
        XCTAssertEqual(app.switches["enable.lara.snow"].firstMatch.value as? String, "0")
        status("Not applied · 0 active")
        XCTAssertTrue(app.buttons["revert"].waitForNonExistence(timeout: 4))
        assertApplyBarHidden()
        assertHostApplyCount("0")

        toggle("enable.lara.snow")
        status("Unapplied")
        tapApply()
        status("Applied · 1 active")
        XCTAssertTrue(app.buttons["revert"].waitForNonExistence(timeout: 4))
        assertApplyBarHidden()
        assertHostApplyCount("1")

        moreMenu("quickReapply")
        status("Applied · 1 active")
        assertHostApplyCount("2")
    }

    func testEffectsAndRelaunch() {
        toggle("enable.lara.snow")
        toggle("enable.lara.shapes")
        toggle("enable.lara.bounce")
        toggle("enable.lara.cylinder")
        status("Unapplied")
        assertHostApplyCount("0")
        tapApply()
        status("Applied · 4 active")
        XCTAssertTrue(app.buttons["revert"].waitForNonExistence(timeout: 4))
        capture("Effects")
        app.buttons["expand.lara.shapes"].press(forDuration: 0.16)
        toggle("setting.hideLabels")
        status("Unapplied")
        capture("Inline settings")
        tapApply()
        status("Applied · 4 active")
        app.terminate()
        app.launch()
        // Relaunch previews saved configuration without calling the host.
        status("Not applied · 4 active")
        assertApplyBarHidden()
        assertHostApplyCount("0")
        app.buttons["expand.lara.shapes"].press(forDuration: 0.16)
        let hidden = app.switches["setting.hideLabels"].firstMatch
        XCTAssertTrue(hidden.waitForExistence(timeout: 3))
        XCTAssertEqual(hidden.value as? String, "1")
        app.buttons["resizePreview"].press(forDuration: 0.16)
        XCTAssertTrue(app.buttons["closePreview"].waitForExistence(timeout: 3))
        let next = app.buttons["expandedNextPage"]
        let before = next.label
        next.press(forDuration: 0.16)
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", before), object: next)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        capture("Expanded")
        app.buttons["closePreview"].press(forDuration: 0.16)
        XCTAssertTrue(app.buttons["closePreview"].waitForNonExistence(timeout: 5))
        moreMenu("Turn off all tweaks")
        app.buttons["Turn off all"].press(forDuration: 0.16)
        status("Unapplied")
        tapApply()
        status("Applied · 0 active")
    }

    func testRejectedChangeAndRetry() {
        app.buttons["host"].press(forDuration: 0.16)
        toggle("reject")
        app.buttons["Done"].press(forDuration: 0.16)
        XCTAssertTrue(app.switches["reject"].waitForNonExistence(timeout: 5))
        toggle("enable.lara.snow")
        status("Unapplied")
        tapApply()
        XCTAssertTrue(app.alerts["Change failed"].waitForExistence(timeout: 4))
        app.alerts.buttons["OK"].press(forDuration: 0.16)
        // Draft stays intact after failed Apply so user can retry.
        XCTAssertEqual(app.switches["enable.lara.snow"].firstMatch.value as? String, "1")
        status("Unapplied")
        tapApply()
        status("Applied · 1 active")
    }

    func testCreateApplyAndRemove() {
        addMenu("Create tweak")
        let field = app.textFields["recipeName"]
        field.press(forDuration: 0.16)
        field.typeText("Circles")
        app.buttons["Create"].press(forDuration: 0.16)
        let custom = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH 'enable.local.'")).firstMatch
        XCTAssertTrue(custom.waitForExistence(timeout: 5))
        status("Unapplied")
        custom.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).press(forDuration: 0.16)
        status("Unapplied")
        tapApply()
        status("Applied · 1 active")
        app.buttons["Remove"].press(forDuration: 0.16)
        app.buttons["Remove tweak"].press(forDuration: 0.16)
        status("Unapplied")
        XCTAssertFalse(custom.exists)
        tapApply()
        status("Applied · 0 active")
    }

    func testSnowBoard() {
        app.buttons["SnowBoard"].press(forDuration: 0.16)
        toggle("hideLabels")
        status("Unapplied")
        tapApply()
        status("Applied")
        capture("SnowBoard")
        app.buttons["browseIcons"].press(forDuration: 0.16)
        XCTAssertTrue(app.staticTexts["com.apple.AppStore"].waitForExistence(timeout: 4))
        app.buttons["Done"].press(forDuration: 0.16)
        app.terminate()
        app.launch()
        status("Not applied")
        app.buttons["SnowBoard"].press(forDuration: 0.16)
        let hidden = app.switches["hideLabels"].firstMatch
        XCTAssertTrue(hidden.waitForExistence(timeout: 3))
        XCTAssertEqual(hidden.value as? String, "1")
    }
}
