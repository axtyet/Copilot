#if canImport(UIKit)
import CryptoKit
import Foundation
import ImageIO
import UIKit

/// Display bitmaps have a separate, bounded lifetime from the original image files.
/// Metadata, hashing and ImageIO work share the same small queue; scrolling cannot
/// start an unbounded collection of detached image decodes.
final class DisplayImageDecoder: @unchecked Sendable {
    static let shared = DisplayImageDecoder()

    enum Sizing: String, Sendable { case fit, fill }

    private let queue: OperationQueue
    private let images = NSCache<NSString, UIImage>()
    private let requests = SharedAsyncRequestStore<UIImage?>()

    init(maximumConcurrentOperations: Int = 2, totalCostLimit: Int = 32 * 1024 * 1024) {
        queue = OperationQueue()
        queue.name = "mtsk.image.display-decode"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = max(1, maximumConcurrentOperations)
        images.countLimit = 256
        images.totalCostLimit = totalCostLimit
    }

    func image(
        contentsOfFile path: String,
        identity: String,
        size: CGSize,
        scale: CGFloat,
        sizing: Sizing = .fill,
        rejectsPlaceholder: Bool = false
    ) async -> UIImage? {
        do {
            let revision = try await perform {
                let attributes = try? FileManager.default.attributesOfItem(atPath: path)
                let modifiedAt = (attributes?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
                return [path, String(modifiedAt),
                        String(describing: attributes?[.size]), String(describing: attributes?[.systemFileNumber])]
                    .joined(separator: "|")
            }
            return try await image(
                key: identity + "|" + revision,
                size: size,
                scale: scale,
                sizing: sizing,
                rejectsPlaceholder: rejectsPlaceholder
            ) {
                CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                          [kCGImageSourceShouldCache: false] as CFDictionary)
            }
        } catch { return nil }
    }

    func image(
        data: Data,
        identity: String,
        size: CGSize,
        scale: CGFloat,
        sizing: Sizing = .fill,
        rejectsPlaceholder: Bool = false
    ) async -> UIImage? {
        do {
            // Include the bytes: a changed source decoder or a replaced publication
            // must never receive a bitmap left over from the previous contents.
            let digest = try await perform { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
            return try await image(
                key: identity + "|" + digest,
                size: size,
                scale: scale,
                sizing: sizing,
                rejectsPlaceholder: rejectsPlaceholder
            ) {
                CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
            }
        } catch { return nil }
    }

    func clearMemoryCache() {
        images.removeAllObjects()
    }

    private func image(
        key: String,
        size: CGSize,
        scale: CGFloat,
        sizing: Sizing,
        rejectsPlaceholder: Bool,
        source: @escaping () -> CGImageSource?
    ) async throws -> UIImage? {
        let scale = scale.isFinite && scale > 0 ? scale : 1
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        let pixels = CGSize(width: ceil(size.width * scale), height: ceil(size.height * scale))
        let cacheKey = "\(key)|\(pixels.width)x\(pixels.height)|\(scale)|\(sizing.rawValue)|\(rejectsPlaceholder ? "1" : "0")"
        try Task.checkCancellation()
        if let cached = images.object(forKey: cacheKey as NSString) { return cached }
        return try await requests.value(for: cacheKey) { [self] in
            let image: UIImage? = try await perform { () -> UIImage? in
                if let cached = self.images.object(forKey: cacheKey as NSString) { return cached }
                guard let source = source(),
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
                      let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else { return nil as UIImage? }
                var natural = CGSize(width: width.doubleValue, height: height.doubleValue)
                let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
                if (5...8).contains(orientation) { natural = CGSize(width: natural.height, height: natural.width) }
                guard natural.width > 0, natural.height > 0 else { return nil }
                let widthRatio = pixels.width / natural.width, heightRatio = pixels.height / natural.height
                let ratio = min(1, sizing == .fill ? max(widthRatio, heightRatio) : min(widthRatio, heightRatio))
                let maximum = max(1, ceil(max(natural.width, natural.height) * ratio))
                guard let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: maximum
                ] as CFDictionary) else { return nil }
                let decoded = UIImage(cgImage: bitmap, scale: scale, orientation: .up)
                if rejectsPlaceholder, CoverPlaceholderDetector.isPlaceholder(decoded) {
                    return nil
                }
                return decoded
            }
            try Task.checkCancellation()
            if let image, let bitmap = image.cgImage {
                images.setObject(image, forKey: cacheKey as NSString, cost: bitmap.bytesPerRow * bitmap.height)
            }
            return image
        }
    }

    private func perform<Value>(_ body: @escaping () -> Value) async throws -> Value {
        let work = DisplayImageWork(body: body)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let result: Result<Value, Error> = await withCheckedContinuation { continuation in
                work.completionBlock = { [weak work] in
                    continuation.resume(returning: work?.result ?? .failure(CancellationError()))
                }
                queue.addOperation(work)
            }
            try Task.checkCancellation()
            return try result.get()
        } onCancel: { work.cancel() }
    }
}

private final class DisplayImageWork<Value>: Operation, @unchecked Sendable {
    private let body: () -> Value
    private(set) var result: Result<Value, Error>?
    init(body: @escaping () -> Value) { self.body = body }
    override func main() {
        guard !isCancelled else { return }
        result = .success(autoreleasepool(invoking: body))
    }
}
#endif
