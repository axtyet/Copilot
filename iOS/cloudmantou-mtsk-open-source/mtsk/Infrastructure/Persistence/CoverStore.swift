//
//  CoverStore.swift
//  mtsk
//
//  Created by Codex on 2026/3/26.
//

import CryptoKit
import Foundation

/// 封面磁盘缓存策略（纯逻辑，可单测）：总量 LRU 上限 + TTL 惰性淘汰 +
/// 单图下载体积上限 + 失败负缓存簿记上限。量级参考经验证的同类实现
/// （Mihon 章节缓存 100MB、Nuke/Aidoku 磁盘硬上限），封面选 200MB：
/// 远高于正常书架占用，又不让聚合源封面无界吃掉设备空间。
/// 只借思路，不复制外部代码、不引新依赖。
enum CoverCachePolicy {
    static let maxDiskBytes: Int64 = 200 * 1024 * 1024
    /// 条目 TTL：90 天未使用（访问时间与修改时间取晚者）惰性淘汰，
    /// 活跃封面靠命中时刷新访问时间续命，不被误杀。
    static let entryTTL: TimeInterval = 90 * 24 * 60 * 60
    /// 单图下载上限：封面显示最大 hero/详情尺寸，10MB 已远超所需；
    /// 超限视为永久失败（重试同一 URL 只会再下同一张大图）。
    static let maxDownloadBytes = 10 * 1024 * 1024
    /// 失败负缓存簿记上限：防坏 URL 无界堆积内存字典。
    static let maxFailureEntries = 512

    struct Entry: Equatable {
        let path: String
        let size: Int64
        let modifiedAt: Date
        let accessedAt: Date
        var lastUsedAt: Date { max(modifiedAt, accessedAt) }
    }

    /// 体积判定：expectedContentLength 未知为 -1，不误杀；已知超限或
    /// 实收字节超限都拒绝。
    static func isOversized(byteCount: Int64, limit: Int = maxDownloadBytes) -> Bool {
        byteCount > Int64(limit)
    }

    static func isExpired(
        _ entry: Entry, now: Date, ttl: TimeInterval = entryTTL
    ) -> Bool {
        now.timeIntervalSince(entry.lastUsedAt) > ttl
    }

    /// 淘汰选择：先淘汰过期条目，再按最近最少使用（lastUsedAt 升序，
    /// 同刻大文件先走、路径兜底保证确定性）淘汰到上限的 90%，
    /// 留滞回避免每次下载都触发修剪。protectedPaths（刚写入的封面）
    /// 本轮不淘汰。
    static func evictionPaths(
        entries: [Entry],
        now: Date,
        maxBytes: Int64 = maxDiskBytes,
        ttl: TimeInterval = entryTTL,
        protectedPaths: Set<String> = []
    ) -> [String] {
        var evict: [String] = []
        var remaining: [Entry] = []
        for entry in entries {
            if !protectedPaths.contains(entry.path), isExpired(entry, now: now, ttl: ttl) {
                evict.append(entry.path)
            } else {
                remaining.append(entry)
            }
        }
        var total = remaining.reduce(Int64(0)) { $0 + $1.size }
        guard total > maxBytes else { return evict }
        let target = maxBytes * 9 / 10
        let lruFirst = remaining.sorted { lhs, rhs in
            if lhs.lastUsedAt != rhs.lastUsedAt { return lhs.lastUsedAt < rhs.lastUsedAt }
            if lhs.size != rhs.size { return lhs.size > rhs.size }
            return lhs.path < rhs.path
        }
        for entry in lruFirst where total > target {
            guard !protectedPaths.contains(entry.path) else { continue }
            evict.append(entry.path)
            total -= entry.size
        }
        return evict
    }

    /// 负缓存是否仍生效：未来失败时间超过容差视为时钟异常、不生效，
    /// 避免回拨把重试无限推迟。
    static func isFailureActive(failedAt: Date, ttl: TimeInterval, now: Date) -> Bool {
        let age = now.timeIntervalSince(failedAt)
        return age >= -60 && age < ttl
    }

    /// 失败簿记修剪：返回应删除的 key（已过期 + 超容时最旧的）。
    static func prunedFailureKeys(
        entries: [(key: String, at: Date, ttl: TimeInterval)],
        now: Date,
        capacity: Int = maxFailureEntries
    ) -> Set<String> {
        var remove = Set<String>()
        var alive: [(key: String, at: Date, ttl: TimeInterval)] = []
        for entry in entries {
            if isFailureActive(failedAt: entry.at, ttl: entry.ttl, now: now) {
                alive.append(entry)
            } else {
                remove.insert(entry.key)
            }
        }
        if alive.count > capacity {
            let oldestFirst = alive.sorted {
                $0.at != $1.at ? $0.at < $1.at : $0.key < $1.key
            }
            for entry in oldestFirst.prefix(alive.count - capacity) {
                remove.insert(entry.key)
            }
        }
        return remove
    }
}

actor CoverStore {
    typealias DataTransformer = (Data) async -> Data?

    private let fileManager: FileManager
    private let directoryURL: URL
    private let session: URLSession
    private enum DownloadOutcome: Sendable {
        case stored(String)
        /// HTTP 4xx/5xx or a non-image body: retrying soon will not help.
        case permanentFailure
        /// Timeout, offline or connection reset: worth retrying shortly.
        case transientFailure
    }

    /// 一次共享下载及其等待者集合。等待者取消只移除自己；只有没有任何有效等待者时才取消共享任务。
    private final class InFlightDownload: @unchecked Sendable {
        let task: Task<DownloadOutcome, Never>
        private let lock = NSLock()
        private var waiters: Set<UUID>
        private var abandoned = false

        init(task: Task<DownloadOutcome, Never>, waiterID: UUID) {
            self.task = task
            self.waiters = [waiterID]
        }

        func addWaiter(_ id: UUID) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !abandoned else { return false }
            waiters.insert(id)
            return true
        }

        /// 返回 true 表示已无有效等待者，调用方应取消共享任务。
        func removeWaiter(_ id: UUID, cancelIfEmpty: Bool) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard waiters.remove(id) != nil else { return false }
            guard cancelIfEmpty, waiters.isEmpty else { return false }
            abandoned = true
            return true
        }

        var waiterCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return waiters.count
        }
    }

    private var inFlightDownloads: [String: InFlightDownload] = [:]
    private var failedDownloadTimes: [String: (at: Date, ttl: TimeInterval)] = [:]
    /// 解码失败的缓存文件路径 → 失败时刻：坏文件已删除，TTL 内不重下
    /// 同一 URL（防坏图反复下载/解码），过期后允许重下（站点可能已修复）。
    private var decodeFailedTimes: [String: Date] = [:]
    private let permanentFailureTTL: TimeInterval = 600
    private let transientFailureTTL: TimeInterval = 20
    private let requestTimeout: TimeInterval = 20
    private let maxDiskBytes: Int64
    private let entryTTL: TimeInterval
    private let maxDownloadBytes: Int
    private var lastPruneAt: Date?
    private var pruneTask: Task<Void, Never>?

    init(
        fileManager: FileManager = .default,
        directoryURL: URL? = nil,
        session: URLSession = .shared,
        maxDiskBytes: Int64 = CoverCachePolicy.maxDiskBytes,
        entryTTL: TimeInterval = CoverCachePolicy.entryTTL,
        maxDownloadBytes: Int = CoverCachePolicy.maxDownloadBytes
    ) {
        self.fileManager = fileManager
        self.session = session
        self.maxDiskBytes = max(1, maxDiskBytes)
        self.entryTTL = max(0, entryTTL)
        self.maxDownloadBytes = max(1, maxDownloadBytes)
        let coverDirectory: URL
        if let directoryURL {
            coverDirectory = directoryURL
        } else {
            let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            let root = base.appendingPathComponent("mtsk", isDirectory: true)
            coverDirectory = root.appendingPathComponent("cover-cache", isDirectory: true)
        }
        try? fileManager.createDirectory(at: coverDirectory, withIntermediateDirectories: true)
        self.directoryURL = coverDirectory
    }

    func cachedPath(forRemoteURL remoteURLString: String?, cacheKeySalt: String? = nil) -> String? {
        guard let remoteURLString = normalizedRemoteURLString(remoteURLString) else { return nil }
        var localURL = localFileURL(forRemoteURLString: remoteURLString, cacheKeySalt: cacheKeySalt)
        guard let values = try? localURL.resourceValues(forKeys: [
            .fileSizeKey, .contentModificationDateKey, .contentAccessDateKey
        ]), let size = values.fileSize else {
            return nil
        }
        let now = Date()
        let entry = CoverCachePolicy.Entry(
            path: localURL.path,
            size: Int64(size),
            modifiedAt: values.contentModificationDate ?? .distantPast,
            accessedAt: values.contentAccessDate ?? values.contentModificationDate ?? .distantPast
        )
        // 惰性淘汰：过期或历史遗留的超限大文件直接删，调用方走重下路径。
        if CoverCachePolicy.isOversized(byteCount: entry.size, limit: maxDownloadBytes)
            || CoverCachePolicy.isExpired(entry, now: now, ttl: entryTTL) {
            try? fileManager.removeItem(at: localURL)
            return nil
        }
        // 命中续命：访问时间超过一天才刷新（节流元数据写），
        // LRU/TTL 以最近使用为准，活跃封面不被淘汰。改 atime 不改 mtime，
        // 不触发解码缓存的 revision 失效。
        if now.timeIntervalSince(entry.accessedAt) > 24 * 60 * 60 {
            var touch = URLResourceValues()
            touch.contentAccessDate = now
            try? localURL.setResourceValues(touch)
        }
        return localURL.path
    }

    /// 解码失败的缓存文件处置：删除坏文件 + 负缓存该路径一段 TTL，
    /// TTL 内同 URL 不重下（防坏图反复下载/解码），过期允许重下。
    /// 文件已不存在（并发淘汰/瞬时 IO）不记负缓存，立即允许重下；
    /// 非本缓存目录的路径（本地书/自选封面）永不删除。
    func discardUndecodableCover(atPath path: String) {
        let directoryPath = directoryURL.path.hasSuffix("/")
            ? directoryURL.path : directoryURL.path + "/"
        guard path.hasPrefix(directoryPath),
              fileManager.fileExists(atPath: path) else { return }
        try? fileManager.removeItem(atPath: path)
        decodeFailedTimes[path] = Date()
        pruneFailureBookkeeping()
    }

    private func isDecodeFailed(path: String, now: Date = Date()) -> Bool {
        guard let failedAt = decodeFailedTimes[path] else { return false }
        guard CoverCachePolicy.isFailureActive(
            failedAt: failedAt, ttl: permanentFailureTTL, now: now
        ) else {
            decodeFailedTimes[path] = nil
            return false
        }
        return true
    }

    /// 失败簿记统一修剪：过期条目与超容最旧条目一并清，字典不无界增长。
    private func pruneFailureBookkeeping(now: Date = Date()) {
        let downloadPrune = CoverCachePolicy.prunedFailureKeys(
            entries: failedDownloadTimes.map { (key: $0.key, at: $0.value.at, ttl: $0.value.ttl) },
            now: now
        )
        for key in downloadPrune { failedDownloadTimes[key] = nil }
        let decodePrune = CoverCachePolicy.prunedFailureKeys(
            entries: decodeFailedTimes.map { (key: $0.key, at: $0.value, ttl: permanentFailureTTL) },
            now: now
        )
        for key in decodePrune { decodeFailedTimes[key] = nil }
    }

    private func recordFailure(requestKey: String, ttl: TimeInterval) {
        failedDownloadTimes[requestKey] = (Date(), ttl)
        pruneFailureBookkeeping()
    }

    func cacheCoverIfNeeded(
        remoteURLString: String?,
        cacheKeySalt: String? = nil,
        requestHeaders: [String: String] = [:],
        dataTransformer: DataTransformer? = nil
    ) async -> String? {
        guard !Task.isCancelled else { return nil }
        guard let remoteURLString = normalizedRemoteURLString(remoteURLString) else { return nil }
        if let existing = cachedPath(forRemoteURL: remoteURLString, cacheKeySalt: cacheKeySalt) {
            return existing
        }
        schedulePruneIfNeeded(protectedPath: nil)
        guard let remoteURL = URL(string: remoteURLString) else { return nil }
        let requestKey = coverRequestKey(remoteURLString: remoteURLString, cacheKeySalt: cacheKeySalt)
        guard !isRecentlyFailed(requestKey) else {
            return nil
        }
        // 刚因解码失败被删的坏图：负缓存期内不重下，过期再给机会。
        let localPath = localFileURL(
            forRemoteURLString: remoteURLString, cacheKeySalt: cacheKeySalt
        ).path
        guard !isDecodeFailed(path: localPath) else {
            return nil
        }
        let waiterID = UUID()
        let inFlight: InFlightDownload
        if let existing = inFlightDownloads[requestKey], existing.addWaiter(waiterID) {
            inFlight = existing
        } else {
            let task = Task { [remoteURL, remoteURLString, cacheKeySalt, requestHeaders, dataTransformer] in
                await self.downloadAndCacheCover(
                    remoteURL: remoteURL,
                    remoteURLString: remoteURLString,
                    cacheKeySalt: cacheKeySalt,
                    requestHeaders: requestHeaders,
                    dataTransformer: dataTransformer
                )
            }
            inFlight = InFlightDownload(task: task, waiterID: waiterID)
            inFlightDownloads[requestKey] = inFlight
        }
        let outcome = await withTaskCancellationHandler {
            await inFlight.task.value
        } onCancel: {
            // 每个等待者的取消只移除自己；仍有其他等待者时共享下载继续完成。
            if inFlight.removeWaiter(waiterID, cancelIfEmpty: true) {
                inFlight.task.cancel()
            }
        }
        inFlight.removeWaiter(waiterID, cancelIfEmpty: false)
        if inFlightDownloads[requestKey] === inFlight, inFlight.waiterCount == 0 {
            inFlightDownloads[requestKey] = nil
        }
        // 调用方取消不算下载失败：不写失败 TTL，直接返回 nil。
        if Task.isCancelled { return nil }
        switch outcome {
        case .stored(let path):
            failedDownloadTimes[requestKey] = nil
            decodeFailedTimes[path] = nil
            return path
        case .permanentFailure:
            recordFailure(requestKey: requestKey, ttl: permanentFailureTTL)
            return nil
        case .transientFailure:
            recordFailure(requestKey: requestKey, ttl: transientFailureTTL)
            return nil
        }
    }

    private func downloadAndCacheCover(
        remoteURL: URL,
        remoteURLString: String,
        cacheKeySalt: String?,
        requestHeaders: [String: String],
        dataTransformer: DataTransformer?
    ) async -> DownloadOutcome {
        let primary = await downloadCoverAttempt(
            url: remoteURL,
            originalRemoteURLString: remoteURLString,
            cacheKeySalt: cacheKeySalt,
            requestHeaders: requestHeaders,
            dataTransformer: dataTransformer
        )
        if case .stored = primary { return primary }
        // 封面经 images.weserv.nl 等代理失败时，回退直连原图重试一次。
        if let directString = CoverRequestReference.directImageURL(from: remoteURLString),
           let directURL = URL(string: directString), directURL != remoteURL {
            return await downloadCoverAttempt(
                url: directURL,
                originalRemoteURLString: remoteURLString,
                cacheKeySalt: cacheKeySalt,
                requestHeaders: requestHeaders,
                dataTransformer: dataTransformer
            )
        }
        return primary
    }

    private func downloadCoverAttempt(
        url: URL,
        originalRemoteURLString: String,
        cacheKeySalt: String?,
        requestHeaders: [String: String],
        dataTransformer: DataTransformer?
    ) async -> DownloadOutcome {
        if Task.isCancelled { return .transientFailure }
        var request = URLRequest(url: url)
        request.timeoutInterval = requestTimeout
        // 代理是第三方：不要把书源的 Authorization / Cookie / Referer 发给它。
        let headers = CoverRequestReference.headersForRequest(requestHeaders, url: url)
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        do {
            // 流式限体积下载（复用 WebDAV/Contributor 的 bytes + 上限模式）：
            // Content-Length 已知超限直接拒，实收超限中途截断，
            // 不把无界大图先整包读进内存再判。
            let (bytes, response) = try await session.bytes(for: request)
            if Task.isCancelled { return .transientFailure }
            if let http = response as? HTTPURLResponse,
               !(200 ... 299).contains(http.statusCode) {
                // 5xx 多为站点瞬时抖动，短时间后值得再试；4xx 通常是防盗链/不存在。
                return http.statusCode >= 500 ? .transientFailure : .permanentFailure
            }
            if CoverCachePolicy.isOversized(
                byteCount: response.expectedContentLength, limit: maxDownloadBytes
            ) {
                return .permanentFailure
            }
            var data = Data()
            if response.expectedContentLength > 0 {
                data.reserveCapacity(min(Int(response.expectedContentLength), maxDownloadBytes))
            }
            for try await byte in bytes {
                if data.count >= maxDownloadBytes {
                    return .permanentFailure
                }
                data.append(byte)
            }
            if Task.isCancelled { return .transientFailure }
            guard !data.isEmpty else { return .permanentFailure }

            let imageData: Data
            if let dataTransformer {
                guard let transformed = await dataTransformer(data), !transformed.isEmpty,
                      !CoverCachePolicy.isOversized(
                          byteCount: Int64(transformed.count), limit: maxDownloadBytes
                      ) else {
                    return .permanentFailure
                }
                imageData = transformed
            } else {
                // 部分图片 CDN（例如拷贝漫画的 s*.mangafunb.fun 节点）把 JPEG/PNG 以
                // `binary/octet-stream` 下发，Content-Type 不可信：不是 image/* 时用文件头
                // 确认确实是图片，避免把 HTML 错误页写进封面缓存，同时不再误杀这类封面。
                if let mimeType = response.mimeType?.lowercased(),
                   !mimeType.hasPrefix("image/"),
                   !Self.looksLikeImageData(data) {
                    return .permanentFailure
                }
                imageData = data
            }

            let localURL = localFileURL(
                forRemoteURLString: originalRemoteURLString,
                cacheKeySalt: cacheKeySalt
            )
            try imageData.write(to: localURL, options: [.atomic])
            schedulePruneIfNeeded(protectedPath: localURL.path)
            return .stored(localURL.path)
        } catch {
            return .transientFailure
        }
    }

    /// 按文件头判断字节是否像图片（JPEG / PNG / GIF / WebP / BMP / TIFF / HEIC·AVIF 等 `ftyp` 容器）。
    /// 只用于 Content-Type 不是 `image/*` 时兜底放行，最终仍由图片解码器校验。
    static func looksLikeImageData(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(16))
        guard bytes.count >= 4 else { return false }
        if bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF { return true } // JPEG
        if bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 { return true } // PNG
        if bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38 { return true } // GIF
        if bytes[0] == 0x42, bytes[1] == 0x4D { return true } // BMP
        if bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes.count >= 12,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 { return true } // WebP
        if bytes[0] == 0x49, bytes[1] == 0x49, bytes[2] == 0x2A, bytes[3] == 0x00 { return true } // TIFF LE
        if bytes[0] == 0x4D, bytes[1] == 0x4D, bytes[2] == 0x00, bytes[3] == 0x2A { return true } // TIFF BE
        if bytes.count >= 12,
           bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 { return true } // HEIC / AVIF
        return false
    }

    private func coverRequestKey(remoteURLString: String, cacheKeySalt: String?) -> String {
        [remoteURLString, cacheKeySalt ?? ""].joined(separator: "|")
    }

    private func isRecentlyFailed(_ requestKey: String, now: Date = Date()) -> Bool {
        guard let failure = failedDownloadTimes[requestKey] else {
            return false
        }
        guard CoverCachePolicy.isFailureActive(
            failedAt: failure.at, ttl: failure.ttl, now: now
        ) else {
            failedDownloadTimes[requestKey] = nil
            return false
        }
        return true
    }

    // MARK: - 磁盘上限修剪（LRU + TTL，惰性触发）

    /// 修剪调度：下载/写入路径顺手触发，5 分钟节流 + 单飞，
    /// 扫描在后台任务做，不堵 actor 上的封面请求。
    private func schedulePruneIfNeeded(protectedPath: String?) {
        let now = Date()
        if let lastPruneAt, now.timeIntervalSince(lastPruneAt) < 300 { return }
        guard pruneTask == nil else { return }
        lastPruneAt = now
        pruneTask = Task { [weak self] in
            await self?.performPrune(protectedPaths: protectedPath.map { [$0] } ?? [])
            await self?.clearPruneTask()
        }
    }

    private func clearPruneTask() {
        pruneTask = nil
    }

    /// 立即修剪（单测与手动维护入口）：过期条目 + 超总量 LRU 淘汰。
    func pruneCacheNow() async {
        lastPruneAt = Date()
        await performPrune(protectedPaths: [])
    }

    private func performPrune(protectedPaths: Set<String>) async {
        let directoryURL = self.directoryURL
        let entries = await Task.detached(priority: .utility) {
            Self.scanEntries(directoryURL: directoryURL)
        }.value
        let evict = CoverCachePolicy.evictionPaths(
            entries: entries, now: Date(),
            maxBytes: maxDiskBytes, ttl: entryTTL,
            protectedPaths: protectedPaths
        )
        for path in evict {
            try? fileManager.removeItem(atPath: path)
        }
    }

    private nonisolated static func scanEntries(directoryURL: URL) -> [CoverCachePolicy.Entry] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [
                .fileSizeKey, .contentModificationDateKey, .contentAccessDateKey, .isRegularFileKey
            ],
            options: [.skipsHiddenFiles]
        )) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: [
                .fileSizeKey, .contentModificationDateKey, .contentAccessDateKey, .isRegularFileKey
            ]), values.isRegularFile == true, let size = values.fileSize else { return nil }
            return CoverCachePolicy.Entry(
                path: url.path,
                size: Int64(size),
                modifiedAt: values.contentModificationDate ?? .distantPast,
                accessedAt: values.contentAccessDate
                    ?? values.contentModificationDate ?? .distantPast
            )
        }
    }

    func cacheFileCount() -> Int {
        Self.scanEntries(directoryURL: directoryURL).count
    }

    func cacheSizeInBytes() -> Int64 {
        Self.scanEntries(directoryURL: directoryURL).reduce(Int64(0)) { $0 + $1.size }
    }

    func clearCache() throws {
        let urls = try fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        for url in urls {
            try? fileManager.removeItem(at: url)
        }
        // 用户主动清缓存后允许立即重下，不被失败负缓存继续挡住。
        failedDownloadTimes.removeAll()
        decodeFailedTimes.removeAll()
    }

    private func normalizedRemoteURLString(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return raw
    }

    private func localFileURL(forRemoteURLString remoteURLString: String, cacheKeySalt: String?) -> URL {
        let cacheKey = [remoteURLString, cacheKeySalt ?? ""].joined(separator: "|")
        let digest = SHA256.hash(data: Data(cacheKey.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let safeExtension = safeExtension(remoteURLString: remoteURLString)
        return directoryURL.appendingPathComponent("\(hex).\(safeExtension)")
    }

    private func safeExtension(remoteURLString: String) -> String {
        if let ext = URL(string: remoteURLString)?.pathExtension.lowercased(),
           ["jpg", "jpeg", "png", "webp", "gif", "bmp"].contains(ext) {
            return ext
        }
        return "img"
    }
}
