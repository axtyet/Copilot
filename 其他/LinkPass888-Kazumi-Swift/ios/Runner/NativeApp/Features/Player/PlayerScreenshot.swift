import ImageIO
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum PlayerScreenshot {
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
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                PHPhotoLibrary.shared().performChanges(
                    {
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

struct ScreenshotFlashView: View, Animatable {
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let eased = easeOutCubic(min(progress / 0.68, 1))
            let insetX = size.width * (0.055 + (0.08 - 0.055) * eased)
            let insetY = size.height * (0.075 + (0.105 - 0.075) * eased)
            let lineWidth = 1.4 + (2.2 - 1.4) * eased
            let frameWidth = max(0, size.width - insetX * 2)
            let frameHeight = max(0, size.height - insetY * 2)
            let corner = min(max(min(frameWidth, frameHeight) * 0.12, 22), 54)
            let opacity = flashOpacity(progress)
            let pulse = pulseOpacity(progress)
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
