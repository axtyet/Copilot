import Foundation

@MainActor
final class EpisodeMediaResolver {
    struct Result: Sendable {
        var url: String
        var format: VideoSourceFormat
    }

    private let graceAfterLoad: Duration = .seconds(6)

    func resolve(
        pageURL: String,
        useLegacyParser: Bool,
        pluginName: String,
        timeout: Duration = .seconds(45),
        cancellation: CancellationFlag
    ) async throws -> Result {
        if cancellation.isCancelled || Task.isCancelled {
            throw DownloadError.cancelled
        }

        let sniffer = VideoSourceWebView()
        let waiter = ResolveWaiter()
        var timeoutTask: Task<Void, Never>?
        var loadTask: Task<Void, Never>?
        var cancelToken: UUID?

        defer {
            if let token = cancelToken {
                cancellation.removeCancelHandler(token)
            }
            waiter.cancelGraceTask()
            timeoutTask?.cancel()
            loadTask?.cancel()
            sniffer.onVideoURLParser = nil
            sniffer.onPageLoaded = nil
            sniffer.releaseMedia()
            sniffer.dispose()
        }

        let graceDuration = graceAfterLoad
        sniffer.onVideoURLParser = { event in
            guard !event.url.isEmpty else { return }
            waiter.finish(with: .success(.init(url: event.url, format: event.format)))
        }
        sniffer.onPageLoaded = {
            waiter.scheduleGraceTimeout(after: graceDuration)
        }

        cancelToken = cancellation.addCancelHandler {
            waiter.finish(with: .failure(DownloadError.cancelled))
        }

        timeoutTask = Task {
            do {
                try await Task.sleep(for: timeout)
                waiter.finish(with: .failure(DownloadError.timedOut))
            } catch {
            }
        }

        sniffer.configureSession(pluginName: pluginName, url: pageURL)
        loadTask = Task { @MainActor in
            await sniffer.load(url: pageURL, useLegacyParser: useLegacyParser)
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiter.attach(continuation)
                if cancellation.isCancelled || Task.isCancelled {
                    waiter.finish(with: .failure(DownloadError.cancelled))
                }
            }
        } onCancel: {
            waiter.finish(with: .failure(DownloadError.cancelled))
        }
    }
}

private final class ResolveWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<EpisodeMediaResolver.Result, Error>?
    private var pendingOutcome: Swift.Result<EpisodeMediaResolver.Result, Error>?
    private var graceTask: Task<Void, Never>?
    private var finished = false

    func attach(_ continuation: CheckedContinuation<EpisodeMediaResolver.Result, Error>) {
        var immediate: Swift.Result<EpisodeMediaResolver.Result, Error>?
        lock.lock()
        if let pending = pendingOutcome {
            pendingOutcome = nil
            immediate = pending
        } else if !finished {
            self.continuation = continuation
        }
        lock.unlock()
        if let immediate {
            continuation.resume(with: immediate)
        }
    }

    func finish(with outcome: Swift.Result<EpisodeMediaResolver.Result, Error>) {
        let toResume: CheckedContinuation<EpisodeMediaResolver.Result, Error>?
        let graceToCancel: Task<Void, Never>?
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        graceToCancel = graceTask
        graceTask = nil
        if let cont = continuation {
            continuation = nil
            toResume = cont
        } else {
            pendingOutcome = outcome
            toResume = nil
        }
        lock.unlock()

        graceToCancel?.cancel()
        toResume?.resume(with: outcome)
    }

    func scheduleGraceTimeout(after duration: Duration) {
        lock.lock()
        guard !finished, graceTask == nil else {
            lock.unlock()
            return
        }
        let task = Task { [weak self] in
            do {
                try await Task.sleep(for: duration)
                self?.finish(with: .failure(DownloadEngineError.notMedia))
            } catch {
            }
        }
        graceTask = task
        lock.unlock()
    }

    func cancelGraceTask() {
        lock.lock()
        let task = graceTask
        graceTask = nil
        lock.unlock()
        task?.cancel()
    }
}

enum DownloadError: LocalizedError {
    case timedOut
    case cancelled
    case pluginMissing(String)

    var errorDescription: String? {
        switch self {
        case .timedOut: String(localized: "没等到视频地址，网页加载太慢或者要人点一下")
        case .cancelled: String(localized: "已取消")
        case .pluginMissing(let name): String(localized: "规则「\(String(describing: name))」不在了，没法解析这一集")
        }
    }
}
