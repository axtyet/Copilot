import CryptoKit
import Foundation

final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    private var handlers: [UUID: @Sendable () -> Void] = [:]

    func cancel() {
        let callbacks: [@Sendable () -> Void]
        lock.lock()
        value = true
        callbacks = Array(handlers.values)
        handlers.removeAll()
        lock.unlock()
        for callback in callbacks {
            callback()
        }
    }

    @discardableResult
    func addCancelHandler(_ handler: @escaping @Sendable () -> Void) -> UUID {
        let token = UUID()
        var fireImmediately = false
        lock.lock()
        if value {
            fireImmediately = true
        } else {
            handlers[token] = handler
        }
        lock.unlock()
        if fireImmediately {
            handler()
        }
        return token
    }

    func removeCancelHandler(_ token: UUID) {
        lock.lock()
        handlers.removeValue(forKey: token)
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

struct DownloadProgress: Sendable {
    var receivedBytes: Int64
    var totalBytes: Int64
    var fraction: Double
    var totalSegments: Int? = nil
}

enum DownloadEngineError: LocalizedError, Equatable {
    case badStatus(Int)
    case notMedia
    case emptyPlaylist
    case emptyAudioPlaylist
    case encrypted
    case byteRangeMismatch
    case cancelled
    case diskFull

    var errorDescription: String? {
        switch self {
        case .badStatus(let code): String(localized: "服务器返回 \(String(describing: code))")
        case .notMedia: String(localized: "这个地址不是视频，可能规则给错了")
        case .emptyPlaylist: String(localized: "播放列表是空的")
        case .emptyAudioPlaylist: String(localized: "这一集的音轨是空的，下不了")
        case .encrypted: String(localized: "这一集是加密的，下不了")
        case .byteRangeMismatch: String(localized: "服务器返回的分段和列表对不上")
        case .cancelled: String(localized: "已取消")
        case .diskFull: String(localized: "存储空间不够")
        }
    }
}

final class DownloadEngine: Sendable {
    private let maxRetries = 3
    private static let retryBackoffDelays: [Duration] = [
        .milliseconds(500),
        .milliseconds(1500),
        .milliseconds(3000)
    ]

    private let cookieForURL: (@Sendable (URL) -> String?)?

    init(cookieForURL: (@Sendable (URL) -> String?)? = nil) {
        self.cookieForURL = cookieForURL
    }

    private func applyCookie(
        to request: inout URLRequest,
        url: URL,
        cookieForURL: (@Sendable (URL) -> String?)?
    ) {
        guard let cookie = (cookieForURL ?? self.cookieForURL)?(url), !cookie.isEmpty else { return }
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
    }

    func download(
        mediaURL: String,
        referer: String?,
        userAgent: String?,
        cookieForURL: (@Sendable (URL) -> String?)? = nil,
        to directory: URL,
        baseName: String,
        segmentConcurrency: Int,
        cancellation: CancellationFlag,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> URL {
        let url: URL
        if mediaURL.hasPrefix("/"), !mediaURL.hasPrefix("//") {
            url = URL(filePath: mediaURL)
        } else if let remoteURL = URL(string: mediaURL) {
            url = remoteURL
        } else {
            throw DownloadEngineError.notMedia
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let cookieProvider = cookieForURL ?? self.cookieForURL

        let probe = try await probeKind(
            url,
            referer: referer,
            userAgent: userAgent,
            cookieForURL: cookieProvider,
            cancellation: cancellation
        )
        if cancellation.isCancelled { throw DownloadEngineError.cancelled }

        switch probe.kind {
        case .hls(let playlistURL):
            return try await downloadHLS(
                playlistURL: playlistURL,
                prefetchedText: probe.isComplete ? probe.prefixText : nil,
                referer: referer,
                userAgent: userAgent,
                cookieForURL: cookieProvider,
                to: directory,
                baseName: baseName,
                segmentConcurrency: segmentConcurrency,
                cancellation: cancellation,
                onProgress: onProgress
            )
        case .file(let resolvedURL, let expectedBytes):
            return try await downloadFile(
                resolvedURL,
                expectedBytes: expectedBytes,
                referer: referer,
                userAgent: userAgent,
                cookieForURL: cookieProvider,
                to: directory,
                baseName: baseName,
                cancellation: cancellation,
                onProgress: onProgress
            )
        }
    }

    // MARK: - 探类型

    private enum ProbeKind: Sendable {
        case hls(URL)
        case file(URL, Int64)
    }

    private struct Probe: Sendable {
        var kind: ProbeKind
        var prefixText: String
        var isComplete: Bool
    }

    private func probeKind(
        _ url: URL,
        referer: String?,
        userAgent: String?,
        cookieForURL: (@Sendable (URL) -> String?)?,
        cancellation: CancellationFlag
    ) async throws -> Probe {
        if url.isFileURL {
            return Probe(kind: .hls(url), prefixText: "", isComplete: false)
        }
        var request = URLRequest(url: url)
        request.setValue("bytes=0-2047", forHTTPHeaderField: "Range")
        apply(headers: request, referer: referer, userAgent: userAgent)
        if let referer, !referer.isEmpty { request.setValue(referer, forHTTPHeaderField: "Referer") }
        if let userAgent, !userAgent.isEmpty { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        applyCookie(to: &request, url: url, cookieForURL: cookieForURL)

        let finalRequest = request
        let currentSession = session
        return try await Self.runCancellable(cancellation: cancellation) {
            var prefix = Data()
            let (bytes, response) = try await currentSession.bytes(for: finalRequest)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw DownloadEngineError.badStatus(http.statusCode)
            }
            for try await byte in bytes {
                if cancellation.isCancelled || Task.isCancelled {
                    throw DownloadEngineError.cancelled
                }
                prefix.append(byte)
                if prefix.count >= 2048 { break }
            }
            let http = response as? HTTPURLResponse
            let finalURL = http?.url ?? url
            let text = String(data: prefix, encoding: .utf8) ?? ""
            let isTruncated206: Bool
            if http?.statusCode == 206 {
                let total = Self.totalContentBytes(from: http)
                isTruncated206 = total <= 0 || Int64(prefix.count) < total
            } else {
                isTruncated206 = false
            }
            let isComplete = prefix.count < 2048 && !isTruncated206 && !text.isEmpty
            let contentType = (http?.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            let looksHLS = text.hasPrefix("#EXTM3U")
                || finalURL.path.contains(".m3u8")
                || url.absoluteString.contains(".m3u8")
                || contentType.contains("mpegurl")
            if looksHLS {
                return Probe(kind: .hls(finalURL), prefixText: text, isComplete: isComplete)
            }
            return Probe(
                kind: .file(finalURL, Self.totalContentBytes(from: http)),
                prefixText: text,
                isComplete: isComplete
            )
        }
    }

    fileprivate static func totalContentBytes(from response: HTTPURLResponse?) -> Int64 {
        guard let response else { return -1 }
        if response.statusCode == 206 {
            guard let rangeHeader = response.value(forHTTPHeaderField: "Content-Range"),
                  let slash = rangeHeader.lastIndex(of: "/") else {
                return -1
            }
            let totalPart = rangeHeader[rangeHeader.index(after: slash)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let total = Int64(totalPart), total > 0 {
                return total
            }
            return -1
        }
        return response.expectedContentLength > 0 ? response.expectedContentLength : -1
    }

    // MARK: - HLS

    private func downloadHLS(
        playlistURL: URL,
        prefetchedText: String? = nil,
        referer: String?,
        userAgent: String?,
        cookieForURL: (@Sendable (URL) -> String?)?,
        to directory: URL,
        baseName: String,
        segmentConcurrency: Int,
        cancellation: CancellationFlag,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> URL {
        var text: String
        if let prefetchedText, !prefetchedText.isEmpty {
            text = prefetchedText
        } else {
            text = try await fetchText(
                playlistURL,
                referer: referer,
                userAgent: userAgent,
                cookieForURL: cookieForURL,
                cancellation: cancellation
            )
        }
        var videoText = text
        var videoBaseURL = playlistURL
        var bandwidth = 0
        var audioURL: URL?

        if text.contains("#EXT-X-STREAM-INF") {
            let master = HLSPlaylist.parseMasterPlaylist(from: text, baseURL: playlistURL)
            guard let variant = master.bestVariant else {
                throw DownloadEngineError.emptyPlaylist
            }
            videoText = try await fetchText(
                variant.url,
                referer: referer,
                userAgent: userAgent,
                cookieForURL: cookieForURL,
                cancellation: cancellation
            )
            videoBaseURL = variant.url
            bandwidth = variant.bandwidth
            audioURL = master.audioURL(forGroup: variant.audioGroup)
        }

        if cancellation.isCancelled { throw DownloadEngineError.cancelled }

        let videoPlan = try HLSPlaylist.localPlan(from: videoText, baseURL: videoBaseURL, prefix: baseName)
        guard !videoPlan.segmentURLs.isEmpty else { throw DownloadEngineError.emptyPlaylist }

        var audioPlan: HLSPlaylist.LocalPlan?
        if let audioURL {
            let audioText = try await fetchText(
                audioURL,
                referer: referer,
                userAgent: userAgent,
                cookieForURL: cookieForURL,
                cancellation: cancellation
            )
            if cancellation.isCancelled { throw DownloadEngineError.cancelled }
            let plan = try HLSPlaylist.localPlan(
                from: audioText,
                baseURL: audioURL,
                prefix: "\(baseName)-audio"
            )
            guard !plan.segmentURLs.isEmpty else { throw DownloadEngineError.emptyAudioPlaylist }
            audioPlan = plan
        }

        var plans = [videoPlan]
        if let audioPlan { plans.append(audioPlan) }

        var existingSizes: [String: Int64] = [:]
        if let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey]
        ) {
            for entry in entries {
                if let size = (try? entry.resourceValues(forKeys: [.fileSizeKey]).fileSize), size > 0 {
                    existingSizes[entry.lastPathComponent] = Int64(size)
                }
            }
        }

        var receivedBytes: Int64 = 0
        for plan in plans {
            for initSegment in plan.initSegments {
                let name = initSegment.fileName
                if let existingSize = existingSizes[name], existingSize > 0,
                   initSegment.byteRange.map({ existingSize == $0.length }) ?? true {
                    receivedBytes += existingSize
                    continue
                }
                let target = directory.appending(path: name)
                let downloadedInitSize = try await fetchSegmentToFile(
                    initSegment.url,
                    referer: referer,
                    userAgent: userAgent,
                    cookieForURL: cookieForURL,
                    byteRange: initSegment.byteRange,
                    target: target,
                    cancellation: cancellation
                )
                if downloadedInitSize > 0 {
                    receivedBytes += downloadedInitSize
                }
            }
        }

        var segmentURLs: [URL] = []
        var segmentNames: [String] = []
        var segmentRanges: [HLSByteRange?] = []
        for plan in plans {
            segmentURLs.append(contentsOf: plan.segmentURLs)
            segmentNames.append(contentsOf: plan.segmentFileNames)
            segmentRanges.append(contentsOf: plan.segmentByteRanges)
        }

        let total = segmentURLs.count
        var existingNames = Set<String>()
        for index in segmentNames.indices {
            let name = segmentNames[index]
            guard let size = existingSizes[name], size > 0 else { continue }
            if let range = segmentRanges[index], size != range.length { continue }
            existingNames.insert(name)
            receivedBytes += size
        }
        var completed = existingNames.count
        if !existingNames.isEmpty, total > 0 {
            onProgress(DownloadProgress(
                receivedBytes: receivedBytes,
                totalBytes: 0,
                fraction: Double(completed) / Double(total),
                totalSegments: total
            ))
        }

        var pendingIndices: [Int] = []
        for index in segmentURLs.indices where !existingNames.contains(segmentNames[index]) {
            pendingIndices.append(index)
        }

        let limit = max(1, segmentConcurrency)
        var lastProgressUptime: TimeInterval = !existingNames.isEmpty ? ProcessInfo.processInfo.systemUptime : 0
        try await withThrowingTaskGroup(of: Int64.self) { group in
            var iterator = pendingIndices.makeIterator()
            var running = 0

            func addNext() -> Bool {
                guard let index = iterator.next() else { return false }
                let segmentURL = segmentURLs[index]
                let name = segmentNames[index]
                let byteRange = segmentRanges[index]
                let target = directory.appending(path: name)
                group.addTask {
                    if cancellation.isCancelled { throw DownloadEngineError.cancelled }
                    return try await self.fetchSegmentToFile(
                        segmentURL,
                        referer: referer,
                        userAgent: userAgent,
                        cookieForURL: cookieForURL,
                        byteRange: byteRange,
                        target: target,
                        cancellation: cancellation
                    )
                }
                running += 1
                return true
            }

            for _ in 0..<limit where addNext() {}

            while running > 0 {
                let bytes = try await group.next() ?? 0
                running -= 1
                receivedBytes += bytes
                completed += 1
                let now = ProcessInfo.processInfo.systemUptime
                let isLastSegment = completed >= total
                if isLastSegment || now - lastProgressUptime >= 0.25 {
                    lastProgressUptime = now
                    onProgress(DownloadProgress(
                        receivedBytes: receivedBytes,
                        totalBytes: 0,
                        fraction: total > 0 ? min(1, Double(completed) / Double(total)) : 0,
                        totalSegments: total > 0 ? total : nil
                    ))
                }
                if cancellation.isCancelled { throw DownloadEngineError.cancelled }
                _ = addNext()
            }
        }

        let outputURL = directory.appending(path: "\(baseName).m3u8")
        if let audioPlan {
            let videoPlaylistName = "\(baseName)-video.m3u8"
            let audioPlaylistName = "\(baseName)-audio.m3u8"
            try videoPlan.render().write(
                to: directory.appending(path: videoPlaylistName),
                atomically: true,
                encoding: .utf8
            )
            try audioPlan.render().write(
                to: directory.appending(path: audioPlaylistName),
                atomically: true,
                encoding: .utf8
            )
            let masterText = HLSPlaylist.buildLocalMasterPlaylist(
                bandwidth: bandwidth,
                videoURI: videoPlaylistName,
                audioURI: audioPlaylistName
            )
            try masterText.write(to: outputURL, atomically: true, encoding: .utf8)
        } else {
            try videoPlan.render().write(to: outputURL, atomically: true, encoding: .utf8)
        }
        return outputURL
    }

    // MARK: - 直链

    private func downloadFile(
        _ url: URL,
        expectedBytes: Int64,
        referer: String?,
        userAgent: String?,
        cookieForURL: (@Sendable (URL) -> String?)?,
        to directory: URL,
        baseName: String,
        cancellation: CancellationFlag,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> URL {
        let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension
        let target = directory.appending(path: "\(baseName).\(ext)")
        let resumeURL = directory.appending(path: "\(baseName).\(ext).resume")

        if let size = try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int64,
           expectedBytes > 0, size == expectedBytes {
            try? FileManager.default.removeItem(at: resumeURL)
            return target
        }

        var resumeData = try? Data(contentsOf: resumeURL)
        var attempt = 0
        while true {
            if cancellation.isCancelled || Task.isCancelled {
                throw DownloadEngineError.cancelled
            }
            do {
                try await fetchToFile(
                    url,
                    referer: referer,
                    userAgent: userAgent,
                    cookieForURL: cookieForURL,
                    target: target,
                    cancellation: cancellation,
                    expectedBytes: expectedBytes,
                    resumeData: resumeData,
                    resumeSaveURL: resumeURL,
                    onProgress: onProgress
                )
                try? FileManager.default.removeItem(at: resumeURL)
                return target
            } catch let error as DownloadEngineError where error == .cancelled {
                throw error
            } catch {
                if let extracted = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data,
                   !extracted.isEmpty {
                    resumeData = extracted
                    try? extracted.write(to: resumeURL, options: .atomic)
                } else if resumeData != nil {
                    resumeData = nil
                    try? FileManager.default.removeItem(at: resumeURL)
                }
                attempt += 1
                if attempt >= maxRetries || cancellation.isCancelled || Task.isCancelled {
                    throw error
                }
                try await sleepBeforeRetry(attempt: attempt - 1, cancellation: cancellation)
            }
        }
    }

    // MARK: - 单个文件

    private func fetchToFile(
        _ url: URL,
        referer: String?,
        userAgent: String?,
        cookieForURL: (@Sendable (URL) -> String?)?,
        target: URL,
        cancellation: CancellationFlag,
        expectedBytes: Int64 = -1,
        resumeData: Data? = nil,
        resumeSaveURL: URL? = nil,
        onProgress: (@Sendable (DownloadProgress) -> Void)? = nil
    ) async throws {
        var request = URLRequest(url: url)
        apply(headers: request, referer: referer, userAgent: userAgent)
        if let referer, !referer.isEmpty { request.setValue(referer, forHTTPHeaderField: "Referer") }
        if let userAgent, !userAgent.isEmpty { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        applyCookie(to: &request, url: url, cookieForURL: cookieForURL)

        let size = try await runDownloadTask(
            request: request,
            resumeData: resumeData,
            resumeSaveURL: resumeSaveURL,
            target: target,
            expectedBytes: expectedBytes,
            cancellation: cancellation,
            onProgress: onProgress
        )
        if let onProgress {
            onProgress(DownloadProgress(receivedBytes: size, totalBytes: size, fraction: 1))
        }
    }

    private func runDownloadTask(
        request: URLRequest,
        resumeData: Data?,
        resumeSaveURL: URL?,
        target: URL,
        expectedBytes: Int64,
        cancellation: CancellationFlag,
        onProgress: (@Sendable (DownloadProgress) -> Void)?
    ) async throws -> Int64 {
        try await BackgroundDownloadSession.shared.download(
            request: request,
            resumeData: resumeData,
            resumeSaveURL: resumeSaveURL,
            targetURL: target,
            expectedBytes: expectedBytes,
            expectedRange: nil,
            cancellation: cancellation,
            onProgress: onProgress
        )
    }

    private func fetchSegmentToFile(
        _ url: URL,
        referer: String?,
        userAgent: String?,
        cookieForURL: (@Sendable (URL) -> String?)?,
        byteRange: HLSByteRange? = nil,
        target: URL,
        cancellation: CancellationFlag
    ) async throws -> Int64 {
        var lastError: Error = DownloadEngineError.notMedia
        for attempt in 0..<maxRetries {
            if cancellation.isCancelled || Task.isCancelled {
                throw DownloadEngineError.cancelled
            }
            do {
                return try await fetchSegmentViaBackgroundSession(
                    url,
                    referer: referer,
                    userAgent: userAgent,
                    cookieForURL: cookieForURL,
                    byteRange: byteRange,
                    target: target,
                    cancellation: cancellation
                )
            } catch let error as DownloadEngineError where error == .cancelled {
                throw error
            } catch {
                lastError = error
                if cancellation.isCancelled || Task.isCancelled {
                    throw DownloadEngineError.cancelled
                }
                if attempt + 1 < maxRetries {
                    try await sleepBeforeRetry(attempt: attempt, cancellation: cancellation)
                }
            }
        }
        throw lastError
    }

    private func fetchSegmentViaBackgroundSession(
        _ url: URL,
        referer: String?,
        userAgent: String?,
        cookieForURL: (@Sendable (URL) -> String?)?,
        byteRange: HLSByteRange?,
        target: URL,
        cancellation: CancellationFlag
    ) async throws -> Int64 {
        if cancellation.isCancelled || Task.isCancelled {
            throw DownloadEngineError.cancelled
        }

        var request = URLRequest(url: url)
        apply(headers: request, referer: referer, userAgent: userAgent)
        if let referer, !referer.isEmpty { request.setValue(referer, forHTTPHeaderField: "Referer") }
        if let userAgent, !userAgent.isEmpty { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        if let byteRange {
            request.setValue(byteRange.headerValue, forHTTPHeaderField: "Range")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        }
        applyCookie(to: &request, url: url, cookieForURL: cookieForURL)

        let attemptCancellation = CancellationFlag()
        let parentToken = cancellation.addCancelHandler {
            attemptCancellation.cancel()
        }
        defer { cancellation.removeCancelHandler(parentToken) }
        if cancellation.isCancelled {
            attemptCancellation.cancel()
        }

        let watchdog = Task {
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled {
                attemptCancellation.cancel()
            }
        }
        defer { watchdog.cancel() }

        do {
            return try await BackgroundDownloadSession.shared.download(
                request: request,
                resumeData: nil,
                resumeSaveURL: nil,
                targetURL: target,
                expectedBytes: byteRange?.length ?? -1,
                expectedRange: byteRange,
                cancellation: attemptCancellation,
                onProgress: nil
            )
        } catch {
            if cancellation.isCancelled || Task.isCancelled {
                throw DownloadEngineError.cancelled
            }
            if attemptCancellation.isCancelled {
                throw URLError(.timedOut)
            }
            throw error
        }
    }

    private func fetchText(
        _ url: URL,
        referer: String?,
        userAgent: String?,
        cookieForURL: (@Sendable (URL) -> String?)?,
        cancellation: CancellationFlag
    ) async throws -> String {
        if url.isFileURL {
            if cancellation.isCancelled || Task.isCancelled { throw DownloadEngineError.cancelled }
            return try String(contentsOf: url, encoding: .utf8)
        }
        var request = URLRequest(url: url)
        apply(headers: request, referer: referer, userAgent: userAgent)
        if let referer, !referer.isEmpty { request.setValue(referer, forHTTPHeaderField: "Referer") }
        if let userAgent, !userAgent.isEmpty { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        applyCookie(to: &request, url: url, cookieForURL: cookieForURL)

        let finalRequest = request
        let currentSession = session
        return try await Self.runCancellable(cancellation: cancellation) {
            let (data, response) = try await currentSession.data(for: finalRequest)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw DownloadEngineError.badStatus(http.statusCode)
            }
            return String(data: data, encoding: .utf8) ?? ""
        }
    }

    private func sleepBeforeRetry(attempt: Int, cancellation: CancellationFlag) async throws {
        if cancellation.isCancelled || Task.isCancelled {
            throw DownloadEngineError.cancelled
        }
        let index = min(max(0, attempt), Self.retryBackoffDelays.count - 1)
        let delay = Self.retryBackoffDelays[index]
        try await Self.runCancellable(cancellation: cancellation) {
            try await Task.sleep(for: delay)
        }
        if cancellation.isCancelled || Task.isCancelled {
            throw DownloadEngineError.cancelled
        }
    }

    private static func runCancellable<T: Sendable>(
        cancellation: CancellationFlag,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        if cancellation.isCancelled || Task.isCancelled {
            throw DownloadEngineError.cancelled
        }
        let workTask = Task {
            try await operation()
        }
        let token = cancellation.addCancelHandler {
            workTask.cancel()
        }
        defer {
            cancellation.removeCancelHandler(token)
            workTask.cancel()
        }
        do {
            let value = try await withTaskCancellationHandler {
                try await workTask.value
            } onCancel: {
                workTask.cancel()
            }
            if cancellation.isCancelled || Task.isCancelled {
                throw DownloadEngineError.cancelled
            }
            return value
        } catch let error as DownloadEngineError where error == .cancelled {
            throw error
        } catch {
            if cancellation.isCancelled || Task.isCancelled
                || error is CancellationError
                || (error as? URLError)?.code == .cancelled {
                throw DownloadEngineError.cancelled
            }
            throw error
        }
    }

    private func apply(headers request: URLRequest, referer: String?, userAgent: String?) {
        _ = request
        _ = referer
        _ = userAgent
    }

    private let sessionProvider = ProxyAwareURLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60 * 60
        config.httpMaximumConnectionsPerHost = 24
        KazumiNetworkPolicy.applyProxy(to: config)
        return config
    }

    private var session: URLSession { sessionProvider.session }
}

final class BackgroundDownloadSession: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let identifier = "com.linkpass.kazumi.download.background"
    static let shared = BackgroundDownloadSession()

    private struct EntryKey: Hashable {
        let sessionID: String
        let taskID: Int
    }

    private final class TaskEntry: @unchecked Sendable {
        let task: URLSessionDownloadTask
        let targetURL: URL
        let resumeSaveURL: URL?
        let expectedBytes: Int64
        let expectedRange: HLSByteRange?
        let onProgress: (@Sendable (DownloadProgress) -> Void)?
        let cancellation: CancellationFlag
        var cancelToken: UUID?
        var continuation: CheckedContinuation<Int64, Error>?
        var finishOutcome: Result<Int64, Error>?
        var didRequestCancel = false
        var waitingForResumeDataFlush = false
        var didComplete = false
        var pendingCompletionError: Error?
        var lastReportedBytes: Int64 = 0
        var lastReportedUptime: TimeInterval = 0

        init(
            task: URLSessionDownloadTask,
            targetURL: URL,
            resumeSaveURL: URL?,
            expectedBytes: Int64,
            expectedRange: HLSByteRange?,
            onProgress: (@Sendable (DownloadProgress) -> Void)?,
            cancellation: CancellationFlag
        ) {
            self.task = task
            self.targetURL = targetURL
            self.resumeSaveURL = resumeSaveURL
            self.expectedBytes = expectedBytes
            self.expectedRange = expectedRange
            self.onProgress = onProgress
            self.cancellation = cancellation
        }
    }

    private let stateLock = NSLock()
    private var entries: [EntryKey: TaskEntry] = [:]
    private var sessions: [String: URLSession] = [:]
    private var backgroundCompletionHandlers: [String: () -> Void] = [:]

    private static let proxyByIdentifierDefaultsKey = "kazumi.download.backgroundProxyByIdentifier"

    private static func currentProxySessionSpec() -> (
        identifier: String,
        proxyDictionary: [AnyHashable: Any]?,
        hostPort: String?
    ) {
        let proxyURL = KazumiNetworkPolicy.proxyURL
        guard !proxyURL.isEmpty, let parsed = ProxyURL.parse(proxyURL) else {
            return (identifier, nil, nil)
        }
        let hostPort = "\(parsed.host):\(parsed.port)"
        let digest = SHA256.hash(data: Data(hostPort.utf8))
        let fingerprint = digest.map { String(format: "%02x", $0) }.joined()
        return (
            "\(identifier).p\(fingerprint)",
            KazumiNetworkPolicy.proxyDictionary(host: parsed.host, port: parsed.port),
            hostPort
        )
    }

    private func session(
        forIdentifier identifier: String,
        proxyDictionary: [AnyHashable: Any]?,
        hostPort: String? = nil
    ) -> URLSession {
        stateLock.lock()
        defer { stateLock.unlock() }
        if let existing = sessions[identifier] {
            return existing
        }
        if let hostPort {
            let defaults = UserDefaults.standard
            var mapping = defaults.dictionary(forKey: Self.proxyByIdentifierDefaultsKey) as? [String: String] ?? [:]
            if mapping[identifier] != hostPort {
                mapping[identifier] = hostPort
                defaults.set(mapping, forKey: Self.proxyByIdentifierDefaultsKey)
            }
        }
        let config = URLSessionConfiguration.background(withIdentifier: identifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60 * 60
        config.httpMaximumConnectionsPerHost = 10
        config.connectionProxyDictionary = proxyDictionary
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        sessions[identifier] = session
        return session
    }

    private func currentSession() -> (identifier: String, session: URLSession) {
        let spec = Self.currentProxySessionSpec()
        return (
            spec.identifier,
            session(
                forIdentifier: spec.identifier,
                proxyDictionary: spec.proxyDictionary,
                hostPort: spec.hostPort
            )
        )
    }

    private override init() {
        super.init()
    }

    func handleBackgroundEvents(identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == Self.identifier || identifier.hasPrefix(Self.identifier + ".p") else {
            completionHandler()
            return
        }
        stateLock.withLock { backgroundCompletionHandlers[identifier] = completionHandler }
        let proxyDictionary: [AnyHashable: Any]?
        if identifier == Self.identifier {
            proxyDictionary = nil
        } else if let hostPort = (UserDefaults.standard.dictionary(forKey: Self.proxyByIdentifierDefaultsKey) as? [String: String])?[identifier],
                  let parsed = ProxyURL.parse(hostPort) {
            proxyDictionary = KazumiNetworkPolicy.proxyDictionary(host: parsed.host, port: parsed.port)
        } else {
            proxyDictionary = nil
        }
        _ = session(forIdentifier: identifier, proxyDictionary: proxyDictionary)
    }

    func download(
        request: URLRequest,
        resumeData: Data?,
        resumeSaveURL: URL?,
        targetURL: URL,
        expectedBytes: Int64,
        expectedRange: HLSByteRange? = nil,
        cancellation: CancellationFlag,
        onProgress: (@Sendable (DownloadProgress) -> Void)?
    ) async throws -> Int64 {
        if cancellation.isCancelled || Task.isCancelled {
            throw DownloadEngineError.cancelled
        }

        let (sessionID, session) = currentSession()
        let task: URLSessionDownloadTask
        if let resumeData, !resumeData.isEmpty {
            task = session.downloadTask(withResumeData: resumeData)
        } else {
            task = session.downloadTask(with: request)
        }
        let key = EntryKey(sessionID: sessionID, taskID: task.taskIdentifier)

        let entry = TaskEntry(
            task: task,
            targetURL: targetURL,
            resumeSaveURL: resumeSaveURL,
            expectedBytes: expectedBytes,
            expectedRange: expectedRange,
            onProgress: onProgress,
            cancellation: cancellation
        )

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                stateLock.lock()
                entry.continuation = continuation
                entries[key] = entry
                stateLock.unlock()

                let token = cancellation.addCancelHandler { [weak self] in
                    self?.cancelEntry(key: key)
                }
                stateLock.lock()
                entry.cancelToken = token
                stateLock.unlock()

                if cancellation.isCancelled || Task.isCancelled {
                    cancelEntry(key: key)
                } else {
                    task.resume()
                }
            }
        } onCancel: { [weak self] in
            self?.cancelEntry(key: key)
        }
    }

    private func cancelEntry(key: EntryKey) {
        let entry: TaskEntry?
        var shouldSaveResume = false
        stateLock.lock()
        entry = entries[key]
        if let entry, !entry.didRequestCancel {
            entry.didRequestCancel = true
            shouldSaveResume = entry.resumeSaveURL != nil
            if shouldSaveResume {
                entry.waitingForResumeDataFlush = true
            }
        } else {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        guard let entry else { return }
        if let saveURL = entry.resumeSaveURL, shouldSaveResume {
            entry.task.cancel { [weak self] data in
                if let data, !data.isEmpty {
                    try? data.write(to: saveURL, options: .atomic)
                }
                self?.markResumeDataFlushed(key: key)
            }
        } else {
            entry.task.cancel()
        }
    }

    private func markResumeDataFlushed(key: EntryKey) {
        var toResume: CheckedContinuation<Int64, Error>?
        var completionError: Error?
        var finishOutcome: Result<Int64, Error>?
        var wasCancelled = false
        var cancelToken: UUID?
        var cancellation: CancellationFlag?

        stateLock.lock()
        if let entry = entries[key] {
            entry.waitingForResumeDataFlush = false
            if entry.didComplete {
                toResume = entry.continuation
                entry.continuation = nil
                completionError = entry.pendingCompletionError
                finishOutcome = entry.finishOutcome
                wasCancelled = entry.cancellation.isCancelled || entry.didRequestCancel
                cancelToken = entry.cancelToken
                cancellation = entry.cancellation
                entries.removeValue(forKey: key)
            }
        }
        stateLock.unlock()

        if let cancelToken, let cancellation {
            cancellation.removeCancelHandler(cancelToken)
        }
        if let toResume {
            resumeContinuation(toResume, error: completionError, outcome: finishOutcome, wasCancelled: wasCancelled)
        }
    }

    private func resolveTotalBytes(
        task: URLSessionDownloadTask,
        expectedBytes: Int64,
        expectedToWrite: Int64
    ) -> Int64 {
        if expectedToWrite > 0 { return expectedToWrite }
        if let http = task.response as? HTTPURLResponse {
            let fromHeader = DownloadEngine.totalContentBytes(from: http)
            if fromHeader > 0 { return fromHeader }
        }
        return expectedBytes > 0 ? expectedBytes : -1
    }

    private func emitProgress(
        for entry: TaskEntry,
        written: Int64,
        expectedToWrite: Int64,
        force: Bool = false
    ) {
        guard let onProgress = entry.onProgress else { return }
        let now = ProcessInfo.processInfo.systemUptime
        stateLock.lock()
        let shouldReport = force
            || entry.lastReportedUptime == 0
            || written - entry.lastReportedBytes >= 256 * 1024
            || now - entry.lastReportedUptime >= 0.25
        if shouldReport {
            entry.lastReportedBytes = written
            entry.lastReportedUptime = now
        }
        stateLock.unlock()
        guard shouldReport else { return }

        let total = resolveTotalBytes(
            task: entry.task,
            expectedBytes: entry.expectedBytes,
            expectedToWrite: expectedToWrite
        )
        onProgress(DownloadProgress(
            receivedBytes: written,
            totalBytes: total,
            fraction: total > 0 ? min(1, Double(written) / Double(total)) : -1
        ))
    }

    private func resumeContinuation(
        _ pending: CheckedContinuation<Int64, Error>,
        error: Error?,
        outcome: Result<Int64, Error>?,
        wasCancelled: Bool
    ) {
        if let error {
            if wasCancelled || (error as? URLError)?.code == .cancelled {
                pending.resume(throwing: DownloadEngineError.cancelled)
            } else {
                pending.resume(throwing: error)
            }
            return
        }
        switch outcome {
        case .success(let size):
            pending.resume(returning: size)
        case .failure(let moveError):
            pending.resume(throwing: moveError)
        case .none:
            pending.resume(throwing: URLError(.cannotWriteToFile))
        }
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didResumeAtOffset fileOffset: Int64,
        expectedTotalBytes: Int64
    ) {
        let key = EntryKey(
            sessionID: session.configuration.identifier ?? Self.identifier,
            taskID: downloadTask.taskIdentifier
        )
        let entry = stateLock.withLock { entries[key] }
        guard let entry else { return }
        if entry.cancellation.isCancelled {
            cancelEntry(key: key)
            return
        }
        emitProgress(
            for: entry,
            written: fileOffset,
            expectedToWrite: expectedTotalBytes,
            force: true
        )
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let key = EntryKey(
            sessionID: session.configuration.identifier ?? Self.identifier,
            taskID: downloadTask.taskIdentifier
        )
        let entry = stateLock.withLock { entries[key] }
        guard let entry else { return }
        if entry.cancellation.isCancelled {
            cancelEntry(key: key)
            return
        }
        emitProgress(
            for: entry,
            written: totalBytesWritten,
            expectedToWrite: totalBytesExpectedToWrite
        )
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let key = EntryKey(
            sessionID: session.configuration.identifier ?? Self.identifier,
            taskID: downloadTask.taskIdentifier
        )
        let entry = stateLock.withLock { entries[key] }
        guard let entry else {
            try? FileManager.default.removeItem(at: location)
            return
        }
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: location)
            stateLock.withLock { entry.finishOutcome = .failure(DownloadEngineError.badStatus(http.statusCode)) }
            return
        }
        if entry.cancellation.isCancelled {
            try? FileManager.default.removeItem(at: location)
            stateLock.withLock { entry.finishOutcome = .failure(DownloadEngineError.cancelled) }
            return
        }
        if let expectedRange = entry.expectedRange {
            let http = downloadTask.response as? HTTPURLResponse
            let contentRangeHeader = http?.value(forHTTPHeaderField: "Content-Range")
            if http?.statusCode != 206 || !Self.contentRange(contentRangeHeader, matches: expectedRange) {
                try? FileManager.default.removeItem(at: location)
                stateLock.withLock { entry.finishOutcome = .failure(DownloadEngineError.byteRangeMismatch) }
                return
            }
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? Int64) ?? 0
        if let expectedRange = entry.expectedRange, size != expectedRange.length {
            try? FileManager.default.removeItem(at: location)
            stateLock.withLock { entry.finishOutcome = .failure(DownloadEngineError.byteRangeMismatch) }
            return
        }
        do {
            try? FileManager.default.removeItem(at: entry.targetURL)
            try FileManager.default.moveItem(at: location, to: entry.targetURL)
            stateLock.withLock { entry.finishOutcome = .success(size) }
        } catch {
            stateLock.withLock { entry.finishOutcome = .failure(error) }
        }
    }

    private static func contentRange(_ header: String?, matches range: HLSByteRange) -> Bool {
        guard let header else { return false }
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "bytes" else { return false }
        guard let boundsPart = parts[1].split(separator: "/", maxSplits: 1).first else { return false }
        let bounds = boundsPart.split(separator: "-", maxSplits: 1)
        guard bounds.count == 2,
              let start = Int64(bounds[0].trimmingCharacters(in: .whitespaces)),
              let end = Int64(bounds[1].trimmingCharacters(in: .whitespaces)) else { return false }
        return start == range.offset && end == range.end
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        var toResume: CheckedContinuation<Int64, Error>?
        var outcome: Result<Int64, Error>?
        var wasCancelled = false
        var cancelToken: UUID?
        var cancellation: CancellationFlag?
        var resumeDataToWrite: (data: Data, url: URL)?

        let key = EntryKey(
            sessionID: session.configuration.identifier ?? Self.identifier,
            taskID: task.taskIdentifier
        )
        stateLock.lock()
        if let entry = entries[key] {
            if let saveURL = entry.resumeSaveURL,
               let nsError = error as NSError?,
               let extracted = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data,
               !extracted.isEmpty {
                resumeDataToWrite = (extracted, saveURL)
            }
            entry.didComplete = true
            entry.pendingCompletionError = error
            if !entry.waitingForResumeDataFlush {
                toResume = entry.continuation
                entry.continuation = nil
                outcome = entry.finishOutcome
                wasCancelled = entry.cancellation.isCancelled || entry.didRequestCancel
                cancelToken = entry.cancelToken
                cancellation = entry.cancellation
                entries.removeValue(forKey: key)
            }
        }
        stateLock.unlock()

        if let resumeDataToWrite {
            try? resumeDataToWrite.data.write(to: resumeDataToWrite.url, options: .atomic)
        }
        if let cancelToken, let cancellation {
            cancellation.removeCancelHandler(cancelToken)
        }
        if let toResume {
            resumeContinuation(toResume, error: error, outcome: outcome, wasCancelled: wasCancelled)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let identifier = session.configuration.identifier ?? Self.identifier
        let handler: (() -> Void)? = stateLock.withLock {
            backgroundCompletionHandlers.removeValue(forKey: identifier)
        }
        guard let handler else { return }
        DispatchQueue.main.async {
            handler()
        }
    }
}
