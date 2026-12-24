//
//  CoverPlaceholderDetector.swift
//  mtsk
//
//  识别书源网站自带的「暂无封面」位图：整张图几乎是一块纯色（低反差底 + 浅色字）。
//  真实封面缩到 24×32 灰度后标准差远高于此阈值。命中时不展示该位图，改用 App 自己的生成式封面。
//

#if canImport(UIKit)
import UIKit

enum CoverPlaceholderDetector {
    /// 灰度标准差低于该值视为占位图。
    static let standardDeviationThreshold = 10.0

    static func isPlaceholder(_ image: UIImage) -> Bool {
        guard let cgImage = image.cgImage else { return false }
        let width = 24
        let height = 32
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else {
                return false
            }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return false }

        let count = Double(pixels.count)
        let mean = pixels.reduce(0.0) { $0 + Double($1) } / count
        let variance = pixels.reduce(0.0) { $0 + pow(Double($1) - mean, 2) } / count
        return variance.squareRoot() < standardDeviationThreshold
    }
}
#endif
