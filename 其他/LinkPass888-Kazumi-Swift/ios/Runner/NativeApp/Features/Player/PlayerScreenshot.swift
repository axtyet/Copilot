//
//  PlayerScreenshot.swift
//  Kazumi
//
//  播放页截图（LP 3660 / Colo 3667）：抓当前帧、存相册、闪一下。
//
//  只做 iOS 这条路：点一下存一张。main 里那套「候选列表 + 多选 + 一次存一批」
//  只有桌面面板会调用，iOS 上走不到，不照它做（Colo 3667）。
//

import ImageIO
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum PlayerScreenshot {
    /// 存进系统相册。成功返回 nil，失败返回给用户看的那句话。
    ///
    /// **必须是 nonisolated**：PhotoKit 是在它自己的队列
    /// （`com.apple.PHPhotoLibrary.transaction.high`）上回调这两个闭包的。外层只要标着
    /// `@MainActor`，闭包就被染成主线程隔离，进去就撞主线程断言、直接 trap——
    /// 真机上按一次截图就崩一次，连提示都来不及出（LP 4664 / 4688，栈就在这里）。
    /// 所以整段都写在 nonisolated 的地方，不靠「continuation 的闭包自动 nonisolated」。
    nonisolated static func save(pngAt fileURL: URL, keywords: [String] = []) async -> String? {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            return String(localized: "截图保存失败：没有相册写入权限")
        }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return String(localized: "截图保存失败：截图文件不见了（\(String(describing: fileURL.lastPathComponent))）")
        }
        do {
            let assetURL: URL
            if keywords.isEmpty {
                assetURL = fileURL
            } else {
                assetURL = try fileByWritingKeywords(keywords, toPNGAt: fileURL)
            }
            defer {
                if assetURL != fileURL { try? FileManager.default.removeItem(at: assetURL) }
            }
            // 不写 `isolation:`：这条闭包不能被绑到任何 actor 上，走的是
            // Swift 6.2 起默认的 nonisolated(nonsending) 重载。
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                PHPhotoLibrary.shared().performChanges(
                    {
                        // 从文件 URL 建，不把整张 PNG 读进内存（LP 4695 第 6 条）。
                        PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: assetURL)
                    },
                    completionHandler: { _, error in
                        if let error { cont.resume(throwing: error) } else { cont.resume() }
                    }
                )
            }
            return nil
        } catch {
            return String(localized: "截图保存失败：\(String(describing: error.localizedDescription))")
        }
    }

    /// 把标准 IPTC Keywords 写进一份临时 PNG；PhotoKit 从这份文件创建相册资源。
    nonisolated static func fileByWritingKeywords(_ keywords: [String], toPNGAt sourceURL: URL) throws -> URL {
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let type = CGImageSourceGetType(source) ?? (UTType.png.identifier as CFString)
        let destinationURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kazumi-shot-\(UUID().uuidString).png")
        guard let destination = CGImageDestinationCreateWithURL(destinationURL as CFURL, type, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }

        var properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
        let iptcKey = kCGImagePropertyIPTCDictionary as String
        let keywordsKey = kCGImagePropertyIPTCKeywords as String
        var iptc = properties[iptcKey] as? [String: Any] ?? [:]
        iptc[keywordsKey] = keywords
        properties[iptcKey] = iptc
        CGImageDestinationAddImageFromSource(destination, source, 0, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: destinationURL)
            throw CocoaError(.fileWriteUnknown)
        }
        return destinationURL
    }

    /// 从内存里的 PNG 存（详情页封面那条路）。先落临时文件，再走上面那条。
    ///
    /// 文件名带时间戳，跟截图那条区分开。
    nonisolated static func save(png data: Data) async -> String? {
        let name = "\(Int(Date().timeIntervalSince1970 * 1000)).png"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try data.write(to: url)
        } catch {
            return String(localized: "保存失败：临时文件写不出去")
        }
        defer { try? FileManager.default.removeItem(at: url) }
        return await save(pngAt: url)
    }
}

/// 截图时闪的那一下：整幅画面先闪一下白（照系统截屏手感，
/// 快速淡入淡出，LP 2026-12-12 定案，此前只有取景框且一直
/// 没真正生效过），四角取景框从外往里收、同时淡入淡出
/// （Colo 3667 的数），底下垫一层黑脉冲。
struct ScreenshotFlashView: View, Animatable {
    /// 从 0 到 1 走一遍的进度。
    var progress: CGFloat

    /// 必须把 progress 交给 SwiftUI 插值：普通存储属性在
    /// withAnimation 里只会拿到终值 1，body 以 progress = 1
    /// 重画一次，而各不透明度函数在 1 处全是 0，中间帧根本
    /// 不存在——闪光代码在、动作也调了，就是永远画不出来
    /// （LP 2026-12-12 两轮真机反馈的真因，常驻层与归零
    /// 下一拍都救不了这一层）。
    ///
    /// 必须标 nonisolated：`View` 一致性把这个类型染成主
    /// actor 隔离，而 `Animatable.animatableData` 是
    /// nonisolated 要求，主 actor 隔离的见证满足不了它，
    /// Swift 6 直接报 ConformanceIsolation（CI 三 job 全挂
    /// 在这一行）。progress 只是一颗 CGFloat 值类型，
    /// nonisolated 读写不碰任何隔离状态，逐帧插值照常；
    /// body 仍按 View 要求在主 actor 上跑。
    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            // 框从「左右各 5.5%、上下各 7.5%」收到「8% / 10.5%」（0–68% easeOutCubic）。
            let eased = easeOutCubic(min(progress / 0.68, 1))
            let insetX = size.width * (0.055 + (0.08 - 0.055) * eased)
            let insetY = size.height * (0.075 + (0.105 - 0.075) * eased)
            // 线宽 1.4 → 2.2，角长 = 框短边 × 0.12（夹在 22–54 之间）。
            let lineWidth = 1.4 + (2.2 - 1.4) * eased
            let frameWidth = max(0, size.width - insetX * 2)
            let frameHeight = max(0, size.height - insetY * 2)
            let corner = min(max(min(frameWidth, frameHeight) * 0.12, 22), 54)
            // 0–14% 淡入，58–100% 淡出，白 90%。
            let opacity = flashOpacity(progress)
            // 黑底脉冲：18% 到峰值 12%，62% 前散尽。
            let pulse = pulseOpacity(progress)
            // 白闪：整段 0.55 秒里前 8%（约 44ms）冲到 90% 白，
            // 45%（约 250ms）前散尽，跟系统截屏那一下同手感；
            // 取景框在白闪散后还收一会儿，不抢这一闪。
            let whiteFlash = whiteFlashOpacity(progress)

            ZStack {
                Color.white.opacity(whiteFlash)
                Color.black.opacity(pulse)
                CornersShape(cornerLength: corner)
                    .stroke(
                        Color.white.opacity(0.9 * opacity),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                    )
                    .frame(width: frameWidth, height: frameHeight)
                    .position(x: size.width / 2, y: size.height / 2)
            }
            .frame(width: size.width, height: size.height)
            .allowsHitTesting(false)
        }
    }

    private func easeOutCubic(_ t: CGFloat) -> CGFloat {
        let clamped = min(max(t, 0), 1)
        return 1 - pow(1 - clamped, 3)
    }

    private func flashOpacity(_ t: CGFloat) -> CGFloat {
        if t <= 0.14 { return min(max(t / 0.14, 0), 1) }
        if t < 0.58 { return 1 }
        return max(0, 1 - (t - 0.58) / 0.42)
    }

    private func whiteFlashOpacity(_ t: CGFloat) -> CGFloat {
        guard t > 0, t < 0.45 else { return 0 }
        if t <= 0.08 { return 0.9 * (t / 0.08) }
        return 0.9 * max(0, 1 - (t - 0.08) / 0.37)
    }

    private func pulseOpacity(_ t: CGFloat) -> CGFloat {
        guard t > 0, t < 0.62 else { return 0 }
        if t <= 0.18 { return 0.12 * (t / 0.18) }
        return 0.12 * max(0, 1 - (t - 0.18) / 0.44)
    }
}

/// 只画四个角的取景框（不是整框）。
struct CornersShape: Shape {
    var cornerLength: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let length = min(cornerLength, min(rect.width, rect.height) / 2)
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: rect.minX, y: rect.minY), 1, 1),
            (CGPoint(x: rect.maxX, y: rect.minY), -1, 1),
            (CGPoint(x: rect.minX, y: rect.maxY), 1, -1),
            (CGPoint(x: rect.maxX, y: rect.maxY), -1, -1),
        ]
        for (point, dx, dy) in corners {
            path.move(to: CGPoint(x: point.x + length * dx, y: point.y))
            path.addLine(to: point)
            path.addLine(to: CGPoint(x: point.x, y: point.y + length * dy))
        }
        return path
    }
}
