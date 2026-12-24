//
//  LegadoDecodedImageStore.swift
//  mtsk
//
//  Created by Codex on 2026/5/6.
//

import CryptoKit
import Foundation

actor LegadoDecodedImageStore {
    static let shared = LegadoDecodedImageStore()

    private let fileManager: FileManager
    private let directoryURL: URL

    static var defaultDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base
            .appendingPathComponent("mtsk", isDirectory: true)
            .appendingPathComponent("decoded-image-cache", isDirectory: true)
    }

    private static let staleDirectoryPattern = try! NSRegularExpression(
        pattern: #"file://[^"'\s<>()]*?/mtsk/decoded-image-cache/"#
    )

    /// 正文里替换进去的是本机绝对 file:// 地址；App 更新后数据容器目录会换，
    /// 读缓存正文时把旧容器的地址改到当前目录（文件名是内容哈希，不变）。
    static func relocatingCachedImageURLs(in text: String, to directory: URL = defaultDirectoryURL) -> String {
        guard text.contains("decoded-image-cache/") else { return text }
        let current = directory.absoluteString.hasSuffix("/") ? directory.absoluteString : directory.absoluteString + "/"
        let range = NSRange(text.startIndex..., in: text)
        return staleDirectoryPattern.stringByReplacingMatches(
            in: text, range: range, withTemplate: NSRegularExpression.escapedTemplate(for: current)
        )
    }

    init(fileManager: FileManager = .default, directoryURL: URL? = nil) {
        self.fileManager = fileManager
        let imageDirectory = directoryURL ?? Self.defaultDirectoryURL
        CacheDirectoryBackupExclusion.prepare(imageDirectory, fileManager: fileManager)
        self.directoryURL = imageDirectory
    }

    /// 总字节数（「我的」缓存统计）。
    func totalBytes() -> Int {
        guard let enumerator = fileManager.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true, let size = values.fileSize else { continue }
            total += size
        }
        return total
    }

    /// 缓存正文里引用的是这里的本地文件，只随正文缓存一起清，不单独裁剪。
    func removeAll() {
        try? fileManager.removeItem(at: directoryURL)
        CacheDirectoryBackupExclusion.prepare(directoryURL, fileManager: fileManager)
    }

    func cachedFileURL(remoteURLString: String, cacheKeySalt: String?) -> URL? {
        let fileURL = localFileURL(remoteURLString: remoteURLString, cacheKeySalt: cacheKeySalt)
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return nil
        }
        return fileURL
    }

    func store(data: Data, remoteURLString: String, cacheKeySalt: String?) -> URL? {
        guard !data.isEmpty else { return nil }
        let fileURL = localFileURL(remoteURLString: remoteURLString, cacheKeySalt: cacheKeySalt)
        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: [.atomic])
            return fileURL
        } catch {
            return nil
        }
    }

    private func localFileURL(remoteURLString: String, cacheKeySalt: String?) -> URL {
        let key = [remoteURLString, cacheKeySalt ?? ""].joined(separator: "|")
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let ext = safeExtension(remoteURLString: remoteURLString)
        return directoryURL.appendingPathComponent("\(hex).\(ext)")
    }

    private func safeExtension(remoteURLString: String) -> String {
        if let ext = URL(string: remoteURLString)?.pathExtension.lowercased(),
           ["jpg", "jpeg", "png", "webp", "gif", "bmp"].contains(ext) {
            return ext
        }
        return "img"
    }
}
