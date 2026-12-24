import XCTest
@testable import mtsk

final class AppTopBarCenterInsetsTests: XCTestCase {
    func testBalancedHeaderKeepsTrueSymmetricCentering() {
        let insets = AppTopBarCenterInsets.resolve(
            barWidth: 365,
            leadingWidth: 58,
            trailingWidth: 52,
            gap: 12
        )
        XCTAssertEqual(insets.leading, 70)
        XCTAssertEqual(insets.trailing, 70)
        XCTAssertEqual(365 - insets.leading - insets.trailing, 225)
    }

    func testAsymmetricWideTrailingFallsBackToSafePerSideInsetsInsteadOfSqueezingCenter() {
        let insets = AppTopBarCenterInsets.resolve(
            barWidth: 365,
            leadingWidth: 58,
            trailingWidth: 140,
            gap: 12
        )
        XCTAssertEqual(insets.leading, 70)
        XCTAssertEqual(insets.trailing, 152)
        // Gives 143pt instead of crushing down to 61pt with symmetric padding
        XCTAssertEqual(365 - insets.leading - insets.trailing, 143)
    }

    func testWideBarWithAsymmetricSidesStillCentersSymmetricallyWhenRoomIsSufficient() {
        let insets = AppTopBarCenterInsets.resolve(
            barWidth: 700,
            leadingWidth: 58,
            trailingWidth: 140,
            gap: 12
        )
        XCTAssertEqual(insets.leading, 152)
        XCTAssertEqual(insets.trailing, 152)
    }
}
