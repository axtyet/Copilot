import CryptoKit
import Foundation
import ImageIO
import Synchronization
import UIKit

final class KazumiImageLoader: @unchecked Sendable {
    static let shared = KazumiImageLoader()

    private static let maxDiskBytes = 300 * 1024 * 1024
    private static let defaultPixelSize = 600

    private static let screenScaleStorage = Mutex<CGFloat>(3)
    static var screenScale: CGFloat {
        get { screenScaleStorage.withLock { $0 } }
        set { screenScaleStorage.withLock { $0 = newValue } }
    }

    private final class Entry {
        let image: UIImage
        let bucket: Int
        init(image: UIImage, bucket: Int) {
            self.image = image
            self.bucket = bucket
        }
    }

    private let memory = NSCache<NSString, Entry>()
    private let lock = NSLock()
    private final class InFlight {
        let task: Task<Void, Never>
        init(_ task: Task<Void, Never>) { self.task = task }
    }
    private var inFlight: [String: InFlight] = [:]
    private let directory: URL
    private let legacyDirectories: [URL]
    private let sessionProvider: ProxyAwareURLSession
    private var session: URLSession { sessionProvider.session }
    private let gate = DownloadGate(limit: 6)
    private let pruneCounter = Counter()


    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        let candidates: [(String, URL?)] = [
            (String(localized: "准备好的目录"), support?.appendingPathComponent("Kazumi/images", isDirectory: true)),
            ("Application Support", support?.appendingPathComponent("Kazumi/Images", isDirectory: true)),
            ("Caches", caches?.appendingPathComponent("Kazumi/Images", isDirectory: true)),
            ("Documents", documents?.appendingPathComponent("Kazumi/Images", isDirectory: true)),
            (String(localized: "临时目录"), URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("KazumiImages", isDirectory: true)),
        ]
        let candidateURLs = candidates.compactMap { $0.1 }
        var chosen: URL?
        for (_, target) in candidates {
            guard let target else { continue }
            do {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                let probe = target.appendingPathComponent(".probe")
                try Data([0x01]).write(to: probe)
                try? FileManager.default.removeItem(at: probe)
                chosen = target
                break
            } catch {
                continue
            }
        }
        directory = chosen ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let chosenPath = directory.standardizedFileURL.path
        legacyDirectories = candidateURLs.filter {
            $0.standardizedFileURL.path != chosenPath
                && FileManager.default.fileExists(atPath: $0.path)
        }

        memory.countLimit = 600
        memory.totalCostLimit = 128 * 1024 * 1024

        sessionProvider = ProxyAwareURLSession {
            let configuration = URLSessionConfiguration.default
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 20
            configuration.httpMaximumConnectionsPerHost = 6
            KazumiNetworkPolicy.applyProxy(to: configuration)
            return configuration
        }

        let target = directory
        Task(priority: .utility) {
            KazumiImageLoader.prune(directory: target)
        }
    }

    // MARK: - 尺寸

    static func pixelSize(for size: CGSize) -> Int {
        let longest = max(size.width, size.height)
        guard longest > 0 else { return defaultPixelSize }
        let pixels = Int((longest * screenScale).rounded(.up))
        return min(max(pixels, 120), 1600)
    }

    private static func bucket(_ pixelSize: Int) -> Int {
        max(120, (pixelSize / 100) * 100)
    }

    private static func satisfies(_ entry: Entry, bucket: Int) -> Bool {
        entry.bucket + 100 >= bucket
    }

    // MARK: - 同步读内存

    func cachedImage(for url: String, pixelSize: Int) -> UIImage? {
        let key = Self.cacheKey(for: url)
        guard !key.isEmpty else { return nil }
        let bucket = Self.bucket(pixelSize)
        guard let entry = memory.object(forKey: key as NSString),
              Self.satisfies(entry, bucket: bucket)
        else { return nil }
        return entry.image
    }

    static func cacheKey(for url: String) -> String {
        normalizedURLString(url)
    }

    static func normalizedURLString(_ url: String) -> String {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasPrefix("//") { return "https:" + trimmed }
        if trimmed.hasPrefix("http://") {
            return "https://" + trimmed.dropFirst("http://".count)
        }
        return trimmed
    }

    // MARK: - 异步加载

    @discardableResult
    func load(_ url: String, pixelSize: Int = defaultPixelSize) async -> Bool {
        await load(url, pixelSize: pixelSize, highPriority: true)
    }

    @discardableResult
    func loadFromDisk(_ url: String, pixelSize: Int = defaultPixelSize) async -> Bool {
        let key = Self.cacheKey(for: url)
        guard !key.isEmpty else { return false }
        if cachedImage(for: url, pixelSize: pixelSize) != nil { return true }
        return await loadFromDisk(key: key, bucket: Self.bucket(pixelSize))
    }

    @discardableResult
    func loadSequentially(_ url: String, pixelSize: Int = defaultPixelSize) async -> Bool {
        let key = Self.cacheKey(for: url)
        guard !key.isEmpty else { return false }
        if cachedImage(for: url, pixelSize: pixelSize) != nil { return true }
        await fetch(key: key, bucket: Self.bucket(pixelSize), highPriority: false)
        return cachedImage(for: url, pixelSize: pixelSize) != nil
    }

    func cachedDiskData(for url: String) -> Data? {
        let key = Self.cacheKey(for: url)
        guard !key.isEmpty else { return nil }
        let name = Self.fileName(for: key)
        let candidates = [directory.appendingPathComponent(name)]
            + legacyDirectories.map { $0.appendingPathComponent(name) }
        for fileURL in candidates {
            if let data = try? Data(contentsOf: fileURL), !data.isEmpty {
                return data
            }
        }
        return nil
    }

    @discardableResult
    private func load(_ url: String, pixelSize: Int, highPriority: Bool) async -> Bool {
        let key = Self.cacheKey(for: url)
        guard !key.isEmpty else { return false }
        let bucket = Self.bucket(pixelSize)
        if cachedImage(for: url, pixelSize: pixelSize) != nil { return true }

        let box: InFlight = lock.withLock {
            if let existing = inFlight[key] { return existing }
            let created = InFlight(Task<Void, Never> { [weak self] in
                guard let self else { return }
                await self.fetch(key: key, bucket: bucket, highPriority: highPriority)
            })
            inFlight[key] = created
            return created
        }
        await box.task.value
        lock.withLock { if inFlight[key] === box { inFlight[key] = nil } }
        if cachedImage(for: url, pixelSize: pixelSize) != nil { return true }

        guard highPriority, memory.object(forKey: key as NSString) != nil else { return false }
        return await loadFromDisk(key: key, bucket: bucket)
    }

    private func isInFlight(_ key: String) -> Bool {
        lock.withLock { inFlight[key] != nil }
    }

    @discardableResult
    func prefetch(_ urls: [String], pixelSize: Int = defaultPixelSize) -> Task<Void, Never> {
        guard !urls.isEmpty else { return Task {} }
        let bucket = Self.bucket(pixelSize)
        return Task(priority: .utility) { [weak self] in
            guard let self else { return }
            for url in urls {
                if Task.isCancelled { return }
                let key = Self.cacheKey(for: url)
                guard !key.isEmpty else { continue }
                if self.cachedImage(for: url, pixelSize: pixelSize) != nil { continue }
                if self.isInFlight(key) { continue }
                while await self.gate.shouldHoldPrefetch() {
                    if Task.isCancelled { return }
                    try? await Task.sleep(for: .milliseconds(150))
                }
                if Task.isCancelled { return }
                if self.cachedImage(for: url, pixelSize: pixelSize) != nil || self.isInFlight(key) { continue }
                await self.fetch(key: key, bucket: bucket, highPriority: false)
            }
        }
    }

    private func fetch(key: String, bucket: Int, highPriority: Bool) async {
        if await loadFromDisk(key: key, bucket: bucket) { return }

        guard let logical = URL(string: key) else { return }
        let remote = BangumiImageRewriter.rewritten(logical)

        let attempts = highPriority ? 3 : 1
        for attempt in 0..<attempts {
            if !highPriority, Task.isCancelled { return }
            await gate.acquire(high: highPriority)
            let downloadedData: Data?
            let shouldRetry: Bool
            do {
                let (data, response) = try await session.data(from: remote)
                if let http = response as? HTTPURLResponse {
                    if (200...299).contains(http.statusCode) {
                        downloadedData = data
                        shouldRetry = false
                    } else if (400...499).contains(http.statusCode) {
                        downloadedData = nil
                        shouldRetry = false
                    } else {
                        downloadedData = nil
                        shouldRetry = true
                    }
                } else {
                    downloadedData = data
                    shouldRetry = false
                }
            } catch {
                downloadedData = nil
                shouldRetry = true
            }
            await gate.release()

            if let data = downloadedData {
                guard let image = await Self.decode(data, pixelSize: bucket) else { return }
                store(image, key: key, bucket: bucket)
                do {
                    try ensureDirectory()
                    let fileURL = directory.appendingPathComponent(Self.fileName(for: key))
                    try data.write(to: fileURL, options: .atomic)
                    schedulePruneIfNeeded()
                } catch {
                }
                return
            }
            guard shouldRetry, attempt < attempts - 1 else { return }
            try? await Task.sleep(for: .milliseconds(400 * (attempt + 1)))
        }
    }

    private func loadFromDisk(key: String, bucket: Int) async -> Bool {
        let name = Self.fileName(for: key)
        let targetDirectory = directory
        let candidates = [directory.appendingPathComponent(name)]
            + legacyDirectories.map { $0.appendingPathComponent(name) }
        let decoded: DecodeResult = {
            let canonical = candidates[0]
            let manager = FileManager.default
            for fileURL in candidates {
                guard let data = try? Data(contentsOf: fileURL) else { continue }
                if let image = Self.decodeSynchronously(data, pixelSize: bucket) {
                    if fileURL != canonical {
                        try? manager.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
                        try? manager.copyItem(at: fileURL, to: canonical)
                    } else if let modified = (try? manager.attributesOfItem(atPath: canonical.path)[.modificationDate]) as? Date,
                              Date().timeIntervalSince(modified) > 3_600 {
                        try? manager.setAttributes([.modificationDate: Date()], ofItemAtPath: canonical.path)
                    }
                    return DecodeResult(image: image)
                }
                try? manager.removeItem(at: fileURL)
            }
            return DecodeResult(image: nil)
        }()
        guard let image = decoded.image else { return false }
        store(image, key: key, bucket: bucket)
        return true
    }

    private func schedulePruneIfNeeded() {
        let count = pruneCounter.increment()
        guard count % 40 == 0 else { return }
        let target = directory
        Task(priority: .utility) {
            KazumiImageLoader.prune(directory: target)
        }
    }

    private func store(_ image: UIImage, key: String, bucket: Int) {
        let cacheKey = key as NSString
        if let existing = memory.object(forKey: cacheKey), existing.bucket > bucket {
            return
        }
        let scale = image.scale
        let cost = Int(image.size.width * image.size.height * scale * scale * 4)
        memory.setObject(Entry(image: image, bucket: bucket), forKey: cacheKey, cost: cost)
    }

    private static func decode(_ data: Data, pixelSize: Int) async -> UIImage? {
        decodeSynchronously(data, pixelSize: pixelSize)
    }

    private static func decodeSynchronously(_ data: Data, pixelSize: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, pixelSize),
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return UIImage(cgImage: cgImage)
        }
        if let cgImage = CGImageSourceCreateImageAtIndex(
            source,
            0,
            [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        ) {
            return UIImage(cgImage: cgImage)
        }
        return nil
    }

    private struct DecodeResult: @unchecked Sendable {
        var image: UIImage?
    }

    // MARK: - 诊断

    private func ensureDirectory() throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: - 维护

    func clear() {
        memory.removeAllObjects()
        let targets = [directory] + legacyDirectories
        Task(priority: .utility) {
            let manager = FileManager.default
            for target in targets {
                guard let files = try? manager.contentsOfDirectory(
                    at: target,
                    includingPropertiesForKeys: nil
                ) else { continue }
                for file in files {
                    try? manager.removeItem(at: file)
                }
            }
        }
    }

    func diskSizeInBytes() async -> Int {
        let targets = [directory] + legacyDirectories
        let manager = FileManager.default
        var total = 0
        for target in targets {
            guard let files = try? manager.contentsOfDirectory(
                at: target,
                includingPropertiesForKeys: [.fileSizeKey]
            ) else { continue }
            for file in files {
                total += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            }
        }
        return total
    }

    private static func prune(directory: URL) {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.contentAccessDateKey, .contentModificationDateKey, .fileSizeKey]
        guard let files = try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys
        ) else { return }

        var survivors: [(url: URL, date: Date, size: Int)] = []
        var total = 0

        for file in files {
            let values = try? file.resourceValues(forKeys: Set(keys))
            let modified = values?.contentModificationDate ?? .distantPast
            let accessed = values?.contentAccessDate ?? .distantPast
            let date = max(modified, accessed)
            let size = values?.fileSize ?? 0
            survivors.append((file, date, size))
            total += size
        }

        guard total > maxDiskBytes else { return }
        for entry in survivors.sorted(by: { $0.date < $1.date }) {
            guard total > maxDiskBytes else { break }
            try? manager.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    // MARK: - 并发闸门

    actor DownloadGate {
        private let limit: Int
        private var active = 0
        private var highWaiters: [CheckedContinuation<Void, Never>] = []
        private var lowWaiters: [CheckedContinuation<Void, Never>] = []

        init(limit: Int) {
            self.limit = limit
        }

        func shouldHoldPrefetch() -> Bool {
            !highWaiters.isEmpty || active >= limit
        }

        func acquire(high: Bool) async {
            if active < limit {
                active += 1
                return
            }
            await withCheckedContinuation { continuation in
                if high {
                    highWaiters.append(continuation)
                } else {
                    lowWaiters.append(continuation)
                }
            }
        }

        func release() {
            if !highWaiters.isEmpty {
                highWaiters.removeFirst().resume()
            } else if !lowWaiters.isEmpty {
                lowWaiters.removeFirst().resume()
            } else {
                active = max(0, active - 1)
            }
        }
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        func increment() -> Int {
            lock.withLock {
                value += 1
                return value
            }
        }
    }

    // MARK: - 文件名

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    private static func fileName(for key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        var bytes = [UInt8]()
        bytes.reserveCapacity(64)
        for byte in digest {
            bytes.append(hexDigits[Int(byte >> 4)])
            bytes.append(hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
