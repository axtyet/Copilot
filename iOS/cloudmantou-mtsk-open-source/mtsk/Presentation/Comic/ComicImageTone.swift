//
//  ComicImageTone.swift
//  mtsk
//
//  浮在漫画页面上的文字（底栏缓存状态行等）挑可读色：
//  取图片实际纸页的亮度，浅色页用暗字、深色页用亮字。
//  页面没铺到那一带（留白、章节边界）时由调用方退回漫画底色判断。
//

import UIKit

enum ComicImageTone {
    /// 黑字与白字对比度相等的分界：WCAG 相对亮度 √1.05 · 0.05 − 0.05 ≈ 0.179。
    /// 比它亮用暗字、比它暗用亮字，两侧对比度都不低于 4.5:1。
    static let crossoverLuminance: CGFloat = 0.1791

    /// 采样横带的高度（占图片高度的比例）：一条窄带足以代表那一行的纸色。
    private static let bandHeightFraction: CGFloat = 0.03
    /// 低于这个不透明度的像素不算数：透明 PNG 的空白不该被当成黑纸。
    private static let minimumAlpha: CGFloat = 0.5

    /// 颜色本身是否偏暗（只有底色可判断时用）。
    static func isDark(color: UIColor) -> Bool {
        relativeLuminance(of: color) < crossoverLuminance
    }

    /// 图片第 `fraction` 条横带是否偏暗：0 = 顶边，1 = 底边。
    /// 取不到像素（CIImage 支撑、整带透明）时返回 nil，由调用方退回底色判断。
    static func bandIsDark(of image: UIImage, verticalFraction fraction: CGFloat) -> Bool? {
        guard let luminance = bandLuminance(of: image, verticalFraction: fraction) else { return nil }
        return luminance < crossoverLuminance
    }

    /// 图片某条横带的平均相对亮度。
    static func bandLuminance(of image: UIImage, verticalFraction fraction: CGFloat) -> CGFloat? {
        guard let cgImage = image.cgImage, cgImage.width > 0, cgImage.height > 0 else { return nil }
        let height = CGFloat(cgImage.height)
        let bandHeight = max(1, (height * bandHeightFraction).rounded())
        let clamped = min(max(fraction, 0), 1)
        // CGImage 坐标自顶向下，直接按比例取一条横带。
        let originY = min(max(0, (height - bandHeight) * clamped), height - bandHeight)
        guard let band = cgImage.cropping(to: CGRect(
            x: 0, y: originY, width: CGFloat(cgImage.width), height: bandHeight
        )) else { return nil }
        guard let pixel = averagePixel(of: band), pixel.alpha >= minimumAlpha else { return nil }
        return luminance(red: pixel.red, green: pixel.green, blue: pixel.blue)
    }

    private struct Pixel {
        let red: CGFloat
        let green: CGFloat
        let blue: CGFloat
        let alpha: CGFloat
    }

    /// 把整条横带压成一个像素：CoreGraphics 的降采样结果就是这一带的平均色。
    private static func averagePixel(of image: CGImage) -> Pixel? {
        var buffer = [UInt8](repeating: 0, count: 4)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: raw.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                    bytesPerRow: 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn else { return nil }
        let alpha = CGFloat(buffer[3]) / 255
        guard alpha > 0 else { return nil }
        // premultipliedLast：颜色已经乘过 alpha，还原回去再算亮度。
        return Pixel(
            red: min(CGFloat(buffer[0]) / 255 / alpha, 1),
            green: min(CGFloat(buffer[1]) / 255 / alpha, 1),
            blue: min(CGFloat(buffer[2]) / 255 / alpha, 1),
            alpha: alpha
        )
    }

    private static func relativeLuminance(of color: UIColor) -> CGFloat {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        if color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            return luminance(red: red, green: green, blue: blue)
        }
        // 动态色取不到分量：按浅色外观解析后再算（漫画底色的明暗由调用方另行给出）。
        let resolved = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        guard resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return 1 }
        return luminance(red: red, green: green, blue: blue)
    }

    private static func luminance(red: CGFloat, green: CGFloat, blue: CGFloat) -> CGFloat {
        // 走 Double 再转回来：CGFloat 的 pow 重载在部分工具链上不在作用域内。
        func linear(_ channel: CGFloat) -> CGFloat {
            let value = Double(min(max(channel, 0), 1))
            let linear = value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            return CGFloat(linear)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}
