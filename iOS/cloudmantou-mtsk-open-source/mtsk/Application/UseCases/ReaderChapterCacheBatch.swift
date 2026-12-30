import Foundation

struct ReaderChapterCacheRequest: Sendable {
    let chapter: ChapterItem
    let nextChapterURL: String?
    let bookContext: [String: String]
}

struct ReaderChapterCacheProgress: Equatable, Sendable {
    let total: Int
    var alreadyCached = 0
    var saved = 0
    var failed = 0

    var completed: Int { alreadyCached + saved + failed }
}

struct ReaderChapterCacheReport {
    struct Failure: Identifiable {
        let id: Int
        let request: ReaderChapterCacheRequest
        let reason: String
    }

    let progress: ReaderChapterCacheProgress
    let failures: [Failure]
    let pending: [ReaderChapterCacheRequest]
    let wasCancelled: Bool

    var retryRequests: [ReaderChapterCacheRequest] { pending + failures.map(\.request) }

    var message: String {
        if wasCancelled { return String(localized: "已停止缓存，已保留 \(progress.saved) 章新增缓存。") }
        if progress.total == 0 { return String(localized: "没有可缓存的后续章节。") }
        if progress.alreadyCached == progress.total { return String(localized: "所选章节均已缓存。") }
        return String(localized: "新增 \(progress.saved) 章，已有 \(progress.alreadyCached) 章，失败 \(progress.failed) 章。")
    }
}

@MainActor
enum ReaderChapterCacheBatch {
    private enum Outcome: Sendable {
        case existing
        case saved
        case failed(String)
        case cancelled
    }

    static func run(
        requests: [ReaderChapterCacheRequest],
        maxConcurrency: Int = 2,
        cachedIDs: ([ReaderChapterCacheRequest]) async -> Set<String>,
        cache: @escaping @Sendable (ReaderChapterCacheRequest) async throws -> Bool,
        onProgress: (ReaderChapterCacheProgress) -> Void
    ) async -> ReaderChapterCacheReport {
        var progress = ReaderChapterCacheProgress(total: requests.count)
        onProgress(progress)

        let alreadyCached = await cachedIDs(requests)
        let remaining = requests.indices.filter { !alreadyCached.contains(requests[$0].chapter.id) }
        progress.alreadyCached = requests.count - remaining.count
        onProgress(progress)
        var pending = Set(remaining)
        var failures: [ReaderChapterCacheReport.Failure] = []

        await withTaskGroup(of: (Int, Outcome).self) { group in
            var indices = remaining.makeIterator()

            func enqueue() {
                guard !Task.isCancelled, let index = indices.next() else { return }
                let request = requests[index]
                group.addTask {
                    do {
                        try Task.checkCancellation()
                        return (index, try await cache(request) ? .existing : .saved)
                    } catch is CancellationError {
                        return (index, .cancelled)
                    } catch {
                        if Task.isCancelled { return (index, .cancelled) }
                        return (index, .failed(error.localizedDescription))
                    }
                }
            }

            let workerLimit = max(1, maxConcurrency)
            for _ in 0..<workerLimit {
                enqueue()
            }
            for await (index, outcome) in group {
                switch outcome {
                case .existing:
                    progress.alreadyCached += 1
                    pending.remove(index)
                case .saved:
                    progress.saved += 1
                    pending.remove(index)
                case .failed(let reason):
                    progress.failed += 1
                    pending.remove(index)
                    failures.append(.init(id: index, request: requests[index], reason: reason))
                case .cancelled:
                    enqueue()
                    continue
                }
                onProgress(progress)
                enqueue()
            }
        }
        return ReaderChapterCacheReport(
            progress: progress, failures: failures.sorted { $0.id < $1.id },
            pending: remaining.filter { pending.contains($0) }.map { requests[$0] },
            wasCancelled: Task.isCancelled || !pending.isEmpty
        )
    }
}
