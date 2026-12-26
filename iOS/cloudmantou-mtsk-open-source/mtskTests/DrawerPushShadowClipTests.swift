import CoreGraphics
import SwiftUI
import XCTest
@testable import mtsk

final class DrawerPushShadowClipTests: XCTestCase {
    func testShadowClipKeepsPageAndCutsDrawerSide() {
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 844)
        let path = DrawerLeadingEdgeShadowClip().path(in: bounds).cgPath

        // 页面左缘及右侧全部保留：圆角缺口与底边外侧的浮起阴影仍可见。
        XCTAssertTrue(path.contains(CGPoint(x: 0.5, y: 10)))
        XCTAssertTrue(path.contains(CGPoint(x: 20, y: 5)))
        XCTAssertTrue(path.contains(CGPoint(x: 200, y: 844 + 20)))
        XCTAssertTrue(path.contains(CGPoint(x: 390 + 20, y: 400)))

        // 投到抽屉一侧（页面左缘之外）的阴影全部裁掉，玻璃抽屉不会再透出黑线。
        XCTAssertFalse(path.contains(CGPoint(x: -0.5, y: 400)))
        XCTAssertFalse(path.contains(CGPoint(x: -20, y: 10)))
        XCTAssertEqual(path.boundingBox.minX, 0, accuracy: 0.001)
    }
}
