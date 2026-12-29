import CoreGraphics
import XCTest
@testable import mtsk

final class DrawerPushShadowClipTests: XCTestCase {
    func testContentShadowRectStaysClearOfDrawerLeadingEdge() throws {
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 844)
        let rect = try XCTUnwrap(BookshelfDrawerPolicy.contentShadowRect(in: bounds))
        let path = CGPath(roundedRect: rect, cornerWidth: 30, cornerHeight: 30, transform: nil)

        // 阴影路径覆及页面右半与底边，保证推挤浮起感。
        XCTAssertTrue(path.contains(CGPoint(x: 200, y: 400)))
        XCTAssertTrue(path.contains(CGPoint(x: 389, y: 400)))
        XCTAssertEqual(rect.maxX, bounds.maxX, accuracy: 0.001)
        XCTAssertEqual(rect.maxY, bounds.maxY, accuracy: 0.001)

        // 左侧避开页面左缘与抽屉一侧（x <= 0），玻璃抽屉不会透出黑色接缝线。
        XCTAssertGreaterThan(rect.minX, 0)
        XCTAssertFalse(path.contains(CGPoint(x: -0.5, y: 400)))
        XCTAssertFalse(path.contains(CGPoint(x: 0.5, y: 400)))

        // 容器尚未布局或过窄时不生成阴影路径。
        XCTAssertNil(BookshelfDrawerPolicy.contentShadowRect(in: .zero))
        XCTAssertNil(BookshelfDrawerPolicy.contentShadowRect(in: CGRect(x: 0, y: 0, width: 20, height: 844)))
    }
}
