import Foundation

@MainActor
final class BangumiSubjectCache {
    static let shared = BangumiSubjectCache()

    private static let infoMaxAge: TimeInterval = 24 * 60 * 60
    private static let episodesMaxAge: TimeInterval = 24 * 60 * 60

    private var items: [Int: BangumiItem] = [:]
    private var episodes: [Int: [BangumiEpisode]] = [:]
    private var infoSavedAt: [Int: TimeInterval] = [:]
    private var episodesSavedAt: [Int: TimeInterval] = [:]
    private var diskHydratedIDs: Set<Int> = []

    private let directory: URL
    private let decoder = JSONDecoder()
    private let diskStore: DiskStore

    private init() {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = support
            .appendingPathComponent("Kazumi", isDirectory: true)
            .appendingPathComponent("subjects", isDirectory: true)
        directory = dir
        diskStore = DiskStore(directory: dir)
    }

    // MARK: - 读

    func memoryItem(for bangumiID: Int) -> BangumiItem? { items[bangumiID] }

    func memoryEpisodes(for bangumiID: Int) -> [BangumiEpisode]? { episodes[bangumiID] }

    func cachedItemAsync(for bangumiID: Int) async -> BangumiItem? {
        if let item = items[bangumiID] { return item }
        guard !diskHydratedIDs.contains(bangumiID) else { return nil }
        let loaded = await diskStore.loadSubject(
            bangumiID,
            infoMaxAge: Self.infoMaxAge,
            episodesMaxAge: Self.episodesMaxAge
        )
        applyHydrated(loaded, for: bangumiID)
        return items[bangumiID]
    }

    @discardableResult
    func hydrateEpisodesAsync(for bangumiID: Int) async -> Bool {
        if episodes[bangumiID] != nil { return false }
        guard !diskHydratedIDs.contains(bangumiID) else { return false }
        let loaded = await diskStore.loadSubject(
            bangumiID,
            infoMaxAge: Self.infoMaxAge,
            episodesMaxAge: Self.episodesMaxAge
        )
        applyHydrated(loaded, for: bangumiID)
        return episodes[bangumiID] != nil
    }

    func item(for bangumiID: Int) -> BangumiItem? {
        if let item = items[bangumiID] { return item }
        hydrateFromDiskIfNeeded(bangumiID)
        return items[bangumiID]
    }

    func episodes(for bangumiID: Int) -> [BangumiEpisode]? {
        if let episodes = episodes[bangumiID] { return episodes }
        hydrateFromDiskIfNeeded(bangumiID)
        return episodes[bangumiID]
    }

    func needsInfoRefresh(_ bangumiID: Int) -> Bool {
        if infoSavedAt[bangumiID] == nil {
            hydrateFromDiskIfNeeded(bangumiID)
        }
        guard let savedAt = infoSavedAt[bangumiID] else {
            return true
        }
        return Date().timeIntervalSince1970 - savedAt > Self.infoMaxAge
    }

    func needsEpisodesRefresh(_ bangumiID: Int) -> Bool {
        if episodesSavedAt[bangumiID] == nil {
            hydrateFromDiskIfNeeded(bangumiID)
        }
        guard let savedAt = episodesSavedAt[bangumiID] else {
            return true
        }
        return Date().timeIntervalSince1970 - savedAt > Self.episodesMaxAge
    }

    // MARK: - 写

    func remember(_ item: BangumiItem) {
        if items[item.id] == nil { items[item.id] = item }
    }

    func remember(_ list: [BangumiItem]) {
        for item in list { remember(item) }
    }

    func store(info json: JSONValue, for bangumiID: Int) {
        let item = BangumiItem.fromJSON(json)
        guard !item.displayName.isEmpty else { return }
        let savedAt = Date().timeIntervalSince1970
        items[bangumiID] = item
        infoSavedAt[bangumiID] = savedAt
        let store = diskStore
        Task(priority: .utility) {
            await store.saveInfo(json, savedAt: savedAt, for: bangumiID)
        }
    }

    func store(episodes list: [JSONValue], for bangumiID: Int) {
        let savedAt = Date().timeIntervalSince1970
        episodes[bangumiID] = list.map { BangumiEpisode.fromJSON($0) }
        episodesSavedAt[bangumiID] = savedAt
        let store = diskStore
        Task(priority: .utility) {
            await store.saveEpisodes(list, savedAt: savedAt, for: bangumiID)
        }
    }

    // MARK: - 磁盘

    private struct Payload: Codable {
        var info: AnyCodableJSON?
        var infoSavedAt: TimeInterval?
        var episodes: [AnyCodableJSON]?
        var episodesSavedAt: TimeInterval?
    }

    private struct LoadedSubject: Sendable {
        var item: BangumiItem?
        var infoSavedAt: TimeInterval?
        var episodes: [BangumiEpisode]?
        var episodesSavedAt: TimeInterval?
    }

    private func fileURL(_ bangumiID: Int) -> URL {
        directory.appendingPathComponent("\(bangumiID).json")
    }

    private func hydrateFromDiskIfNeeded(_ bangumiID: Int) {
        guard !diskHydratedIDs.contains(bangumiID) else { return }
        let loaded = Self.parsePayloadData(
            try? Data(contentsOf: fileURL(bangumiID)),
            decoder: decoder,
            infoMaxAge: Self.infoMaxAge,
            episodesMaxAge: Self.episodesMaxAge
        )
        applyHydrated(loaded, for: bangumiID)
    }

    private func applyHydrated(_ loaded: LoadedSubject?, for bangumiID: Int) {
        diskHydratedIDs.insert(bangumiID)
        guard let loaded else { return }
        if items[bangumiID] == nil, let item = loaded.item {
            items[bangumiID] = item
        }
        if infoSavedAt[bangumiID] == nil, let savedAt = loaded.infoSavedAt {
            infoSavedAt[bangumiID] = savedAt
        }
        if episodes[bangumiID] == nil, let list = loaded.episodes {
            episodes[bangumiID] = list
        }
        if episodesSavedAt[bangumiID] == nil, let savedAt = loaded.episodesSavedAt {
            episodesSavedAt[bangumiID] = savedAt
        }
    }

    private nonisolated static func parsePayloadData(
        _ data: Data?,
        decoder: JSONDecoder,
        infoMaxAge: TimeInterval,
        episodesMaxAge: TimeInterval
    ) -> LoadedSubject? {
        guard let data, let payload = try? decoder.decode(Payload.self, from: data) else {
            return nil
        }
        let now = Date().timeIntervalSince1970
        var parsedItem: BangumiItem?
        if let info = payload.info,
           let savedAt = payload.infoSavedAt,
           now - savedAt < infoMaxAge {
            let item = BangumiItem.fromJSON(JSONValue(any: info.value))
            if !item.displayName.isEmpty {
                parsedItem = item
            }
        }
        var parsedEpisodes: [BangumiEpisode]?
        if let raw = payload.episodes,
           let savedAt = payload.episodesSavedAt,
           now - savedAt < episodesMaxAge {
            let parsed = raw.map { BangumiEpisode.fromJSON(JSONValue(any: $0.value)) }
            if parsed.contains(where: { !$0.airdate.isEmpty }) {
                parsedEpisodes = parsed
            }
        }
        return LoadedSubject(
            item: parsedItem,
            infoSavedAt: payload.infoSavedAt,
            episodes: parsedEpisodes,
            episodesSavedAt: payload.episodesSavedAt
        )
    }

    private actor DiskStore {
        private let directory: URL
        private let decoder = JSONDecoder()
        private let encoder = JSONEncoder()

        init(directory: URL) {
            self.directory = directory
        }

        private func fileURL(_ bangumiID: Int) -> URL {
            directory.appendingPathComponent("\(bangumiID).json")
        }

        func loadSubject(
            _ bangumiID: Int,
            infoMaxAge: TimeInterval,
            episodesMaxAge: TimeInterval
        ) -> LoadedSubject? {
            BangumiSubjectCache.parsePayloadData(
                try? Data(contentsOf: fileURL(bangumiID)),
                decoder: decoder,
                infoMaxAge: infoMaxAge,
                episodesMaxAge: episodesMaxAge
            )
        }

        func saveInfo(_ json: JSONValue, savedAt: TimeInterval, for bangumiID: Int) {
            var payload = loadPayload(bangumiID) ?? Payload()
            payload.info = AnyCodableJSON(json.foundationObject)
            payload.infoSavedAt = savedAt
            save(payload, for: bangumiID)
        }

        func saveEpisodes(_ list: [JSONValue], savedAt: TimeInterval, for bangumiID: Int) {
            var payload = loadPayload(bangumiID) ?? Payload()
            payload.episodes = list.map { AnyCodableJSON($0.foundationObject) }
            payload.episodesSavedAt = savedAt
            save(payload, for: bangumiID)
        }

        private func loadPayload(_ bangumiID: Int) -> Payload? {
            guard let data = try? Data(contentsOf: fileURL(bangumiID)) else { return nil }
            return try? decoder.decode(Payload.self, from: data)
        }

        private func save(_ payload: Payload, for bangumiID: Int) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard let data = try? encoder.encode(payload) else { return }
            try? data.write(to: fileURL(bangumiID), options: .atomic)
        }
    }
}

struct AnyCodableJSON: Codable {
    var value: Any

    init(_ value: Any) { self.value = value }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = NSNull()
        } else if let bool = try? container.decode(Bool.self) {
            value = bool
        } else if let int = try? container.decode(Int.self) {
            value = int
        } else if let double = try? container.decode(Double.self) {
            value = double
        } else if let string = try? container.decode(String.self) {
            value = string
        } else if let array = try? container.decode([AnyCodableJSON].self) {
            value = array.map(\.value)
        } else if let object = try? container.decode([String: AnyCodableJSON].self) {
            value = object.mapValues(\.value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: String(localized: "无法识别的 JSON 值")
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
        case is NSNull:
            try container.encodeNil()
        case let bool as Bool:
            try container.encode(bool)
        case let int as Int:
            try container.encode(int)
        case let double as Double:
            try container.encode(double)
        case let string as String:
            try container.encode(string)
        case let array as [Any]:
            try container.encode(array.map(AnyCodableJSON.init))
        case let object as [String: Any]:
            try container.encode(object.mapValues(AnyCodableJSON.init))
        default:
            try container.encodeNil()
        }
    }
}
