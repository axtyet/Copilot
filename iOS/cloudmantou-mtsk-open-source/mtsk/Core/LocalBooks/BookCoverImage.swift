import Foundation
import ImageIO
import UniformTypeIdentifiers

enum BookCoverImage {
    /// Decode a bounded thumbnail instead of keeping the original camera image in memory.
    static func prepare(_ data: Data) throws -> Data {
        guard data.count <= 20 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1200,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else {
            throw LocalBookImportError.invalid("无法读取封面图片，请选择 20 MB 以内的图片。")
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw LocalBookImportError.invalid("无法保存封面图片。")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw LocalBookImportError.invalid("无法保存封面图片。") }
        return output as Data
    }
}

enum BookCustomCoverFiles {
    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CustomBookCovers", isDirectory: true)
    }

    static func remoteAddress(_ value: String?) -> String? {
        guard let address = trimmedNonEmptyString(value) else { return nil }
        let lower = address.lowercased()
        return lower.hasPrefix("https://") || lower.hasPrefix("http://") ? address : nil
    }

    static func url(for name: String, in root: URL = Self.root) -> URL? {
        guard name == (name as NSString).lastPathComponent, name.hasSuffix(".jpg") else { return nil }
        return root.appendingPathComponent(name)
    }
}
