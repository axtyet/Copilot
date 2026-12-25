//
//  ImageSearchLinkProbe.swift
//  Kazumi
//

import Foundation
import ImageIO

/// 链接预览和提交后的诊断共用同一路读取；不走封面缓存或图床地址改写。
enum ImageSearchLinkProbe {
    enum Result: Sendable {
        case image(CGImage, validator: Validator?)
        case unreadable
        case tooLarge
        case unavailable

        var image: CGImage? {
            if case .image(let image, _) = self { return image }
            return nil
        }
    }

    struct Validator: Sendable {
        let url: URL
        let header: String
        let value: String
    }

    static let maxBytes = 25 * 1024 * 1024

    private static let sessionProvider = ProxyAwareURLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        configuration.waitsForConnectivity = false
        KazumiNetworkPolicy.applyProxy(to: configuration)
        return configuration
    }

    static func read(_ url: URL, previous: Result?) async -> Result {
        await read(url, previous: previous, session: sessionProvider.session)
    }

    static func read(_ url: URL, previous: Result?, session: URLSession, maxBytes: Int = maxBytes) async -> Result {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("image/*, */*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let cachedValidator: Validator? = if case .image(_, let validator?) = previous, validator.url == url {
            validator
        } else {
            nil
        }
        if let cachedValidator {
            request.setValue(cachedValidator.value, forHTTPHeaderField: cachedValidator.header)
        }

        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { return .unavailable }
            // 只有源站确认未修改，才允许用上次的预览证明链接里仍有图片。
            if http.statusCode == 304, http.url == url, cachedValidator != nil, let previous {
                return previous
            }
            switch http.statusCode {
            case 413: return .tooLarge
            case 408, 429: return .unavailable
            case 400..<500: return .unreadable
            case 200, 203, 204: break
            default: return .unavailable
            }
            guard response.expectedContentLength <= Int64(maxBytes) else { return .tooLarge }

            var data = Data()
            for try await byte in bytes {
                guard data.count < maxBytes else { return .tooLarge }
                data.append(byte)
                if data.count == 4096, looksLikeHTML(data) { return .unreadable }
            }
            try Task.checkCancellation()
            return decode(data, validator: validator(from: http, for: url))
        } catch {
            return .unavailable
        }
    }

    private static func validator(from response: HTTPURLResponse, for url: URL) -> Validator? {
        // 不把重定向目标的 ETag 当成原地址的验证器。
        guard response.url == url,
              response.value(forHTTPHeaderField: "Cache-Control")?.lowercased().contains("no-store") != true
        else { return nil }
        if let value = response.value(forHTTPHeaderField: "ETag"), !value.isEmpty {
            return Validator(url: url, header: "If-None-Match", value: value)
        }
        if let value = response.value(forHTTPHeaderField: "Last-Modified"), !value.isEmpty {
            return Validator(url: url, header: "If-Modified-Since", value: value)
        }
        return nil
    }

    private static func looksLikeHTML(_ data: Data) -> Bool {
        // 快速跳过明显的网页；不依赖服务器所报的 Content-Type 或文件名。
        let prefix = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
            .lowercased()
        return prefix.hasPrefix("<!doctype html") || prefix.hasPrefix("<html")
    }

    static func decode(_ data: Data, validator: Validator? = nil) -> Result {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0
        else { return .unreadable }
        // 有些格式即使生成缩略图也要先解开大部分原图；不为诊断无限制分配位图。
        guard width <= 64_000_000 / height else { return .unavailable }
        guard let image = ImageSearchImageDecoder.thumbnail(from: source),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { return .unreadable }
        return .image(image, validator: validator)
    }
}

enum ImageSearchImageDecoder {
    static func thumbnail(from source: CGImageSource) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
