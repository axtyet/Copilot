import UIKit
import XCTest
@testable import mtsk

/// 浮在页面上的文字挑色：按纸页实际明暗在暗字与亮字里选对比度更高的一侧。
final class ComicImageToneTests: XCTestCase {
    func testLightPaperUsesDarkText() {
        XCTAssertEqual(ComicImageTone.bandIsDark(of: solid(gray: 1), verticalFraction: 1), false)
        XCTAssertEqual(ComicImageTone.bandIsDark(of: solid(gray: 0.95), verticalFraction: 0.5), false)
    }

    func testDarkPaperUsesLightText() {
        XCTAssertEqual(ComicImageTone.bandIsDark(of: solid(gray: 0), verticalFraction: 0), true)
        XCTAssertEqual(ComicImageTone.bandIsDark(of: solid(gray: 0.22), verticalFraction: 0.7), true)
    }

    func testCrossoverSitsWhereBlackAndWhiteContrastMatch() {
        // 相对亮度 0.179 是黑白文字对比度相等的分界（sRGB 约 #767676）。
        XCTAssertEqual(ComicImageTone.bandIsDark(of: solid(gray: 0.4), verticalFraction: 0.5), true)
        XCTAssertEqual(ComicImageTone.bandIsDark(of: solid(gray: 0.5), verticalFraction: 0.5), false)
    }

    func testBandFollowsVerticalFraction() {
        let split = twoTone()
        XCTAssertEqual(ComicImageTone.bandIsDark(of: split, verticalFraction: 0), false)
        XCTAssertEqual(ComicImageTone.bandIsDark(of: split, verticalFraction: 1), true)
    }

    func testBackgroundColorFallback() {
        XCTAssertEqual(ComicImageTone.isDark(color: .white), false)
        XCTAssertEqual(ComicImageTone.isDark(color: UIColor(white: 0.22, alpha: 1)), true)
    }

    private func solid(gray: CGFloat, size: CGSize = CGSize(width: 60, height: 200)) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { context in
            UIColor(white: gray, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    /// 上白下黑：横带明暗要跟着纵向位置走。
    private func twoTone() -> UIImage {
        let size = CGSize(width: 60, height: 200)
        return UIGraphicsImageRenderer(size: size).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height / 2))
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: size.height / 2, width: size.width, height: size.height / 2))
        }
    }
}
