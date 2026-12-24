import XCTest
@testable import mtsk

/// ReaderPanelLayoutPolicy: container-driven budgets, no device branches.
/// The safe inset is deducted exactly once; the header keeps its space and
/// only the scroll region is ever sized to a budget.
final class ReaderPanelLayoutPolicyTests: XCTestCase {
    func testShortPhoneKeepsTitleAndScrollableContent() {
        // 375x667 short portrait, no bottom inset (classic SE).
        let allocation = ReaderPanelLayoutPolicy.allocateTypography(
            containerHeight: 667,
            safeBottom: 0,
            toolbarHeight: 82
        )
        XCTAssertEqual(allocation.outerHeight, 571, accuracy: 0.001)
        XCTAssertEqual(allocation.contentHeight, 377, accuracy: 0.001)
        // Single budget: outer == chrome + content + toolbar offset.
        XCTAssertEqual(
            allocation.outerHeight,
            ReaderPanelLayoutPolicy.panelChromeReserve + allocation.contentHeight + 82,
            accuracy: 0.001
        )
    }

    func testRegularPhoneCapsAtPreferredContentHeight() {
        // Tall portrait with home-indicator inset: content caps at the ideal,
        // the panel does not stretch to fill the screen.
        let allocation = ReaderPanelLayoutPolicy.allocateTypography(
            containerHeight: 874,
            safeBottom: 34,
            toolbarHeight: 82
        )
        XCTAssertEqual(allocation.contentHeight, ReaderPanelLayoutPolicy.preferredContentHeight, accuracy: 0.001)
        XCTAssertEqual(allocation.outerHeight, 420 + 112 + 116, accuracy: 0.001)
    }

    func testZeroInsetDeductsOnce() {
        let allocation = ReaderPanelLayoutPolicy.allocateTypography(
            containerHeight: 800,
            safeBottom: 0,
            toolbarHeight: 82
        )
        XCTAssertEqual(allocation.contentHeight, 420, accuracy: 0.001)
        XCTAssertEqual(allocation.outerHeight, 420 + 112 + 82, accuracy: 0.001)
    }

    func testLandscapeShortHeightDegradesWithoutClippingChrome() {
        // 667x375 landscape: budget too small for the ideal, but header space
        // (chrome reserve) is never sacrificed — content shrinks, close stays.
        let allocation = ReaderPanelLayoutPolicy.allocateTypography(
            containerHeight: 375,
            safeBottom: 21,
            toolbarHeight: 82
        )
        XCTAssertGreaterThanOrEqual(allocation.outerHeight, ReaderPanelLayoutPolicy.panelChromeReserve)
        XCTAssertLessThanOrEqual(allocation.outerHeight, 375 - ReaderPanelLayoutPolicy.topReserveCompact)
        XCTAssertGreaterThanOrEqual(allocation.contentHeight, 0)
        XCTAssertEqual(
            allocation.outerHeight,
            ReaderPanelLayoutPolicy.panelChromeReserve + allocation.contentHeight + 82 + 21,
            accuracy: 0.001
        )
    }

    func testToolbarOffsetUsesProvidedInset() {        let withInset = ReaderPanelLayoutPolicy.allocateTypography(
            containerHeight: 900,
            safeBottom: 34,
            toolbarHeight: 82
        )
        let withoutInset = ReaderPanelLayoutPolicy.allocateTypography(
            containerHeight: 900,
            safeBottom: 0,
            toolbarHeight: 82
        )
        // Same content ideal; outer differs by exactly the inset (deducted once).
        XCTAssertEqual(withInset.contentHeight, withoutInset.contentHeight, accuracy: 0.001)
        XCTAssertEqual(withInset.outerHeight - withoutInset.outerHeight, 34, accuracy: 0.001)
    }

    func testToolbarExtensionKeepsIdealOnRegularContainer() {
        // Settings panel (ideal 322) on a regular phone keeps its size and
        // the single-budget identity outer == content + offset.
        let allocation = ReaderPanelLayoutPolicy.allocate(
            idealContentHeight: 322,
            containerHeight: 874,
            safeBottom: 34,
            toolbarHeight: 82
        )
        XCTAssertEqual(allocation.contentHeight, 322, accuracy: 0.001)
        XCTAssertEqual(allocation.outerHeight, 322 + 116, accuracy: 0.001)
    }

    func testToolbarExtensionShrinksInsteadOfClippingOnShortContainer() {
        // Theme panel (ideal 170) on a 667 SE keeps everything (no shrink
        // needed); paging (ideal 198) in compact landscape degrades to the
        // minimum instead of clipping fixed content.
        let seTheme = ReaderPanelLayoutPolicy.allocate(
            idealContentHeight: 170,
            containerHeight: 667,
            safeBottom: 0,
            toolbarHeight: 82
        )
        XCTAssertEqual(seTheme.contentHeight, 170, accuracy: 0.001)

        let landscapePaging = ReaderPanelLayoutPolicy.allocate(
            idealContentHeight: 198,
            containerHeight: 375,
            safeBottom: 21,
            toolbarHeight: 82
        )
        XCTAssertEqual(
            landscapePaging.outerHeight,
            landscapePaging.contentHeight + 82 + 21,
            accuracy: 0.001
        )
        XCTAssertGreaterThanOrEqual(
            landscapePaging.contentHeight,
            ReaderPanelLayoutPolicy.minimumContentHeight
        )
    }

    func testTypographyWrapperMatchesGenericAllocation() {
        let wrapped = ReaderPanelLayoutPolicy.allocateTypography(
            containerHeight: 700,
            safeBottom: 10,
            toolbarHeight: 82
        )
        let generic = ReaderPanelLayoutPolicy.allocate(
            idealContentHeight: ReaderPanelLayoutPolicy.preferredContentHeight,
            containerHeight: 700,
            safeBottom: 10,
            toolbarHeight: 82,
            chromeReserve: ReaderPanelLayoutPolicy.panelChromeReserve
        )
        XCTAssertEqual(wrapped, generic)
    }
}
