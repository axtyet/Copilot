//
//  ReaderPageBitmapCache.swift
//  mtsk
//
//  Created by Codex on 2026/5/5.
//

import Foundation

#if canImport(UIKit)
import UIKit

final class ReaderPageBitmapCache {
    static let shared = ReaderPageBitmapCache()

    private let cache = NSCache<NSString, ReaderPageBitmapCacheEntry>()
    private let lock = NSLock()
    private var inFlight: Set<String> = []

    init(
        countLimit: Int = 24,
        totalCostLimit: Int = ReaderPageBitmapCache.defaultTotalCostLimit()
    ) {
        cache.countLimit = max(countLimit, 1)
        cache.totalCostLimit = max(totalCostLimit, 1024 * 1024)
    }

    private static func defaultTotalCostLimit() -> Int {
        let totalMemory = ProcessInfo.processInfo.physicalMemory
        return totalMemory > 4 * 1024 * 1024 * 1024
            ? 96 * 1024 * 1024
            : 64 * 1024 * 1024
    }

    func image(for signature: String) -> CGImage? {
        cache.object(forKey: signature as NSString)?.image
    }

    func store(_ image: CGImage, for signature: String) {
        let cost = max(image.bytesPerRow * image.height, 1)
        cache.setObject(ReaderPageBitmapCacheEntry(image: image), forKey: signature as NSString, cost: cost)
    }

    func prefetch(
        configurations: [ReaderPageTextRenderConfiguration],
        size: CGSize,
        scale: CGFloat
    ) {
        guard size.width > 1, size.height > 1 else { return }
        for configuration in configurations {
            guard !configuration.text.isEmpty else { continue }
            let signature = configuration.cacheSignature(size: size, scale: scale)
            guard image(for: signature) == nil else { continue }
            guard markInFlight(signature) else { continue }

            DispatchQueue.global(qos: .utility).async { [weak self] in
                defer { self?.unmarkInFlight(signature) }
                self?.renderAndStore(
                    configuration: configuration,
                    size: size,
                    scale: scale,
                    signature: signature
                )
            }
        }
    }

    func preheat(
        configurations: [ReaderPageTextRenderConfiguration],
        size: CGSize,
        scale: CGFloat
    ) {
        guard size.width > 1, size.height > 1 else { return }
        for configuration in configurations {
            guard !configuration.text.isEmpty else { continue }
            let signature = configuration.cacheSignature(size: size, scale: scale)
            guard image(for: signature) == nil else { continue }
            guard markInFlight(signature) else { continue }
            defer { unmarkInFlight(signature) }
            renderAndStore(
                configuration: configuration,
                size: size,
                scale: scale,
                signature: signature
            )
        }
    }

    func removeAll() {
        cache.removeAllObjects()
        lock.lock()
        inFlight.removeAll()
        lock.unlock()
    }

    private func renderAndStore(
        configuration: ReaderPageTextRenderConfiguration,
        size: CGSize,
        scale: CGFloat,
        signature: String
    ) {
        guard let image = ReaderPageTextBitmapRenderer.render(
            configuration: configuration,
            size: size,
            scale: scale
        ) else {
            return
        }
        store(image, for: signature)
    }

    private func markInFlight(_ signature: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !inFlight.contains(signature) else { return false }
        inFlight.insert(signature)
        return true
    }

    private func unmarkInFlight(_ signature: String) {
        lock.lock()
        inFlight.remove(signature)
        lock.unlock()
    }
}

private final class ReaderPageBitmapCacheEntry: NSObject {
    let image: CGImage

    init(image: CGImage) {
        self.image = image
    }
}

enum ReaderPageTextBitmapRenderer {
    static func render(
        configuration: ReaderPageTextRenderConfiguration,
        size: CGSize,
        scale: CGFloat
    ) -> CGImage? {
        guard size.readerIsRenderable(scale: scale),
              configuration.readerHasRenderableMetrics else {
            return nil
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = configuration.backgroundColor.cgColor.alphaComponent >= 0.999
        let bounds = CGRect(origin: .zero, size: size)
        let attributedText = ReaderAttributedTextFormatter.makeDisplayAttributedString(
            text: configuration.text,
            attributedText: configuration.attributedText,
            pageRange: configuration.pageRange,
            fontName: configuration.fontName,
            fontSize: configuration.fontSize,
            lineSpacing: configuration.lineSpacing,
            alignment: configuration.alignment,
            typography: configuration.typography,
            textColor: configuration.textColor,
            cacheKey: configuration.signature
        )

        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { rendererContext in
            let context = rendererContext.cgContext
            context.setFillColor(configuration.backgroundColor.cgColor)
            context.fill(bounds)
            guard attributedText.length > 0 else { return }

            context.saveGState()
            context.textMatrix = .identity
            ReaderDTCoreTextLayout.draw(attributedText, in: bounds, context: context)
            context.restoreGState()
        }.cgImage
    }
}

private extension CGSize {
    func readerIsRenderable(scale: CGFloat) -> Bool {
        guard width.isFinite,
              height.isFinite,
              scale.isFinite,
              width > 1,
              height > 1,
              scale > 0 else {
            return false
        }
        let pixelWidth = width * scale
        let pixelHeight = height * scale
        return pixelWidth.isFinite && pixelHeight.isFinite && pixelWidth > 1 && pixelHeight > 1
    }
}

private extension CGColor {
    var alphaComponent: CGFloat {
        alpha
    }
}
#endif
