import CoolapkKit
import AVFoundation
import CoolapkKit
import CryptoKit
import Foundation
import ImageIO
import UIKit

public struct LoadedImageResult: @unchecked Sendable {
    public let image: UIImage
    public let hasHDRGainMap: Bool
    public let pixelSize: CGSize
}

private final class SyncImageMemoryStore: @unchecked Sendable {
    let images: NSCache<NSString, UIImage>
    let latestByURL: NSCache<NSString, UIImage>
    let hdrFlags = NSCache<NSString, NSNumber>()
    let liveFlags = NSCache<NSString, NSNumber>()

    init() {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 450
        cache.totalCostLimit = 160 * 1024 * 1024
        self.images = cache

        let urlCache = NSCache<NSString, UIImage>()
        urlCache.countLimit = 450
        urlCache.totalCostLimit = 80 * 1024 * 1024
        self.latestByURL = urlCache
    }
}

public actor ImagePipeline {
    public static let shared = ImagePipeline()
    private static let memoryStore = SyncImageMemoryStore()

    private var memoryCache: NSCache<NSString, UIImage> { Self.memoryStore.images }
    private var latestURLCache: NSCache<NSString, UIImage> { Self.memoryStore.latestByURL }
    private var hdrFlagCache: NSCache<NSString, NSNumber> { Self.memoryStore.hdrFlags }
    private var liveFlagCache: NSCache<NSString, NSNumber> { Self.memoryStore.liveFlags }
    private let session: URLSession
    private let diskDirectory: URL
    private var maxDiskBytes: Int64 = 1024 * 1024 * 1024
    private var pruneTargetRatio: Double = 0.35
    private var diskPruneTask: Task<Void, Never>?
    private var diskPruneGeneration: UInt64 = 0
    private var pendingDiskPrune = false
    private var inFlightTasks: [String: Task<LoadedImageResult?, Never>] = [:]
    private var userAgent: String = CoolapkToken.defaultUserAgent(
        deviceBrand: CoolapkToken.defaultDeviceBrand,
        deviceModel: CoolapkToken.defaultDeviceModel,
        appVersion: CoolapkToken.defaultAppVersion,
        appCode: CoolapkToken.defaultAppCode
    )

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        config.httpMaximumConnectionsPerHost = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)

        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.diskDirectory = caches.appendingPathComponent("CoolapkImages", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
    }

    public nonisolated static func cachedImageSync(
        urlString: String,
        maxPixelSize: CGFloat? = nil,
        preferHDR: Bool = false,
        preserveHTTP: Bool = false
    ) -> LoadedImageResult? {
        guard let normalized = normalizedURLStatic(urlString, preserveHTTP: preserveHTTP) else { return nil }
        let cacheKey = makeKeyStatic(url: normalized.absoluteString, maxPixelSize: maxPixelSize, preferHDR: preferHDR) as NSString
        guard let cached = memoryStore.images.object(forKey: cacheKey) else { return nil }
        let isHDR = memoryStore.hdrFlags.object(forKey: normalized.absoluteString as NSString)?.boolValue ?? cached.isHighDynamicRange
        return LoadedImageResult(image: cached, hasHDRGainMap: isHDR, pixelSize: cached.size)
    }

    /// Synchronously returns any already-decoded image for the same normalized URL regardless of requested target size.
    /// Used so avatar/cover/stack transitions across screens render on frame 0 without flashing a placeholder.
    public nonisolated static func cachedAnyImageSync(urlString: String, preserveHTTP: Bool = false) -> LoadedImageResult? {
        guard let normalized = normalizedURLStatic(urlString, preserveHTTP: preserveHTTP) else { return nil }
        let urlKey = normalized.absoluteString as NSString
        if let direct = memoryStore.latestByURL.object(forKey: urlKey) {
            let isHDR = memoryStore.hdrFlags.object(forKey: urlKey)?.boolValue ?? direct.isHighDynamicRange
            return LoadedImageResult(image: direct, hasHDRGainMap: isHDR, pixelSize: direct.size)
        }
        return nil
    }

    public nonisolated static func cachedHDRFlagSync(urlString: String) -> Bool {
        guard let normalized = normalizedURLStatic(urlString) else { return false }
        return memoryStore.hdrFlags.object(forKey: normalized.absoluteString as NSString)?.boolValue ?? false
    }

    public nonisolated static func cachedLiveFlagSync(urlString: String) -> Bool {
        guard let normalized = normalizedURLStatic(urlString) else { return false }
        return memoryStore.liveFlags.object(forKey: normalized.absoluteString as NSString)?.boolValue ?? false
    }

    public func updateUserAgent(_ value: String) {
        if !value.isEmpty {
            userAgent = value
        }
    }

    public func updateMaxDiskBytes(_ bytes: Int64) {
        maxDiskBytes = max(50 * 1024 * 1024, bytes)
    }

    public func updatePruneTargetRatio(_ ratio: Double) {
        pruneTargetRatio = min(0.80, max(0.20, ratio))
    }

    public func purgeMemory() {
        memoryCache.removeAllObjects()
        latestURLCache.removeAllObjects()
        hdrFlagCache.removeAllObjects()
        liveFlagCache.removeAllObjects()
    }

    public func loadImage(
        urlString: String,
        maxPixelSize: CGFloat? = nil,
        preferHDR: Bool = false,
        preserveHTTP: Bool = false
    ) async -> LoadedImageResult? {
        guard let normalized = normalizedURL(urlString, preserveHTTP: preserveHTTP) else { return nil }
        let cacheKey = makeKey(url: normalized.absoluteString, maxPixelSize: maxPixelSize, preferHDR: preferHDR) as NSString

        if let cached = memoryCache.object(forKey: cacheKey) {
            let isHDR = hdrFlagCache.object(forKey: normalized.absoluteString as NSString)?.boolValue ?? cached.isHighDynamicRange
            return LoadedImageResult(image: cached, hasHDRGainMap: isHDR, pixelSize: cached.size)
        }

        let keyStr = cacheKey as String
        if let existing = inFlightTasks[keyStr] {
            return await existing.value
        }

        let task = Task<LoadedImageResult?, Never> {
            await fetchAndDecode(url: normalized, cacheKey: keyStr, maxPixelSize: maxPixelSize, preferHDR: preferHDR, preserveHTTP: preserveHTTP)
        }
        inFlightTasks[keyStr] = task
        let result = await task.value
        inFlightTasks.removeValue(forKey: keyStr)
        return result
    }

    public func preheat(urls: [String], maxPixelSize: CGFloat? = nil) {
        guard inFlightTasks.count < 24 else { return }
        let targets = urls.prefix(8)
        for raw in targets {
            guard !raw.isEmpty,
                  Self.cachedImageSync(urlString: raw, maxPixelSize: maxPixelSize, preferHDR: false) == nil else {
                continue
            }
            Task.detached(priority: .background) {
                _ = await ImagePipeline.shared.loadImage(urlString: raw, maxPixelSize: maxPixelSize, preferHDR: false)
            }
        }
    }

    public nonisolated func preheatRows(_ rows: [HomeFeedRow], from index: Int) {
        let upper = min(rows.count, index + 7)
        guard index + 1 < upper else { return }
        var avatarURLs: [String] = []
        var mediaURLs: [String] = []
        for row in rows[(index + 1)..<upper] {
            switch row {
            case let .feed(feed):
                if !feed.avatar.isEmpty { avatarURLs.append(feed.avatar) }
                if let firstThumb = feed.mediaItems.first?.thumbnailUrl, !firstThumb.isEmpty {
                    mediaURLs.append(firstThumb)
                }
            case let .app(app):
                if !app.logo.isEmpty { avatarURLs.append(app.logo) }
            case let .album(album):
                if !album.cover.isEmpty { mediaURLs.append(album.cover) }
                if !album.avatar.isEmpty { avatarURLs.append(album.avatar) }
            case let .user(user):
                if !user.avatar.isEmpty { avatarURLs.append(user.avatar) }
            default:
                break
            }
        }
        guard !avatarURLs.isEmpty || !mediaURLs.isEmpty else { return }
        Task(priority: .background) {
            if !avatarURLs.isEmpty {
                await preheat(urls: avatarURLs, maxPixelSize: 240)
            }
            if !mediaURLs.isEmpty {
                await preheat(urls: mediaURLs, maxPixelSize: 720)
            }
        }
    }

    public nonisolated func preheatReplies(_ replies: [ReplyItem], from index: Int, window: Int = 8) {
        let start = max(0, index + 1)
        let upper = min(replies.count, start + max(1, window))
        guard start < upper else { return }
        var avatarURLs: [String] = []
        var mediaURLs: [String] = []
        for reply in replies[start..<upper] {
            if !reply.avatar.isEmpty { avatarURLs.append(reply.avatar) }
            if let firstThumb = reply.mediaItems.first?.thumbnailUrl, !firstThumb.isEmpty {
                mediaURLs.append(firstThumb)
            }
            for sub in reply.nested.prefix(2) {
                if !sub.avatar.isEmpty { avatarURLs.append(sub.avatar) }
                if let subThumb = sub.mediaItems.first?.thumbnailUrl, !subThumb.isEmpty {
                    mediaURLs.append(subThumb)
                }
            }
        }
        guard !avatarURLs.isEmpty || !mediaURLs.isEmpty else { return }
        Task(priority: .background) {
            if !avatarURLs.isEmpty {
                await preheat(urls: avatarURLs, maxPixelSize: 240)
            }
            if !mediaURLs.isEmpty {
                await preheat(urls: mediaURLs, maxPixelSize: 720)
            }
        }
    }

    public func fetchRawData(urlString: String, maxBytes: Int = 32 * 1024 * 1024, preserveHTTP: Bool = false) async -> Data? {
        guard let url = normalizedURL(urlString, preserveHTTP: preserveHTTP) else { return nil }
        let diskFile = diskFileURL(for: url.absoluteString)
        let alternateHTTPDiskFile = (!preserveHTTP && urlString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http://"))
            ? normalizedURL(urlString, preserveHTTP: true).map { diskFileURL(for: $0.absoluteString) }
            : nil
        let ua = userAgent
        let netSession = session

        // Perform disk read off the actor executor so concurrent image loads never serialize on file I/O.
        let diskHit: Data? = await Task.detached(priority: .utility) {
            for candidateFile in [diskFile, alternateHTTPDiskFile].compactMap({ $0 }) {
                guard let existing = try? Data(contentsOf: candidateFile),
                      !existing.isEmpty,
                      existing.count <= maxBytes else {
                    continue
                }
                if let attrs = try? FileManager.default.attributesOfItem(atPath: candidateFile.path),
                   let mtime = attrs[.modificationDate] as? Date,
                   Date().timeIntervalSince(mtime) > 3600 {
                    try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: candidateFile.path)
                }
                return existing
            }
            return nil
        }.value

        if let diskHit {
            return diskHit
        }

        do {
            var request = URLRequest(url: url)
            request.setValue(ua, forHTTPHeaderField: "User-Agent")
            request.setValue("image/*,video/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
            request.setValue("gzip, deflate", forHTTPHeaderField: "Accept-Encoding")
            let (data, response) = try await netSession.data(for: request)
            if let http = response as? HTTPURLResponse,
               http.statusCode == 404,
               url.absoluteString.lowercased().hasSuffix(coolapkThumbnailSuffix) {
                let fallbackURLString = coolapkOriginalImageURL(url.absoluteString)
                if fallbackURLString != url.absoluteString,
                   let fallbackData = await fetchRawData(urlString: fallbackURLString, maxBytes: maxBytes, preserveHTTP: preserveHTTP) {
                    Task.detached(priority: .background) {
                        try? fallbackData.write(to: diskFile, options: .atomic)
                    }
                    return fallbackData
                }
            }
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  !data.isEmpty,
                  data.count <= maxBytes else {
                return nil
            }
            Task.detached(priority: .background) {
                try? data.write(to: diskFile, options: .atomic)
            }
            return data
        } catch {
            return nil
        }
    }

    public func downloadToTemporaryFile(urlString: String, defaultExtension: String) async -> URL? {
        guard let data = await fetchRawData(urlString: urlString, maxBytes: 64 * 1024 * 1024) else { return nil }
        let rawExt = normalizedURL(urlString)?.pathExtension.nonEmpty ?? defaultExtension
        let ext: String
        if (defaultExtension == "mp4" || defaultExtension == "mov"), data.count >= 12 {
            let ftyp = Data([0x66, 0x74, 0x79, 0x70])
            if data.subdata(in: 4..<8) == ftyp, data.subdata(in: 8..<10) == Data([0x71, 0x74]) {
                ext = "mov"
            } else {
                ext = "mp4"
            }
        } else {
            ext = rawExt
        }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(ext)
        do {
            try data.write(to: tempURL, options: .atomic)
            return tempURL
        } catch {
            return nil
        }
    }

    /// Resolves a playable local MP4/MOV file URL for a Coolapk Live Photo / MotionPhoto if present.
    public func resolveLiveVideoFile(for item: FeedMedia) async -> URL? {
        let hasLiveHint = item.isLivePhoto
            || Self.cachedLiveFlagSync(urlString: item.sourceUrl)
            || Self.cachedLiveFlagSync(urlString: item.thumbnailUrl)

        if let embedded = await extractEmbeddedMotionVideo(fromImageURL: item.sourceUrl, expectMotionPhoto: hasLiveHint) {
            return embedded
        }
        if let explicit = item.videoUrl, !explicit.isEmpty,
           let downloaded = await downloadToTemporaryFile(urlString: explicit, defaultExtension: "mp4") {
            return downloaded
        }
        if hasLiveHint {
            if let remote = await API.resolveLivePhotoVideoURL(imageURL: item.sourceUrl),
               let downloaded = await downloadToTemporaryFile(urlString: remote, defaultExtension: "mp4") {
                return downloaded
            }
            if let thumb = item.previewUrl, !thumb.isEmpty, thumb != item.sourceUrl,
               let remote = await API.resolveLivePhotoVideoURL(imageURL: thumb),
               let downloaded = await downloadToTemporaryFile(urlString: remote, defaultExtension: "mp4") {
                return downloaded
            }
        }
        return nil
    }

    public func diskCacheByteCount() -> Int64 {
        var total: Int64 = 0
        if let enumerator = FileManager.default.enumerator(
            at: diskDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) {
            for case let fileURL as URL in enumerator {
                if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                   values.isRegularFile == true {
                    total += Int64(values.fileSize ?? 0)
                }
            }
        }
        total += Int64(URLCache.shared.currentDiskUsage)
        total += Self.temporaryMediaCacheByteCount()
        return total
    }

    public func clearAllCaches() {
        memoryCache.removeAllObjects()
        latestURLCache.removeAllObjects()
        hdrFlagCache.removeAllObjects()
        liveFlagCache.removeAllObjects()
        diskPruneGeneration &+= 1
        diskPruneTask?.cancel()
        diskPruneTask = nil
        pendingDiskPrune = false
        try? FileManager.default.removeItem(at: diskDirectory)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
        URLCache.shared.removeAllCachedResponses()
        Self.pruneTemporaryCaches(maxAgeSeconds: 0, maxBytes: 0)
    }

    /// Trims the oldest cached files when disk usage reaches or exceeds `maxDiskBytes`, down to `pruneTargetRatio` of the limit.
    public func pruneDiskCacheIfNeeded() {
        if diskPruneTask != nil {
            pendingDiskPrune = true
            return
        }

        diskPruneGeneration &+= 1
        let token = diskPruneGeneration
        let dir = diskDirectory
        let limit = maxDiskBytes
        let ratio = pruneTargetRatio
        diskPruneTask = Task.detached(priority: .background) {
            Self.pruneDiskCache(in: dir, maxDiskBytes: limit, targetRatio: ratio)
            if !Task.isCancelled {
                Self.pruneTemporaryCaches(maxAgeSeconds: 24 * 3600, maxBytes: 100 * 1024 * 1024)
            }
            await self.finishDiskPrune(token: token)
        }
    }

    private func finishDiskPrune(token: UInt64) {
        guard token == diskPruneGeneration else { return }
        diskPruneTask = nil
        if pendingDiskPrune {
            pendingDiskPrune = false
            pruneDiskCacheIfNeeded()
        }
    }

    private nonisolated static func temporaryMediaCacheByteCount() -> Int64 {
        let tempDir = FileManager.default.temporaryDirectory
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: tempDir,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) else { return 0 }
        var total: Int64 = 0
        for item in items {
            let name = item.lastPathComponent
            guard name.hasPrefix("c001vid-") || name == "Exports" || name.hasSuffix(".tmp") else { continue }
            if let values = try? item.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            } else if name == "Exports",
                      let subEnum = FileManager.default.enumerator(at: item, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
                for case let sub as URL in subEnum {
                    if let v = try? sub.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true {
                        total += Int64(v.fileSize ?? 0)
                    }
                }
            }
        }
        return total
    }

    private nonisolated static func pruneTemporaryCaches(maxAgeSeconds: TimeInterval, maxBytes: Int64) {
        let tempDir = FileManager.default.temporaryDirectory
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: tempDir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        ) else { return }
        let now = Date()
        var candidates: [(url: URL, size: Int64, date: Date)] = []
        var total: Int64 = 0

        for item in items {
            let name = item.lastPathComponent
            guard name.hasPrefix("c001vid-") || name == "Exports" || name.hasSuffix(".tmp") else { continue }
            let values = try? item.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let modDate = values?.contentModificationDate ?? .distantPast
            if maxAgeSeconds == 0 || now.timeIntervalSince(modDate) > maxAgeSeconds {
                try? FileManager.default.removeItem(at: item)
                continue
            }
            let size = Int64(values?.fileSize ?? 0)
            total += size
            candidates.append((item, size, modDate))
        }

        guard maxBytes > 0, total > maxBytes else { return }
        candidates.sort { $0.date < $1.date }
        let target = Int64(Double(maxBytes) * 0.7)
        for entry in candidates {
            guard total > target else { break }
            if (try? FileManager.default.removeItem(at: entry.url)) != nil {
                total -= entry.size
            }
        }
    }

    private nonisolated static func pruneDiskCache(
        in diskDirectory: URL,
        maxDiskBytes: Int64,
        targetRatio: Double
    ) {
        guard let enumerator = FileManager.default.enumerator(
            at: diskDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        ) else { return }

        struct CachedFile {
            let url: URL
            let size: Int64
            let modifiedAt: Date
        }

        var entries: [CachedFile] = []
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(
                forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
            ), values.isRegularFile == true else { continue }
            let size = Int64(values.fileSize ?? 0)
            total += size
            entries.append(
                CachedFile(
                    url: fileURL,
                    size: size,
                    modifiedAt: values.contentModificationDate ?? .distantPast
                )
            )
        }

        guard total >= maxDiskBytes else { return }
        let clampedRatio = min(0.80, max(0.20, targetRatio))
        let targetBytes = Int64(Double(maxDiskBytes) * clampedRatio)
        entries.sort { $0.modifiedAt < $1.modifiedAt }

        for entry in entries {
            guard !Task.isCancelled, total > targetBytes else { break }
            if (try? FileManager.default.removeItem(at: entry.url)) != nil {
                total -= entry.size
            }
        }
    }

    /// Extracts an embedded MotionPhoto MP4 video from JPEG XMP/tail data when present.
    public func extractEmbeddedMotionVideo(fromImageURL imageURL: String, expectMotionPhoto: Bool = false) async -> URL? {
        guard let data = await fetchRawData(urlString: imageURL, maxBytes: 64 * 1024 * 1024),
              data.count > 64 else {
            return nil
        }
        let headerSlice = data.prefix(min(data.count, 512 * 1024))
        let xmpText = String(data: Data(headerSlice), encoding: .isoLatin1)
            ?? String(decoding: headerSlice, as: UTF8.self)
        let declaresMotion = Self.xmpDeclaresMotionPhoto(xmpText)
        guard declaresMotion || expectMotionPhoto else { return nil }

        let declaredLen = Self.extractMotionVideoLength(from: xmpText)
        let ftypMarker = Data([0x66, 0x74, 0x79, 0x70]) // "ftyp"
        var videoData: Data?
        if let len = declaredLen, len > 16, len < data.count {
            let start = data.count - len
            if data.count - start >= 8, data.subdata(in: (start + 4)..<(start + 8)) == ftypMarker {
                videoData = data.subdata(in: start..<data.count)
            }
        }
        if videoData == nil {
            let scanStart = max(0, data.count - min(data.count, 32 * 1024 * 1024))
            var searchEnd = data.count
            while searchEnd > scanStart + 4 {
                guard let range = data.range(of: ftypMarker, options: [.backwards], in: scanStart..<searchEnd) else {
                    break
                }
                if range.lowerBound >= 4 {
                    let mp4Start = range.lowerBound - 4
                    let boxSize = (UInt32(data[mp4Start]) << 24)
                        | (UInt32(data[mp4Start + 1]) << 16)
                        | (UInt32(data[mp4Start + 2]) << 8)
                        | UInt32(data[mp4Start + 3])
                    if boxSize >= 12, boxSize <= 4096, data.count - mp4Start >= Int(boxSize) {
                        videoData = data.subdata(in: mp4Start..<data.count)
                        break
                    }
                }
                searchEnd = range.lowerBound
            }
        }
        guard let extracted = videoData, !extracted.isEmpty else { return nil }
        liveFlagCache.setObject(NSNumber(value: true), forKey: imageURL as NSString)
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mp4")
        do {
            try extracted.write(to: tempURL, options: .atomic)
            return tempURL
        } catch {
            return nil
        }
    }

    // MARK: - Decoding

    private func fetchAndDecode(url: URL, cacheKey: String, maxPixelSize: CGFloat?, preferHDR: Bool, preserveHTTP: Bool = false) async -> LoadedImageResult? {
        guard let data = await fetchRawData(urlString: url.absoluteString, preserveHTTP: preserveHTTP) else { return nil }
        let urlString = url.absoluteString
        // Decode off the actor executor at utility priority so scrolling stays smooth under burst image loads.
        return await Task.detached(priority: .utility) {
            Self.decodeOffActor(
                data: data,
                urlString: urlString,
                cacheKey: cacheKey,
                maxPixelSize: maxPixelSize,
                preferHDR: preferHDR
            )
        }.value
    }

    public func cacheDownloadedImageData(
        _ data: Data,
        for urlString: String,
        maxPixelSize: CGFloat? = nil,
        preserveHTTP: Bool = false
    ) async {
        guard !data.isEmpty, let normalized = normalizedURL(urlString, preserveHTTP: preserveHTTP) else { return }
        let normalizedString = normalized.absoluteString
        let diskFile = diskFileURL(for: normalizedString)
        let upgradedString = normalizedURL(urlString, preserveHTTP: false)?.absoluteString
        let upgradedDiskFile = (upgradedString != nil && upgradedString != normalizedString)
            ? upgradedString.map { diskFileURL(for: $0) }
            : nil
        await Task.detached(priority: .utility) {
            try? data.write(to: diskFile, options: .atomic)
            if let upgradedDiskFile {
                try? data.write(to: upgradedDiskFile, options: .atomic)
            }
        }.value
        let cacheKey = makeKey(url: normalizedString, maxPixelSize: maxPixelSize, preferHDR: false)
        await Task.detached(priority: .utility) {
            _ = Self.decodeOffActor(
                data: data,
                urlString: normalizedString,
                cacheKey: cacheKey,
                maxPixelSize: maxPixelSize,
                preferHDR: false
            )
        }.value
    }

    private nonisolated static func decodeOffActor(
        data: Data,
        urlString: String,
        cacheKey: String,
        maxPixelSize: CGFloat?,
        preferHDR: Bool
    ) -> LoadedImageResult? {
        let cfData = data as CFData
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(cfData, sourceOptions as CFDictionary) else {
            return nil
        }

        let skipMetadataScan = (maxPixelSize ?? 0) > 0 && (maxPixelSize ?? 0) <= 180 && !preferHDR
        var hasGainMap = false
        var isMotion = false
        if !skipMetadataScan {
            let prefixLimit = (preferHDR || maxPixelSize == nil) ? 256 * 1024 : 64 * 1024
            let prefixBytes = data.prefix(min(data.count, prefixLimit))
            let xmpPrefix = String(data: Data(prefixBytes), encoding: .isoLatin1)
                ?? String(decoding: prefixBytes, as: UTF8.self)
            hasGainMap = CGImageSourceCopyAuxiliaryDataInfoAtIndex(
                source,
                0,
                kCGImageAuxiliaryDataTypeHDRGainMap
            ) != nil || xmpPrefix.range(of: "hdrgm:Version", options: .caseInsensitive) != nil
            isMotion = Self.xmpDeclaresMotionPhoto(xmpPrefix)
            Self.memoryStore.liveFlags.setObject(NSNumber(value: isMotion), forKey: urlString as NSString)
        }

        var uiImage: UIImage?
        var resolvedHDR = hasGainMap

        if preferHDR {
            var config = UIImageReader.Configuration()
            config.prefersHighDynamicRange = true
            if let maxPixelSize, maxPixelSize > 0 {
                config.preferredThumbnailSize = CGSize(width: maxPixelSize, height: maxPixelSize)
            }
            let reader = UIImageReader(configuration: config)
            if let decoded = reader.image(data: data) {
                uiImage = decoded
                if decoded.isHighDynamicRange {
                    resolvedHDR = true
                }
            }
        }

        if !skipMetadataScan {
            Self.memoryStore.hdrFlags.setObject(NSNumber(value: resolvedHDR), forKey: urlString as NSString)
        }

        if uiImage == nil {
            let cgImage: CGImage?
            if let maxPixelSize, maxPixelSize > 0 {
                let thumbOptions: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
                ]
                cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
            } else {
                let fullOptions: [CFString: Any] = [
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceShouldAllowFloat: true
                ]
                cgImage = CGImageSourceCreateImageAtIndex(source, 0, fullOptions as CFDictionary)
            }

            if let cgImage {
                if maxPixelSize == nil,
                   let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                   let rawOrient = props[kCGImagePropertyOrientation] as? UInt32,
                   let cgOrient = CGImagePropertyOrientation(rawValue: rawOrient) {
                    uiImage = UIImage(cgImage: cgImage, scale: 1.0, orientation: Self.uiOrientation(from: cgOrient))
                } else {
                    uiImage = UIImage(cgImage: cgImage)
                }
            } else {
                uiImage = UIImage(data: data)
            }
        }

        guard var finalImage = uiImage else { return nil }
        if finalImage.isHighDynamicRange {
            resolvedHDR = true
            Self.memoryStore.hdrFlags.setObject(NSNumber(value: true), forKey: urlString as NSString)
        } else if let prepared = finalImage.preparingForDisplay() {
            finalImage = prepared
        }

        let cost = Int(finalImage.size.width * finalImage.size.height * finalImage.scale * finalImage.scale * 4)
        let boundedCost = max(1024, min(cost, 48 * 1024 * 1024))
        Self.memoryStore.images.setObject(finalImage, forKey: cacheKey as NSString, cost: boundedCost)
        Self.memoryStore.latestByURL.setObject(finalImage, forKey: urlString as NSString, cost: boundedCost)
        return LoadedImageResult(image: finalImage, hasHDRGainMap: resolvedHDR, pixelSize: finalImage.size)
    }

    private nonisolated static func uiOrientation(from cgOrientation: CGImagePropertyOrientation) -> UIImage.Orientation {
        switch cgOrientation {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }

    private nonisolated static func xmpDeclaresMotionPhoto(_ xmp: String) -> Bool {
        xmp.contains("MotionPhoto=\"1\"")
            || xmp.contains("MicroVideo=\"1\"")
            || xmp.contains("OLivePhotoVersion=\"")
            || xmp.contains("Item:Semantic=\"MotionPhoto\"")
            || xmp.contains("MotionPhoto_Data")
    }

    private nonisolated static func extractMotionVideoLength(from xmp: String) -> Int? {
        let patterns = [
            #"Item:Mime="video/mp4"[^>]*Item:Length="(\d+)""#,
            #"Item:Length="(\d+)"[^>]*Item:Mime="video/mp4""#,
            #"GCamera:MicroVideoOffset="(\d+)""#,
            #"OpCamera:VideoLength="(\d+)""#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: xmp, range: NSRange(xmp.startIndex..<xmp.endIndex, in: xmp)),
               let range = Range(match.range(at: 1), in: xmp),
               let val = Int(xmp[range]) {
                return val
            }
        }
        return nil
    }

    private nonisolated static func normalizedURLStatic(_ raw: String, preserveHTTP: Bool = false) -> URL? {
        var str = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !str.isEmpty else { return nil }
        if str.hasPrefix("//") { str = "https:" + str }
        if !preserveHTTP && str.hasPrefix("http://") {
            str = "https://" + str.dropFirst("http://".count)
        }
        return URL(string: str)
    }

    private nonisolated static func makeKeyStatic(url: String, maxPixelSize: CGFloat?, preferHDR: Bool = false) -> String {
        var key = url
        if let maxPixelSize {
            key += "#w=\(Int(maxPixelSize))"
        }
        if preferHDR {
            key += "#hdr"
        }
        return key
    }

    private func normalizedURL(_ raw: String, preserveHTTP: Bool = false) -> URL? {
        Self.normalizedURLStatic(raw, preserveHTTP: preserveHTTP)
    }

    private func makeKey(url: String, maxPixelSize: CGFloat?, preferHDR: Bool = false) -> String {
        Self.makeKeyStatic(url: url, maxPixelSize: maxPixelSize, preferHDR: preferHDR)
    }

    private func diskFileURL(for urlString: String) -> URL {
        let digest = SHA256.hash(data: Data(urlString.utf8)).map { String(format: "%02x", $0) }.joined()
        return diskDirectory.appendingPathComponent(digest)
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
