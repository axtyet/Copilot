//
//  DownloadEngine.swift
//  Kazumi
//
//  真正落盘的那一层：把媒体地址变成能离线播的本地文件。
//
//  跟原版 `download_manager.dart` 同一个形状：并行的单位是**文件**，不把单个文件切段。
//    * HLS（.m3u8）：每个分片一个任务，并发数由设置里的「每集分片并发」卡住，
//      各落成 `seg_00000.ts` 加一份改写过的本地播放列表。重下时跳过盘上已有的分片，
//      这就是续传。
//    * 直链（mp4 之类）：整份一个任务，断了用 `Range: bytes=N-` 接着下。
//
//  一个文件一个 `URLSessionDownloadTask`：它自带进度、失败重试、写到临时文件再交回来，
//  比自己拼 Data 稳。
//

import CryptoKit
import Foundation

/// 线程安全的取消标记。下载循环在后台线程，用户在界面点取消，靠它立即传话并触发正在进行的任务取消。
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

    /// 注册取消回调；若已取消则立刻触发。返回 token 供任务结束后注销。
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

/// 下载过程中的进度。都在后台线程回调，调用方自己切主线程。
struct DownloadProgress: Sendable {
    var receivedBytes: Int64
    var totalBytes: Int64
    /// 0…1；总大小未知时是 -1，界面画不确定进度。
    var fraction: Double
    /// HLS 总分片数（用于强杀重启后按磁盘有效分片精确重建暂停进度）。
    var totalSegments: Int? = nil
}

enum DownloadEngineError: LocalizedError, Equatable {
    case badStatus(Int)
    case notMedia
    case emptyPlaylist
    case encrypted
    case multipleInitSegments
    case cancelled
    case diskFull

    var errorDescription: String? {
        switch self {
        case .badStatus(let code): String(localized: "服务器返回 \(String(describing: code))")
        case .notMedia: String(localized: "这个地址不是视频，可能规则给错了")
        case .emptyPlaylist: String(localized: "播放列表是空的")
        case .encrypted: String(localized: "这一集是加密的，下不了")
        case .multipleInitSegments: String(localized: "这一集有多个初始化段，下不了")
        case .cancelled: String(localized: "已取消")
        case .diskFull: String(localized: "存储空间不够")
        }
    }
}

/// 存储属性全是 `let`（重试次数、Cookie 提供方、session 盒子），
/// 且各自都是 Sendable，所以直接用编译器检查的 Sendable，不需要 @unchecked。
final class DownloadEngine: Sendable {
    /// 单个文件失败后重试几次（原版也是三次）。
    private let maxRetries = 3
    /// 重试短指数退避阶梯（0.5s → 1.5s → 3.0s）。
    private static let retryBackoffDelays: [Duration] = [
        .milliseconds(500),
        .milliseconds(1500),
        .milliseconds(3000)
    ]

    /// 取某个地址该带的 Cookie：规则登录过才有，按地址的域和路径筛（Fuck 5469 第 2 条）。
    /// 下载取的是播放页里那份媒体，规则要登录时这份请求同样得带。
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

    /// 下一集到 `directory`，返回能播的那个本地文件。
    ///
    /// - Parameters:
    ///   - cookieForURL: 按任务传入的 Cookie 提供方（复用单个 `DownloadEngine` 实例时按规则隔离）。
    ///   - baseName: 这一集的名字前缀（`ep-3`），分片与播放列表都按它开头。
    ///   - segmentConcurrency: 一集内部同时拉几个分片。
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
            // 嗅探器给的是文件路径，不是 URL 字符串；不能把路径里的字符当成 URL 分隔符。
            url = URL(filePath: mediaURL)
        } else if let remoteURL = URL(string: mediaURL) {
            url = remoteURL
        } else {
            throw DownloadEngineError.notMedia
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let cookieProvider = cookieForURL ?? self.cookieForURL

        // 先取前 2KB 看一眼：是播放列表还是整份文件。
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
        /// 播放列表：主列表和媒体列表都算。
        case hls(URL)
        /// 整份文件。
        case file(URL, Int64)
    }

    private struct Probe: Sendable {
        var kind: ProbeKind
        /// 探针读到的开头文本，媒体列表直接拿它解析，省一次请求。
        var prefixText: String
        /// 探针是否已读到完整响应体（< 2048 字节且非 206 截断），可直接复用省一次请求。
        var isComplete: Bool
    }

    private func probeKind(
        _ url: URL,
        referer: String?,
        userAgent: String?,
        cookieForURL: (@Sendable (URL) -> String?)?,
        cancellation: CancellationFlag
    ) async throws -> Probe {
        // 非 GET 嗅探结果已经是本地 HLS 列表，不用发 Range 请求，由 fetchText 直接读文件。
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
            // 用流式请求只读开头：有的服务器不理 Range，直接回整个文件，
            // 用 data(for:) 会把几百 MB 全塞进内存。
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

    /// 提取完整文件长度：206 分片响应从 `Content-Range: bytes a-b/total` 取总长度，避免把探针分片大小（2048）当成完整文件。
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
        var baseURL = playlistURL

        // 主列表：挑码率最高的一条子列表。用户是「下载」，不是「省流量」。
        if text.contains("#EXT-X-STREAM-INF") {
            guard let variant = HLSPlaylist.bestVariant(from: text, baseURL: playlistURL) else {
                throw DownloadEngineError.emptyPlaylist
            }
            text = try await fetchText(
                variant,
                referer: referer,
                userAgent: userAgent,
                cookieForURL: cookieForURL,
                cancellation: cancellation
            )
            baseURL = variant
        }

        if cancellation.isCancelled { throw DownloadEngineError.cancelled }

        let plan = try HLSPlaylist.localPlan(from: text, baseURL: baseURL, prefix: baseName)
        guard !plan.segmentURLs.isEmpty else { throw DownloadEngineError.emptyPlaylist }

        // 续传前一次扫描目录元数据构建 `[String: Int64]`，只将 `size > 0` 的已落盘文件计入续传，
        // 避免逐片重复 `stat` 以及把 0 字节残片误当成已下载。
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

        // 初始化段（fMP4 少了它不能播），与短分片一起走后台会话。
        var initName: String?
        var receivedBytes: Int64 = 0
        if let initURL = plan.initURL {
            let name = "\(baseName)-init.mp4"
            if let existingInitSize = existingSizes[name], existingInitSize > 0 {
                receivedBytes += existingInitSize
            } else {
                let target = directory.appending(path: name)
                let downloadedInitSize = try await fetchSegmentToFile(
                    initURL,
                    referer: referer,
                    userAgent: userAgent,
                    cookieForURL: cookieForURL,
                    target: target,
                    cancellation: cancellation
                )
                if downloadedInitSize > 0 {
                    receivedBytes += downloadedInitSize
                }
            }
            initName = name
        }

        // 分片并发下载。已经存在的有效分片直接跳过——断点续传靠这个。
        let total = plan.segmentURLs.count
        var existingNames = Set<String>()
        for name in plan.segmentFileNames {
            if let size = existingSizes[name], size > 0 {
                existingNames.insert(name)
                receivedBytes += size
            }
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

        // 喂给 TaskGroup 的分片列表提前过滤掉已存在的有效分片，彻底消除无效 Task 与重复 stat。
        let pendingSegments = zip(plan.segmentURLs, plan.segmentFileNames).filter { _, name in
            !existingNames.contains(name)
        }

        let limit = max(1, segmentConcurrency)
        var lastProgressUptime: TimeInterval = !existingNames.isEmpty ? ProcessInfo.processInfo.systemUptime : 0
        try await withThrowingTaskGroup(of: Int64.self) { group in
            var iterator = pendingSegments.makeIterator()
            var running = 0

            func addNext() -> Bool {
                guard let (segmentURL, name) = iterator.next() else { return false }
                let target = directory.appending(path: name)
                group.addTask {
                    if cancellation.isCancelled { throw DownloadEngineError.cancelled }
                    return try await self.fetchSegmentToFile(
                        segmentURL,
                        referer: referer,
                        userAgent: userAgent,
                        cookieForURL: cookieForURL,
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
                // 0.25s 时间节流：最后一个分片或距上次回调 >= 0.25s 时才上报进度，避免高频切换主线程。
                let now = ProcessInfo.processInfo.systemUptime
                let isLastSegment = completed >= total
                if isLastSegment || now - lastProgressUptime >= 0.25 {
                    lastProgressUptime = now
                    // 进度只报 0…1；切片数算出来的已经是比例，别让调用方再除一次。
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

        // 改写一份指向本地分片的播放列表，mpv 直接读它。
        let playlistName = "\(baseName).m3u8"
        let localText = plan.render(initName: initName)
        try localText.write(
            to: directory.appending(path: playlistName),
            atomically: true,
            encoding: .utf8
        )
        return directory.appending(path: playlistName)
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

        // 已经有同名文件就算下完（大小对得上时）。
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
                    // 续传数据失效（如服务端返回 403/416）时清空，下一轮回退到完整新请求。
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

    /// 一个 URL 一个任务，落到 `target`（可选从 `resumeData` 断点续传，暂停时把进度存回 `resumeSaveURL`）。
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

    /// 交给系统级后台 `URLSession`（`BackgroundDownloadSession.shared`）执行大文件直链下载：
    /// App 退后台或锁屏后由系统 `nsurlsessiond` 接管续传，并在会话级 delegate 里实时回传字节进度与保存续传数据。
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
            cancellation: cancellation,
            onProgress: onProgress
        )
    }

    /// HLS 短分片与初始化段下载：走系统级后台 `URLSession`
    /// （`BackgroundDownloadSession.shared`），跟直链同一条路。分片下来直接
    /// 写盘，不报单片进度（一集的总进度按片数汇总）。
    ///
    /// 以前分片走前台 `ProxyAwareURLSession`：App 一退后台、后台时间窗用完
    /// 被系统挂起，前台会话的任务就冻在原地，连接被对端关掉也无从得知，
    /// 界面停在「快下完了」不报错；回前台后任务才发现连接已断，抛
    /// `networkConnectionLost`，重试又可能在再次退后台时重演。后台会话的
    /// 任务由 `nsurlsessiond` 接管，挂起期间照常下、照常按
    /// `timeoutIntervalForRequest` 判死，不再冻住。代理热切换照吃：
    /// 后台会话按当前代理分代（见 `BackgroundDownloadSession`），每片
    /// 开下时选当时代理的那份会话，中途改代理后新分片走新代理。
    /// 代价只剩高频小任务多一层 XPC；分片并发本来就由设置卡在
    /// 1–10，可接受。
    private func fetchSegmentToFile(
        _ url: URL,
        referer: String?,
        userAgent: String?,
        cookieForURL: (@Sendable (URL) -> String?)?,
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

    /// 单次通过后台会话拉取一个短分片并落盘，支持 `CancellationFlag` 与
    /// Task 取消即时中断。
    ///
    /// 另加一道停滞看门狗：单片 60 秒还没落盘就取消这一尝试、按超时走
    /// 上层重试。后台会话的空闲超时本该先判死，看门狗兜的是 delegate
    /// 事件迟迟不投递这类「任务死了、没人通知」的卡住——挂起期间睡眠
    /// 时钟照走，回前台那一刻已过期的看门狗立刻触发取消重试，不用等
    /// 用户再退一次后台才暴露错误。正常分片远小于这个量级，慢网下
    /// 单片真下超过 60 秒会被误杀重试，属可接受代价。
    private func fetchSegmentViaBackgroundSession(
        _ url: URL,
        referer: String?,
        userAgent: String?,
        cookieForURL: (@Sendable (URL) -> String?)?,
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
        applyCookie(to: &request, url: url, cookieForURL: cookieForURL)

        // 这一尝试自己的取消标记：父级取消转发进来，看门狗也只掐这一尝试，
        // 不污染整集的 cancellation，重试才能继续。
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
                expectedBytes: -1,
                cancellation: attemptCancellation,
                onProgress: nil
            )
        } catch {
            if cancellation.isCancelled || Task.isCancelled {
                throw DownloadEngineError.cancelled
            }
            if attemptCancellation.isCancelled {
                // 不是用户取消，那就是看门狗掐的：按超时上报，上层重试。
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

    /// 重试前按指数退避阶梯等待，睡眠前后均检查取消，并支持 `CancellationFlag` 即刻唤醒。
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

    /// 将异步网络/等待操作接入 `CancellationFlag` 与结构化 `Task` 取消，触发取消时即刻中断。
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
        // 占位：header 在上面逐个设，保留这个入口方便以后统一加。
        _ = request
        _ = referer
        _ = userAgent
    }

    private let sessionProvider = ProxyAwareURLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60 * 60
        // 并发由我们自己的任务组控制，提高每主机连接上限以支撑多集高并发 HLS 短分片下载。
        config.httpMaximumConnectionsPerHost = 24
        KazumiNetworkPolicy.applyProxy(to: config)
        return config
    }

    /// 代理变了就重建，见 `ProxyAwareURLSession`。
    private var session: URLSession { sessionProvider.session }
}

/// 全局后台下载会话：使用 `URLSessionConfiguration.background(withIdentifier:)` 与会话级 delegate，
/// 让 iOS 在 App 退后台/锁屏后继续由 `nsurlsessiond` 持续拉取视频与分片，并在暂停时等续传数据落盘后再结束任务。
///
/// 代理热切换：`connectionProxyDictionary` 是建配置时定死的，后台会话的
/// identifier 又决定系统把任务交给哪份会话，所以按「当前生效代理」分代
/// 建会话——直连用基础 identifier（也是旧版本那份，老任务事件照常接），
/// 走代理时 identifier 带上代理地址的指纹。每个新任务（直链整集、HLS
/// 每片）开下时选当时代理的那份会话，中途改代理后新任务走新代理，
/// 在飞的任务留在旧代理上跑完，跟前台 `ProxyAwareURLSession` 作废重建
/// 的语义一致。旧代会话不 invalidate：同 identifier 在进程内重建的
/// 语义不可靠，且旧任务的 delegate 事件还要靠它投递；代数只随用户改
/// 代理的次数增长，进程内留着可接受。
final class BackgroundDownloadSession: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    /// 直连那代的 identifier，也是分代之前旧版本用的那份。
    static let identifier = "com.linkpass.kazumi.download.background"
    static let shared = BackgroundDownloadSession()

    /// 登记表键：`taskIdentifier` 只在同一份会话内唯一，分代后必须带上
    /// 会话 identifier 才不会串。
    private struct EntryKey: Hashable {
        let sessionID: String
        let taskID: Int
    }

    /// 一个后台下载任务的登记项。
    ///
    /// 并发约定（审计确认的现状，改这里时必须守住）：
    /// - `let` 字段建好后不变，任何线程可读（`cancellation` 自带锁）。
    /// - 下面那组 `var` 只许在持有外层 `stateLock` 时读写——登记、取消、
    ///   续传落盘、delegate 回调、进度节流全部如此，没有例外。
    ///   之所以不给 TaskEntry 自己再加一把锁：这些字段的读写要和
    ///   `entries` 字典的增删保持原子（比如 didComplete 取走 continuation
    ///   的同时把登记删掉），外层锁本来就必须拿，再叠一把只多锁序风险。
    private final class TaskEntry: @unchecked Sendable {
        let task: URLSessionDownloadTask
        let targetURL: URL
        let resumeSaveURL: URL?
        let expectedBytes: Int64
        let onProgress: (@Sendable (DownloadProgress) -> Void)?
        let cancellation: CancellationFlag
        // 以下可变状态只在外层 stateLock 内读写，见类注释。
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
            onProgress: (@Sendable (DownloadProgress) -> Void)?,
            cancellation: CancellationFlag
        ) {
            self.task = task
            self.targetURL = targetURL
            self.resumeSaveURL = resumeSaveURL
            self.expectedBytes = expectedBytes
            self.onProgress = onProgress
            self.cancellation = cancellation
        }
    }

    /// 守 `entries`、`sessions`、`backgroundCompletionHandlers`，以及每个
    /// TaskEntry 的可变字段（见 TaskEntry 类注释）。delegate 在 URLSession
    /// 的队列上回调，取消从任意线程进来，都靠这把锁串行化。
    private let stateLock = NSLock()
    private var entries: [EntryKey: TaskEntry] = [:]
    /// 按 identifier 存的各代会话，建好不 invalidate，见类注释。
    private var sessions: [String: URLSession] = [:]
    private var backgroundCompletionHandlers: [String: () -> Void] = [:]

    /// 代理代 identifier → 代理 `host:port` 的落盘映射。App 被杀后系统
    /// 拿 identifier 把它拉起来投递事件时，凭映射把那代会话按原代理
    /// 重建出来；不然重建时读的是当前代理，用户切回旧代理时这份会话
    /// 的配置就对不上 identifier 了。只存 host:port，跟设置里的
    /// `proxyUrl` 同一份信息。
    private static let proxyByIdentifierDefaultsKey = "kazumi.download.backgroundProxyByIdentifier"

    /// 当前生效代理那代的 identifier 与代理字典。没开代理或地址解析
    /// 不了（跟 `KazumiNetworkPolicy.applyProxy` 同口径，交给系统代理）
    /// 就是直连代。代理只解析一次，identifier 与字典同源，不会一个
    /// 认新代理、一个认旧代理。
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

    /// 取（或建）某个 identifier 那代会话。建会话在锁内做：同 identifier
    /// 并发建两份的语义不可靠，必须串行化；URLSession 初始化不会同步
    /// 回调 delegate，不会跟 stateLock 死锁（`ProxyAwareURLSession`
    /// 同样在锁内建）。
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
            // 落盘 identifier → 代理映射，供被杀后重建那代会话时用。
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

    /// 当前代理那代会话，新任务都从这里选，代理热切换靠它。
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

    /// 供 `KazumiAppDelegate.application(_:handleEventsForBackgroundURLSession:completionHandler:)` 接入。
    func handleBackgroundEvents(identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == Self.identifier || identifier.hasPrefix(Self.identifier + ".p") else {
            completionHandler()
            return
        }
        stateLock.withLock { backgroundCompletionHandlers[identifier] = completionHandler }
        // 确保那代后台 session 已初始化并重新绑定 delegate 以接收待投递
        // 事件。代理代凭落盘映射按原代理重建；映射缺失（不该发生）就
        // 按直连重建，只影响这份会话日后新任务的代理，老任务的事件
        // 投递不受影响。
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
        cancellation: CancellationFlag,
        onProgress: (@Sendable (DownloadProgress) -> Void)?
    ) async throws -> Int64 {
        if cancellation.isCancelled || Task.isCancelled {
            throw DownloadEngineError.cancelled
        }

        // 开下这一刻选当前代理那代会话：中途改代理后新任务走新代理，
        // 在飞的任务留在旧代跑完。续传数据也进当前代，代理同理热切换。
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
        let size = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? Int64) ?? 0
        do {
            try? FileManager.default.removeItem(at: entry.targetURL)
            try FileManager.default.moveItem(at: location, to: entry.targetURL)
            stateLock.withLock { entry.finishOutcome = .success(size) }
        } catch {
            stateLock.withLock { entry.finishOutcome = .failure(error) }
        }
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
            // 若因系统中断或网络错误附带了续传数据，取出后在锁外落盘避免持锁执行磁盘 I/O。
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
