import CoreGraphics
import XCTest
@testable import mtsk

final class BookshelfCoverGridLayoutTests: XCTestCase {
    func testClassicBookshelfCoverGridLayoutHasUniformSizesAndBalancedMargins() {
        for viewportWidth: CGFloat in [375, 393, 430] {
            let layout = BookshelfCoverGridLayout.resolve(
                viewportWidth: viewportWidth,
                appearance: .classic,
                isAccessibilitySize: false
            )
            XCTAssertEqual(layout.columnCount, 3)
            XCTAssertEqual(layout.preset.width, layout.itemWidth)
            XCTAssertEqual(layout.preset.height, layout.itemHeight)
            XCTAssertEqual(layout.cornerRadius, AppBookCoverPreset.shelfGrid.cornerRadius)

            // Total occupied width fills the available container cleanly (at most rounding remainder).
            let occupied = layout.horizontalInset * 2
                + CGFloat(layout.columnCount) * layout.itemWidth
                + CGFloat(layout.columnCount - 1) * layout.columnSpacing
            XCTAssertLessThanOrEqual(occupied, viewportWidth)
            XCTAssertLessThan(viewportWidth - occupied, CGFloat(layout.columnCount))

            // Preserves classic 96:134 cover aspect ratio uniformly across all columns.
            let ratio = layout.itemHeight / layout.itemWidth
            XCTAssertEqual(ratio, 134.0 / 96.0, accuracy: 0.03)
        }

        // Accessibility text sizes drop to 2 columns to prevent cramped covers.
        let accessibleLayout = BookshelfCoverGridLayout.resolve(
            viewportWidth: 393,
            appearance: .classic,
            isAccessibilitySize: true
        )
        XCTAssertEqual(accessibleLayout.columnCount, 2)

        // Wide screens expand columns automatically.
        let ipadLayout = BookshelfCoverGridLayout.resolve(
            viewportWidth: 820,
            appearance: .classic,
            isAccessibilitySize: false
        )
        XCTAssertGreaterThanOrEqual(ipadLayout.columnCount, 6)
    }
}
