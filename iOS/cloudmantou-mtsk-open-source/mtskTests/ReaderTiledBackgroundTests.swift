import UIKit
import XCTest
@testable import mtsk

@MainActor
final class ReaderTiledBackgroundTests: XCTestCase {
    private struct Pixel: Equatable {
        let r: UInt8
        let g: UInt8
        let b: UInt8
        let a: UInt8
    }

    /// 构造 8x6 pt 图块：左半纯红、右上纯蓝、右下透明（用于校验不透明底色填充）。
    private func makeTileImage(scale: CGFloat = 1) -> UIImage {
        let size = CGSize(width: 8, height: 6)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 6))
            UIColor.blue.setFill()
            context.fill(CGRect(x: 4, y: 0, width: 4, height: 3))
            // x: 4..<8, y: 3..<6 保持完全透明
        }
    }

    private func decodeRGBA(_ cgImage: CGImage) throws -> (width: Int, height: Int, bytes: [UInt8]) {
        let width = cgImage.width
        let height = cgImage.height
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw NSError(domain: "ReaderTiledBackgroundTests", code: 1)
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (width, height, bytes)
    }

    private func pixel(in buffer: (width: Int, height: Int, bytes: [UInt8]), x: Int, y: Int) -> Pixel {
        let offset = (y * buffer.width + x) * 4
        return Pixel(
            r: buffer.bytes[offset],
            g: buffer.bytes[offset + 1],
            b: buffer.bytes[offset + 2],
            a: buffer.bytes[offset + 3]
        )
    }

    private func assertColor(
        _ actual: Pixel,
        matchesRed r: UInt8,
        green g: UInt8,
        blue b: UInt8,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(actual.a, 255, "Rendered tile bitmap must be opaque", file: file, line: line)
        XCTAssertLessThanOrEqual(abs(Int(actual.r) - Int(r)), 4, "r mismatch: \(actual)", file: file, line: line)
        XCTAssertLessThanOrEqual(abs(Int(actual.g) - Int(g)), 4, "g mismatch: \(actual)", file: file, line: line)
        XCTAssertLessThanOrEqual(abs(Int(actual.b) - Int(b)), 4, "b mismatch: \(actual)", file: file, line: line)
    }

    func testInvalidSizesReturnNil() {
        let tile = makeTileImage()
        XCTAssertNil(ReaderAppearanceLibrary.makeTiledBackgroundImage(tile: tile, size: .zero, scale: 2, baseColor: .green))
        XCTAssertNil(ReaderAppearanceLibrary.makeTiledBackgroundImage(tile: tile, size: CGSize(width: -10, height: 10), scale: 2, baseColor: .green))
        XCTAssertNil(ReaderAppearanceLibrary.makeTiledBackgroundImage(tile: tile, size: CGSize(width: 10, height: CGFloat.nan), scale: 2, baseColor: .green))
        XCTAssertNil(ReaderAppearanceLibrary.makeTiledBackgroundImage(tile: UIImage(), size: CGSize(width: 20, height: 15), scale: 2, baseColor: .green))
    }

    func testNonDivisibleTilingAt2xAnd3xPreservesBoundariesOpaqueBaseAndPartialLastTile() throws {
        let targetSize = CGSize(width: 20, height: 15) // 2.5 x 2.5 tiles

        for scale in [CGFloat(2), CGFloat(3)] {
            let tile = makeTileImage(scale: scale)
            let rendered = try XCTUnwrap(
                ReaderAppearanceLibrary.makeTiledBackgroundImage(
                    tile: tile,
                    size: targetSize,
                    scale: scale,
                    baseColor: .green
                )
            )
            XCTAssertEqual(rendered.scale, scale)
            let cgImage = try XCTUnwrap(rendered.cgImage)
            let expectedW = Int(targetSize.width * scale)
            let expectedH = Int(targetSize.height * scale)
            XCTAssertEqual(cgImage.width, expectedW)
            XCTAssertEqual(cgImage.height, expectedH)

            let buffer = try decodeRGBA(cgImage)
            let s = Int(scale)

            // 左上角 (0,0) -> 第一块左侧红色
            assertColor(pixel(in: buffer, x: 0, y: 0), matchesRed: 255, green: 0, blue: 0)
            // 第一块右上 (6,1) -> 蓝色
            assertColor(pixel(in: buffer, x: 6 * s, y: 1 * s), matchesRed: 0, green: 0, blue: 255)
            // 第一块右下透明区 (6,4) -> 必须由不透明绿色底色填充
            assertColor(pixel(in: buffer, x: 6 * s, y: 4 * s), matchesRed: 0, green: 255, blue: 0)
            // X 方向块边界：x=7 仍属第一块右下透明区(绿)，x=8 进入第二块左侧(红)
            assertColor(pixel(in: buffer, x: 8 * s - 1, y: 4 * s), matchesRed: 0, green: 255, blue: 0)
            assertColor(pixel(in: buffer, x: 8 * s, y: 4 * s), matchesRed: 255, green: 0, blue: 0)
            // Y 方向块边界：y=5 仍属第一行右下透明区(绿)，y=6 进入第二行右上(蓝)
            assertColor(pixel(in: buffer, x: 6 * s, y: 6 * s - 1), matchesRed: 0, green: 255, blue: 0)
            assertColor(pixel(in: buffer, x: 6 * s, y: 6 * s), matchesRed: 0, green: 0, blue: 255)
            // 末块被裁边：第三列 x=16..<20 仅覆盖图块左半红色；右下角 (19,14) 仍为红色
            assertColor(pixel(in: buffer, x: expectedW - 1, y: 0), matchesRed: 255, green: 0, blue: 0)
            assertColor(pixel(in: buffer, x: expectedW - 1, y: expectedH - 1), matchesRed: 255, green: 0, blue: 0)
            // 左下角 (0,14) -> 第三行左侧红色
            assertColor(pixel(in: buffer, x: 0, y: expectedH - 1), matchesRed: 255, green: 0, blue: 0)
        }
    }
}
