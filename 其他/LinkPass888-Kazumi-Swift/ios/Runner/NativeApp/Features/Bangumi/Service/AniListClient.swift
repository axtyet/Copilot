import Foundation

struct AniListAiring: Codable, Sendable {
    var airingAt: Int
    var episode: Int?
    var finished: Bool
    var fetchedAt: Int

    func isFresh(at now: Date) -> Bool {
        !finished && now.millisecondsSinceEpoch < airingAt
    }

    var currentEpisode: Int? {
        guard let episode, episode > 1 else { return nil }
        return episode - 1
    }

    func isExpired(at now: Date, maxAge: TimeInterval) -> Bool {
        now.millisecondsSinceEpoch > airingAt + Int(maxAge * 1000)
    }
}

extension Date {
    var millisecondsSinceEpoch: Int { Int(timeIntervalSince1970 * 1000) }
}

@MainActor
final class AniListClient {
    static let shared = AniListClient()

    private static let endpoint = URL(string: "https://graphql.anilist.co")!
    private static let maxAge: TimeInterval = 8 * 24 * 60 * 60
    private static let batchSize = 25

    private var memory: [Int: AniListAiring] = [:]
    private var pendingIDs: Set<Int> = []
    private var queuedIDs: Set<Int> = []
    private var loading: Task<Void, Never>?
    private var diskLoaded = false
    private var diskLoadTask: Task<Void, Never>?
    private let sessionProvider: ProxyAwareURLSession
    private var session: URLSession { sessionProvider.session }
    private let cacheDirectory: URL
    private let cacheURL: URL

    private init() {
        sessionProvider = ProxyAwareURLSession {
            let configuration = URLSessionConfiguration.default
            configuration.timeoutIntervalForRequest = 15
            KazumiNetworkPolicy.applyProxy(to: configuration)
            return configuration
        }

        let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let directory = support
            .appendingPathComponent("Kazumi", isDirectory: true)
            .appendingPathComponent("update_times", isDirectory: true)
        cacheDirectory = directory
        cacheURL = directory.appendingPathComponent("anilist.json")
    }

    // MARK: - 读缓存

    func cached(_ bangumiID: Int, now: Date = Date()) -> AniListAiring? {
        guard let airing = memory[bangumiID] else { return nil }
        guard !airing.isExpired(at: now, maxAge: Self.maxAge) else { return nil }
        return airing.isFresh(at: now) ? airing : nil
    }

    func staleCached(_ bangumiID: Int, now: Date = Date()) -> AniListAiring? {
        guard let airing = memory[bangumiID] else { return nil }
        guard !airing.isExpired(at: now, maxAge: Self.maxAge) else { return nil }
        return airing
    }

    // MARK: - 加载

    func ensureLoaded(_ bangumiIDs: [Int], malIDs: [Int: Int]) async {
        await loadDiskCacheIfNeeded()
        let now = Date()
        var missing = bangumiIDs.filter { needsRefresh($0, now: now) }
        missing.append(contentsOf: pendingIDs)
        let unique = Array(Set(missing)).filter { malIDs[$0] != nil }
        guard !unique.isEmpty else { return }

        if let running = loading {
            queuedIDs.formUnion(unique)
            await running.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.drain(unique, malIDs: malIDs)
        }
        loading = task
        await task.value
        loading = nil
    }

    private func needsRefresh(_ bangumiID: Int, now: Date) -> Bool {
        if pendingIDs.contains(bangumiID) { return true }
        guard let airing = memory[bangumiID] else { return true }
        if airing.isExpired(at: now, maxAge: Self.maxAge) { return false }
        return !airing.finished && !airing.isFresh(at: now)
    }

    private func drain(_ firstBatch: [Int], malIDs: [Int: Int]) async {
        var batch = firstBatch
        while !batch.isEmpty {
            await loadAll(batch, malIDs: malIDs)
            let now = Date()
            batch = queuedIDs.filter { needsRefresh($0, now: now) && malIDs[$0] != nil }
            queuedIDs.removeAll()
        }
        saveDiskCache()
    }

    private func loadAll(_ ids: [Int], malIDs: [Int: Int]) async {
        var index = 0
        while index < ids.count {
            let end = min(index + Self.batchSize, ids.count)
            let slice = Array(ids[index..<end])
            index = end
            let result = await fetchBatch(slice, malIDs: malIDs)
            let now = Date().millisecondsSinceEpoch
            for (bangumiID, payload) in result {
                memory[bangumiID] = AniListAiring(
                    airingAt: payload.airingAt,
                    episode: payload.episode,
                    finished: payload.finished,
                    fetchedAt: now
                )
                pendingIDs.remove(bangumiID)
            }
            for id in slice where result[id] == nil {
                pendingIDs.insert(id)
            }
            if end < ids.count {
                try? await Task.sleep(for: .milliseconds(600))
            }
        }
    }

    private struct Payload: Sendable {
        var airingAt: Int
        var episode: Int?
        var finished: Bool
    }

    private func fetchBatch(_ bangumiIDs: [Int], malIDs: [Int: Int]) async -> [Int: Payload] {
        var aliasToBangumi: [String: Int] = [:]
        var variables: [String: Int] = [:]
        var index = 0
        for bangumiID in bangumiIDs {
            guard let malID = malIDs[bangumiID] else { continue }
            aliasToBangumi["m\(index)"] = bangumiID
            variables["mal\(index)"] = malID
            index += 1
        }
        guard !aliasToBangumi.isEmpty else { return [:] }

        let fields = aliasToBangumi.keys.map { alias in
            "\(alias): Media(idMal: $mal\(alias.dropFirst()), type: ANIME) { episodes nextAiringEpisode { episode airingAt } }"
        }.joined(separator: "\n")
        let declarations = variables.keys.map { "$\($0): Int" }.joined(separator: ", ")
        let query = "query (\(declarations)) {\n\(fields)\n}"
        let capturedVariables = variables

        let bodyData = try? JSONSerialization.data(withJSONObject: [
            "query": query,
            "variables": capturedVariables,
        ])

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Kazumi-Swift/1.0", forHTTPHeaderField: "User-Agent")
        request.httpBody = bodyData

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse
        else { return [:] }

        if http.statusCode == 429 {
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                ?? http.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(Double.init).map {
                    max(1, $0 - Date().timeIntervalSince1970)
                }
                ?? 30
            try? await Task.sleep(for: .seconds(min(max(retryAfter, 1), 60)))
            return [:]
        }
        guard (200...299).contains(http.statusCode) else { return [:] }

        let aliases = aliasToBangumi
        return await Self.parseBatchResponse(data, aliasToBangumi: aliases)
    }

    private nonisolated static func parseBatchResponse(
        _ data: Data,
        aliasToBangumi: [String: Int]
    ) async -> [Int: Payload] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any]
        else { return [:] }

        var result: [Int: Payload] = [:]
        let fetchedAt = Date().millisecondsSinceEpoch
        for (alias, bangumiID) in aliasToBangumi {
            guard let media = payload[alias] as? [String: Any] else { continue }
            if let next = media["nextAiringEpisode"] as? [String: Any],
               let airingAt = next["airingAt"] as? Int {
                result[bangumiID] = Payload(
                    airingAt: airingAt * 1000,
                    episode: next["episode"] as? Int,
                    finished: false
                )
            } else {
                result[bangumiID] = Payload(airingAt: fetchedAt, episode: media["episodes"] as? Int, finished: true)
            }
        }
        return result
    }

    // MARK: - 磁盘缓存

    private struct DiskPayload: Codable, Sendable {
        var entries: [String: AniListAiring]
    }

    nonisolated private static func loadDiskEntries(from url: URL, maxAge: TimeInterval) async -> [Int: AniListAiring] {
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(DiskPayload.self, from: data)
        else { return [:] }
        let now = Date()
        var fresh: [Int: AniListAiring] = [:]
        fresh.reserveCapacity(payload.entries.count)
        for (key, airing) in payload.entries {
            guard let bangumiID = Int(key) else { continue }
            guard !airing.isExpired(at: now, maxAge: maxAge) else { continue }
            fresh[bangumiID] = airing
        }
        return fresh
    }

    nonisolated private static func writeDiskCache(payload: DiskPayload, dir: URL, url: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func loadDiskCacheIfNeeded() async {
        if diskLoaded { return }
        if let existing = diskLoadTask {
            await existing.value
            return
        }
        let url = cacheURL
        let maxAge = Self.maxAge
        let task = Task { [weak self] in
            let loaded = await Self.loadDiskEntries(from: url, maxAge: maxAge)
            guard let self else { return }
            for (bangumiID, airing) in loaded where self.memory[bangumiID] == nil {
                self.memory[bangumiID] = airing
            }
            self.diskLoaded = true
        }
        diskLoadTask = task
        await task.value
        diskLoadTask = nil
    }

    private func saveDiskCache() {
        var entries: [String: AniListAiring] = [:]
        let now = Date()
        for (bangumiID, airing) in memory where !airing.isExpired(at: now, maxAge: Self.maxAge) {
            entries["\(bangumiID)"] = airing
        }
        let payload = DiskPayload(entries: entries)
        let dir = cacheDirectory
        let url = cacheURL
        Task {
            await Self.writeDiskCache(payload: payload, dir: dir, url: url)
        }
    }
}
