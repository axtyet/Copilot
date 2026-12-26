import Accelerate
import CoreGraphics
import CoreVideo
import Foundation
import Libmpv

final class PiPPixelBufferPool: @unchecked Sendable {
    static let shared = PiPPixelBufferPool()

    private let lock = NSLock()
    private var pool: CVPixelBufferPool?
    private var width = 0
    private var height = 0

    func dequeue(width: Int, height: Int) -> CVPixelBuffer? {
        guard width > 0, height > 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }

        if pool == nil || self.width != width || self.height != height {
            pool = Self.makePool(width: width, height: height)
            self.width = width
            self.height = height
        }

        if let pool {
            var buffer: CVPixelBuffer?
            if CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) == kCVReturnSuccess,
               let buffer {
                return buffer
            }
        }

        var fallback: CVPixelBuffer?
        let attributes = [
            kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey: true,
        ] as CFDictionary
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes,
            &fallback
        ) == kCVReturnSuccess else { return nil }
        return fallback
    }

    private static func makePool(width: Int, height: Int) -> CVPixelBufferPool? {
        let poolAttributes: [CFString: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey: 4,
        ]
        let pixelAttributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var created: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(
            kCFAllocatorDefault,
            poolAttributes as CFDictionary,
            pixelAttributes as CFDictionary,
            &created
        )
        return status == kCVReturnSuccess ? created : nil
    }
}

struct MPVRawFrame: Sendable {
    var width: Int
    var height: Int
    var stride: Int
    var format: String
    var pixels: [UInt8]

    init(width: Int, height: Int, stride: Int, format: String, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.stride = stride
        self.format = format
        self.pixels = pixels
    }

    init?(node: mpv_node) {
        guard node.format == MPV_FORMAT_NODE_MAP, let rawList = node.u.list else { return nil }
        let list = rawList.pointee
        guard list.num > 0, let keys = list.keys, let values = list.values else { return nil }

        var width = 0
        var height = 0
        var stride = 0
        var format = ""
        var pixels: [UInt8] = []

        for index in 0..<Int(list.num) {
            guard let keyPointer = keys[index] else { continue }
            let key = String(cString: keyPointer)
            let value = values[index]
            switch key {
            case "w":
                width = Int(value.u.int64)
            case "h":
                height = Int(value.u.int64)
            case "stride":
                stride = Int(value.u.int64)
            case "format":
                if let string = value.u.string { format = String(cString: string) }
            case "data":
                guard value.format == MPV_FORMAT_BYTE_ARRAY,
                      let byteArray = value.u.ba?.pointee,
                      let start = byteArray.data
                else { continue }
                pixels = Array(
                    UnsafeBufferPointer(
                        start: start.assumingMemoryBound(to: UInt8.self),
                        count: Int(byteArray.size)
                    )
                )
            default:
                continue
            }
        }

        guard width > 0, height > 0, !pixels.isEmpty else { return nil }
        let bytesPerPixel = Self.layout(of: format)?.bytesPerPixel ?? 4
        self.width = width
        self.height = height
        self.stride = stride != 0 ? stride : width * bytesPerPixel
        self.format = format
        self.pixels = pixels
    }

    var pixelSize: CGSize { CGSize(width: width, height: height) }

    var rowStrideBytes: Int { abs(stride) }

    func sourceRowOffset(forRow y: Int, rowStride: Int) -> Int {
        stride < 0 ? (height - 1 - y) * rowStride : y * rowStride
    }

    func makeCGImage() -> CGImage? {
        guard let layout = Self.layout(of: format) else { return nil }
        let bytesPerPixel = layout.bytesPerPixel
        let channels = layout.map
        let rowStride = stride != 0 && abs(stride) >= width * bytesPerPixel
            ? abs(stride)
            : width * bytesPerPixel
        guard bytesPerPixel > 0, pixels.count >= rowStride * height else { return nil }

        var rgba = [UInt8](repeating: 255, count: width * height * 4)

        pixels.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            rgba.withUnsafeMutableBufferPointer { target in
                guard let out = target.baseAddress else { return }
                for y in 0..<height {
                    let rowStart = base.advanced(by: sourceRowOffset(forRow: y, rowStride: rowStride))
                    let outRow = out.advanced(by: y * width * 4)
                    for x in 0..<width {
                        let pixel = rowStart.advanced(by: x * bytesPerPixel)
                        let destination = outRow.advanced(by: x * 4)
                        destination[0] = pixel[channels[0]]
                        destination[1] = pixel[channels[1]]
                        destination[2] = pixel[channels[2]]
                        destination[3] = channels[3] >= 0 ? pixel[channels[3]] : 255
                    }
                }
            }
        }

        let provider = CGDataProvider(data: Data(rgba) as CFData)
        guard let provider else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    var canDirectCopyToBGRA: Bool {
        format.caseInsensitiveCompare("bgra") == .orderedSame
    }

    func makePixelBuffer(pool: PiPPixelBufferPool = .shared) -> CVPixelBuffer? {
        guard let layout = Self.layout(of: format) else { return nil }
        let bytesPerPixel = layout.bytesPerPixel
        let channels = layout.map
        guard bytesPerPixel > 0 else { return nil }
        let rowStride = stride != 0 && abs(stride) >= width * bytesPerPixel
            ? abs(stride)
            : width * bytesPerPixel
        guard pixels.count >= rowStride * height else { return nil }
        let bottomUp = stride < 0

        guard let buffer = pool.dequeue(width: width, height: height) else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let destination = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let destinationStride = CVPixelBufferGetBytesPerRow(buffer)

        pixels.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            if bytesPerPixel == 4 {
                var srcBuffer = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: base),
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: rowStride
                )
                var dstBuffer = vImage_Buffer(
                    data: destination,
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: destinationStride
                )
                let isBGRAOrder = channels[2] == 0 && channels[1] == 1 && channels[0] == 2
                if canDirectCopyToBGRA || isBGRAOrder {
                    _ = vImageOverwriteChannelsWithScalar_ARGB8888(
                        255,
                        &srcBuffer,
                        &dstBuffer,
                        0x1,
                        vImage_Flags(kvImageNoFlags)
                    )
                } else {
                    var permuteMap: [UInt8] = [
                        UInt8(channels[2]),
                        UInt8(channels[1]),
                        UInt8(channels[0]),
                        UInt8(channels[3] >= 0 ? channels[3] : 3),
                    ]
                    _ = vImagePermuteChannels_ARGB8888(
                        &srcBuffer,
                        &dstBuffer,
                        &permuteMap,
                        vImage_Flags(kvImageNoFlags)
                    )
                    if channels[3] < 0 {
                        _ = vImageOverwriteChannelsWithScalar_ARGB8888(
                            255,
                            &dstBuffer,
                            &dstBuffer,
                            0x1,
                            vImage_Flags(kvImageNoFlags)
                        )
                    }
                }
                if bottomUp {
                    _ = vImageVerticalReflect_ARGB8888(
                        &dstBuffer,
                        &dstBuffer,
                        vImage_Flags(kvImageNoFlags)
                    )
                }
                return
            }

            let output = destination.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                let row = base.advanced(by: (bottomUp ? height - 1 - y : y) * rowStride)
                let destinationRow = output.advanced(by: y * destinationStride)
                for x in 0..<width {
                    let pixel = row.advanced(by: x * bytesPerPixel)
                    let target = destinationRow.advanced(by: x * 4)
                    target[0] = pixel[channels[2]]
                    target[1] = pixel[channels[1]]
                    target[2] = pixel[channels[0]]
                    target[3] = channels[3] >= 0 ? pixel[channels[3]] : 255
                }
            }
        }
        return buffer
    }

    private struct PixelLayout {
        let bytesPerPixel: Int
        let map: [Int]
    }

    private static func layout(of format: String) -> PixelLayout? {
        switch format.lowercased() {
        case "rgb0", "rgbx": return PixelLayout(bytesPerPixel: 4, map: [0, 1, 2, -1])
        case "bgr0", "bgrx": return PixelLayout(bytesPerPixel: 4, map: [2, 1, 0, -1])
        case "0rgb", "xrgb": return PixelLayout(bytesPerPixel: 4, map: [1, 2, 3, -1])
        case "0bgr", "xbgr": return PixelLayout(bytesPerPixel: 4, map: [3, 2, 1, -1])
        case "rgba": return PixelLayout(bytesPerPixel: 4, map: [0, 1, 2, 3])
        case "bgra": return PixelLayout(bytesPerPixel: 4, map: [2, 1, 0, 3])
        case "argb": return PixelLayout(bytesPerPixel: 4, map: [1, 2, 3, 0])
        case "abgr": return PixelLayout(bytesPerPixel: 4, map: [3, 2, 1, 0])
        case "rgb24": return PixelLayout(bytesPerPixel: 3, map: [0, 1, 2, -1])
        case "bgr24": return PixelLayout(bytesPerPixel: 3, map: [2, 1, 0, -1])
        case "rgb48le", "rgb48": return PixelLayout(bytesPerPixel: 6, map: [1, 3, 5, -1])
        case "bgr48le", "bgr48": return PixelLayout(bytesPerPixel: 6, map: [5, 3, 1, -1])
        case "rgb48be": return PixelLayout(bytesPerPixel: 6, map: [0, 2, 4, -1])
        case "bgr48be": return PixelLayout(bytesPerPixel: 6, map: [4, 2, 0, -1])
        case "rgba64le", "rgba64": return PixelLayout(bytesPerPixel: 8, map: [1, 3, 5, 7])
        case "bgra64le", "bgra64": return PixelLayout(bytesPerPixel: 8, map: [5, 3, 1, 7])
        case "rgba64be": return PixelLayout(bytesPerPixel: 8, map: [0, 2, 4, 6])
        case "bgra64be": return PixelLayout(bytesPerPixel: 8, map: [4, 2, 0, 6])
        default: return nil
        }
    }
}
