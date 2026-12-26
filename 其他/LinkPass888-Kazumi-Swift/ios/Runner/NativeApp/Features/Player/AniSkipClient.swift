import Foundation
import Synchronization

enum AniSkipClient {
    private static let mapPath = "/bangumi-mal.min.json"
    private static let shardPath = "/shards"
    private static let mapMaxAge: TimeInterval = 7 * 24 * 60 * 60

    private static let sessionProvider = ProxyAwareURLSession {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        KazumiNetworkPolicy.applyProxy(to: configuration)
        return configuration
    }

    private static var session: URLSession { sessionProvider.session }

    // MARK: - bangumi id -> mal id

    private final class MapDownload: @unchecked Sendable {
        let task: Task<[Int: Int], Error>
        init(task: Task<[Int: Int], Error>) { self.task = task }
    }

    private struct MapState {
        var mapDownload: MapDownload? = nil
        var shards: [Int: [Int: Int]] = [:]
    }
    private static let mapState = Mutex(MapState())

    private static func downloadOrCreate() -> MapDownload {
        mapState.withLock { state in
            if let existing = state.mapDownload { return existing }
            let created = MapDownload(task: Task { try await loadMap() })
            state.mapDownload = created
            return created
        }
    }

    private static func clearDownloadIfCurrent(_ download: MapDownload) {
        mapState.withLock { state in
            if state.mapDownload === download { state.mapDownload = nil }
        }
    }

    private static func cachedShard(_ shard: Int) -> [Int: Int]? {
        mapState.withLock { $0.shards[shard] }
    }

    private static func storeShard(_ shard: Int, _ map: [Int: Int]) {
        mapState.withLock { $0.shards[shard] = map }
    }

    static func malID(for bangumiID: Int) async -> Int? {
        guard bangumiID > 0 else { return nil }
        let download = downloadOrCreate()
        do {
            let map = try await download.task.value
            if let mal = map[bangumiID] { return mal }
            return await lookupShard(bangumiID)
        } catch {
            clearDownloadIfCurrent(download)
            return nil
        }
    }

    private static func loadMap() async throws -> [Int: Int] {
        let cache = mapCacheURL
        let fresh = fileAge(cache).map { $0 < mapMaxAge } ?? false
        if !fresh {
            do {
                let map = parseMap(try await get(path: mapPath))
                write(map, to: cache)
                return map
            } catch {
                KazumiLogBuffer.player("AniSkip: bangumi-mal 表下载失败")
            }
        }
        if let stored = read(cache) { return stored }
        return [:]
    }

    private static func lookupShard(_ bangumiID: Int) async -> Int? {
        let shard = bangumiID % 100
        if let cached = cachedShard(shard) { return cached[bangumiID] }

        let cache = shardCacheURL(shard)
        if fileAge(cache).map({ $0 < mapMaxAge }) ?? false {
            let stored = read(cache)
            storeShard(shard, stored ?? [:])
            return stored?[bangumiID]
        }
        let map = parseMap((try? await get(path: "\(shardPath)/\(shard).json")) ?? Data())
        write(map, to: cache)
        storeShard(shard, map)
        return map[bangumiID]
    }

    // MARK: - 查区间

    static func lookup(bangumiID: Int, episode: Int, duration: Double) async -> SkipSegments {
        guard bangumiID > 0, episode > 0 else { return .empty }
        guard let malID = await malID(for: bangumiID) else { return .empty }

        var components = URLComponents(string: "https://api.aniskip.com/v2/skip-times/\(malID)/\(episode)")
        components?.queryItems = [
            URLQueryItem(name: "types[]", value: "op"),
            URLQueryItem(name: "types[]", value: "ed"),
            URLQueryItem(name: "types[]", value: "mixed-op"),
            URLQueryItem(name: "types[]", value: "mixed-ed")
        ]
        if duration > 0 {
            components?.queryItems?.append(
                URLQueryItem(name: "episodeLength", value: "\(Int(duration.rounded()))")
            )
        }
        guard let url = components?.url else { return .empty }

        do {
            let (data, response) = try await session.data(from: url)
            if let http = response as? HTTPURLResponse, http.statusCode == 404 {
                return .empty
            }
            return parseResponse(data)
        } catch {
            KazumiLogBuffer.player("AniSkip: 查询失败")
            return .empty
        }
    }

    // MARK: - 解析

    private static func parseResponse(_ data: Data) -> SkipSegments {
        guard
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            root["found"] as? Bool == true,
            let results = root["results"] as? [[String: Any]]
        else { return .empty }

        var opening: SkipRange?
        var ending: SkipRange?
        for result in results {
            guard
                let interval = result["interval"] as? [String: Any],
                let start = (interval["startTime"] as? NSNumber)?.doubleValue,
                let end = (interval["endTime"] as? NSNumber)?.doubleValue,
                end > start
            else { continue }
            let range = SkipRange(start: start, end: end, source: .aniskip)
            switch result["skipType"] as? String {
            case "op", "mixed-op":
                if opening == nil { opening = range }
            case "ed", "mixed-ed":
                if ending == nil { ending = range }
            default:
                continue
            }
        }
        return SkipSegments(opening: opening, ending: ending)
    }

    private static func parseMap(_ data: Data) -> [Int: Int] {
        guard
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        var result: [Int: Int] = [:]
        for (key, value) in root {
            guard
                let bangumi = Int(key),
                let mal = (value as? NSNumber)?.intValue,
                mal > 0
            else { continue }
            result[bangumi] = mal
        }
        return result
    }

    // MARK: - 落盘

    private static var supportDirectory: URL {
        let support = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let directory = support
            .appendingPathComponent("Kazumi", isDirectory: true)
            .appendingPathComponent("skip", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static var mapCacheURL: URL {
        supportDirectory.appendingPathComponent("bangumi_mal.json")
    }

    private static func shardCacheURL(_ shard: Int) -> URL {
        supportDirectory
            .appendingPathComponent("shards", isDirectory: true)
            .appendingPathComponent("\(shard).json")
    }

    private static func fileAge(_ url: URL) -> TimeInterval? {
        guard
            let modified = try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]
                as? Date
        else { return nil }
        return Date().timeIntervalSince(modified)
    }

    private static func read(_ url: URL) -> [Int: Int]? {
        guard
            let data = try? Data(contentsOf: url),
            (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) != nil
        else { return nil }
        let map = parseMap(data)
        return map.isEmpty ? nil : map
    }

    private static func write(_ map: [Int: Int], to url: URL) {
        guard
            let data = try? JSONSerialization.data(withJSONObject: map.mapKeys { String($0) })
        else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - 网络

    private static func get(path: String) async throws -> Data {
        let candidates = RulesRepoClient.bangumiMalURLs(relativePath: "data" + path)
        guard !candidates.isEmpty else {
            throw URLError(.badURL)
        }
        var lastError: Error = URLError(.badServerResponse)
        for url in candidates {
            do {
                let (data, response) = try await session.data(from: url)
                if let http = response as? HTTPURLResponse {
                    if (200...299).contains(http.statusCode) {
                        return data
                    }
                    lastError = URLError(.badServerResponse)
                    if http.statusCode != 404 { break }
                    continue
                }
                return data
            } catch {
                lastError = error
                break
            }
        }
        throw lastError
    }
}

private extension Dictionary {
    func mapKeys<T>(_ transform: (Key) throws -> T) rethrows -> [T: Value] {
        var result: [T: Value] = [:]
        for (key, value) in self {
            result[try transform(key)] = value
        }
        return result
    }
}
