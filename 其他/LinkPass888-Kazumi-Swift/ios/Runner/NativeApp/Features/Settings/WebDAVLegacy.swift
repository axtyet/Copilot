import Foundation

enum WebDAVLegacy {
    static let historyFolder = "history"
    static let historySnapshotPath = "history/snapshot.json"
    static let shieldFolder = "danmakuShield"

    // MARK: - 观看记录

    private struct Snapshot: Decodable {
        struct Item: Decodable {
            struct Bangumi: Decodable {
                let id: Int
                let name: String?
                let nameCn: String?
                let images: [String: String]?
            }

            struct Progress: Decodable {
                let episode: Int?
                let road: Int?
                let progressMs: Double?
                let updatedAtMs: Double?
            }

            let bangumiItem: Bangumi
            let lastWatchEpisode: Int?
            let adapterName: String?
            let lastWatchTime: Double?
            let lastWatchEpisodeName: String?
            let progresses: [String: Progress]?
        }

        let histories: [Item]
    }

    struct LegacyHistory: Sendable {
        var records: [WatchRecord] = []
        var raw: Data?
    }

    static func history(client: WebDAVClient) async throws -> LegacyHistory {
        guard let data = try await client.rawDownload(path: historySnapshotPath) else {
            return LegacyHistory()
        }
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        let records: [WatchRecord] = snapshot.histories.compactMap { item in
            let episode = item.lastWatchEpisode ?? 0
            let updatedMs = item.lastWatchTime ?? 0
            guard item.bangumiItem.id > 0 else { return nil }
            let nameCn = item.bangumiItem.nameCn?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = item.bangumiItem.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let images = item.bangumiItem.images ?? [:]
            let cover = images["large"] ?? images["common"] ?? images["medium"] ?? images["small"] ?? ""
            var progresses: [String: EpisodeProgress] = [:]
            for (slot, progress) in item.progresses ?? [:] {
                let number = progress.episode ?? Int(slot) ?? 0
                guard number > 0 else { continue }
                progresses[String(number)] = EpisodeProgress(
                    episode: number,
                    road: progress.road ?? 0,
                    progressSeconds: max(progress.progressMs ?? 0, 0) / 1000,
                    updatedAt: Date(timeIntervalSince1970: max(progress.updatedAtMs ?? updatedMs, 0) / 1000)
                )
            }
            return WatchRecord(
                bangumiID: item.bangumiItem.id,
                bangumiName: nameCn.isEmpty ? name : nameCn,
                imageURL: cover,
                sourceRuleName: item.adapterName ?? "",
                episodeTitle: item.lastWatchEpisodeName ?? "",
                episodeNumber: episode,
                durationSeconds: 0,
                updatedAt: Date(timeIntervalSince1970: max(updatedMs, 0) / 1000),
                progresses: progresses
            )
        }
        return LegacyHistory(records: records, raw: data)
    }

    // MARK: - 弹幕屏蔽词

    struct ShieldEntry: Sendable, Equatable {
        let rule: String
        let updatedAt: Int
        let deviceId: String
        let deleted: Bool
    }

    struct ShieldState: Sendable {
        private(set) var entries: [String: ShieldEntry] = [:]
        private(set) var order: [String] = []

        var rules: [String] {
            order.compactMap { entries[$0] }.filter { !$0.deleted }.map(\.rule)
        }

        var latestTimestamp: Int {
            entries.values.reduce(0) { max($0, $1.updatedAt) }
        }

        private static func wins(_ candidate: ShieldEntry, over current: ShieldEntry) -> Bool {
            if candidate.updatedAt != current.updatedAt {
                return candidate.updatedAt > current.updatedAt
            }
            if candidate.deviceId != current.deviceId {
                return candidate.deviceId > current.deviceId
            }
            return (candidate.deleted ? 1 : 0) > (current.deleted ? 1 : 0)
        }

        mutating func insert(_ entry: ShieldEntry) {
            if let current = entries[entry.rule] {
                if Self.wins(entry, over: current) { entries[entry.rule] = entry }
            } else {
                entries[entry.rule] = entry
                order.append(entry.rule)
            }
        }

        mutating func merge(_ other: ShieldState) {
            for rule in other.order {
                guard let entry = other.entries[rule] else { continue }
                insert(entry)
            }
        }

        func encoded() throws -> Data {
            let sorted = order.compactMap { entries[$0] }.sorted { $0.rule < $1.rule }
            let json: [String: Any] = [
                "version": 1,
                "entries": sorted.map { entry in
                    [
                        "rule": entry.rule,
                        "updatedAt": entry.updatedAt,
                        "deviceId": entry.deviceId,
                        "deleted": entry.deleted
                    ] as [String: Any]
                }
            ]
            return try JSONSerialization.data(withJSONObject: json)
        }
    }

    struct ShieldSnapshot: Sendable {
        var merged = ShieldState()
        var own = ShieldState()
    }

    private struct ShieldFile: Decodable {
        struct Entry: Decodable {
            let rule: String?
            let updatedAt: Int?
            let deviceId: String?
            let deleted: Bool?
        }

        let version: Int?
        let entries: [Entry]?
    }

    static func shieldState(client: WebDAVClient, deviceID: String) async throws -> ShieldSnapshot {
        let names = try await client.listFolder(path: shieldFolder)
        let jsonNames = names.sorted().filter { $0.hasSuffix(".json") }
        guard !jsonNames.isEmpty else { return ShieldSnapshot() }

        let maxConcurrency = 4
        var statesByName: [String: ShieldState] = [:]
        statesByName.reserveCapacity(jsonNames.count)
        try await withThrowingTaskGroup(of: (String, ShieldState?).self) { group in
            var iterator = jsonNames.makeIterator()
            for _ in 0..<min(maxConcurrency, jsonNames.count) {
                if let name = iterator.next() {
                    group.addTask {
                        let state = try await Self.fetchShieldFile(
                            name: name,
                            deviceID: deviceID,
                            client: client
                        )
                        return (name, state)
                    }
                }
            }
            while let (name, state) = try await group.next() {
                if let state {
                    statesByName[name] = state
                }
                if let nextName = iterator.next() {
                    group.addTask {
                        let nextState = try await Self.fetchShieldFile(
                            name: nextName,
                            deviceID: deviceID,
                            client: client
                        )
                        return (nextName, nextState)
                    }
                }
            }
        }

        var snapshot = ShieldSnapshot()
        let ownName = "\(deviceID).json"
        for name in jsonNames {
            guard let state = statesByName[name] else { continue }
            snapshot.merged.merge(state)
            if name == ownName { snapshot.own = state }
        }
        return snapshot
    }

    private static func fetchShieldFile(
        name: String,
        deviceID: String,
        client: WebDAVClient
    ) async throws -> ShieldState? {
        guard let data = try await client.rawDownload(path: "\(shieldFolder)/\(name)"),
              let file = try? JSONDecoder().decode(ShieldFile.self, from: data)
        else { return nil }
        if let version = file.version, version != 1 { return nil }
        let fileDevice = String(name.dropLast(".json".count))
        let fallbackDevice = fileDevice.isEmpty ? deviceID : fileDevice
        var state = ShieldState()
        for entry in file.entries ?? [] {
            let rule = entry.rule?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !rule.isEmpty else { continue }
            let deviceId = entry.deviceId.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackDevice
            state.insert(ShieldEntry(
                rule: rule,
                updatedAt: max(entry.updatedAt ?? 0, 0),
                deviceId: deviceId,
                deleted: entry.deleted ?? false
            ))
        }
        return state
    }

    // MARK: - 收藏

    static let collectiblesPath = "collectibles.tmp"
    static let collectChangesPath = "collectchanges.tmp"

    struct LegacyCollect: Sendable {
        var entries: [LibraryEntry] = []
        var removals: [Int: Date] = [:]
    }

    static func collectibles(client: WebDAVClient) async throws -> LegacyCollect {
        var result = LegacyCollect()
        if let data = try await client.rawDownload(path: collectiblesPath) {
            var entryIndexByID: [Int: Int] = [:]
            for item in try HiveBox.read(data) {
                guard let fields = item.value.objectFields,
                      let bangumi = fields[0]?.objectFields
                else { continue }
                let id = bangumi[0]?.intValue ?? item.key
                let time = fields[1]?.numberValue.map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
                let collectType = fields[2]?.intValue ?? 1
                let images = bangumi[8]
                let imageURL = ["large", "common", "medium", "small", "grid"]
                    .lazy
                    .compactMap { images?.mapValue($0)?.stringValue }
                    .first { !$0.isEmpty } ?? ""
                let tags = (bangumi[9]?.listValue ?? []).compactMap { tag -> String? in
                    guard let name = tag.objectFields?[0]?.stringValue,
                          !name.isEmpty
                    else { return nil }
                    return name
                }
                let entry = LibraryEntry(
                    id: id,
                    type: collectType,
                    name: bangumi[2]?.stringValue ?? "",
                    nameCn: bangumi[3]?.stringValue ?? "",
                    summary: bangumi[4]?.stringValue ?? "",
                    airDate: bangumi[5]?.stringValue ?? "",
                    imageURL: imageURL,
                    rating: bangumi[11]?.numberValue ?? 0,
                    rank: bangumi[7]?.intValue ?? 0,
                    tags: tags,
                    totalEpisodes: 0,
                    currentEpisode: 0,
                    addedAt: time,
                    updatedAt: time
                )
                if let index = entryIndexByID[entry.id] {
                    result.entries[index] = entry
                } else {
                    entryIndexByID[entry.id] = result.entries.count
                    result.entries.append(entry)
                }
            }
        }

        if let data = try? await client.rawDownload(path: collectChangesPath) {
            for item in (try? HiveBox.read(data)) ?? [] {
                guard let fields = item.value.objectFields,
                      let bangumiID = fields[1]?.intValue,
                      fields[2]?.intValue == 3
                else { continue }
                let stamp = fields[4]?.numberValue
                    .map { Date(timeIntervalSince1970: $0) } ?? Date()
                if let existing = result.removals[bangumiID], existing > stamp { continue }
                result.removals[bangumiID] = stamp
            }
        }
        return result
    }

    // MARK: - 写回原版格式

    @discardableResult
    static func writeHistory(
        _ records: [WatchRecord],
        existing: Data?,
        client: WebDAVClient,
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> Bool {
        var root: [String: Any] = [:]
        var hasExistingSnapshot = false
        if let existing, let parsed = try? JSONSerialization.jsonObject(with: existing) as? [String: Any] {
            root = parsed
            hasExistingSnapshot = true
        }
        var histories = root["histories"] as? [[String: Any]] ?? []
        var itemVersions = root["itemVersions"] as? [String: Any] ?? [:]
        var progressVersions = root["progressVersions"] as? [String: Any] ?? [:]

        var index: [String: Int] = [:]
        index.reserveCapacity(histories.count)
        var newestKeyByBangumiID: [Int: (key: String, time: Double)] = [:]
        newestKeyByBangumiID.reserveCapacity(histories.count)
        for (position, item) in histories.enumerated() {
            guard let key = entryKey(item) else { continue }
            index[key] = position
            if let bangumi = item["bangumiItem"] as? [String: Any] {
                let bangumiID = Int(ms(bangumi["id"]))
                if bangumiID > 0 {
                    let watchTime = ms(item["lastWatchTime"])
                    if let existing = newestKeyByBangumiID[bangumiID] {
                        if watchTime > existing.time {
                            newestKeyByBangumiID[bangumiID] = (key, watchTime)
                        }
                    } else {
                        newestKeyByBangumiID[bangumiID] = (key, watchTime)
                    }
                }
            }
        }

        var didChange = !hasExistingSnapshot
        for record in records where record.bangumiID > 0 {
            let key = Self.entryKey(
                for: record,
                index: index,
                newestKeyByBangumiID: newestKeyByBangumiID
            )
            let updatedMs = Int(record.updatedAt.timeIntervalSince1970 * 1000)
            let episode = record.episodeNumber
            var perEpisode = record.progresses
            let lastSlot = String(episode)
            if perEpisode[lastSlot] == nil, episode > 0 {
                perEpisode[lastSlot] = EpisodeProgress(
                    episode: episode,
                    road: record.roadIndex,
                    progressSeconds: record.progressSeconds,
                    updatedAt: record.updatedAt
                )
            }
            let progresses: [String: [String: Any]] = perEpisode.reduce(into: [:]) { result, pair in
                let entry = pair.value
                result[pair.key] = [
                    "episode": entry.episode,
                    "road": entry.road,
                    "progressMs": Int(entry.progressSeconds * 1000),
                    "updatedAtMs": Int(entry.updatedAt.timeIntervalSince1970 * 1000)
                ]
            }

            if let position = index[key] {
                var item = histories[position]
                var itemChanged = false
                var cloudProgresses = item["progresses"] as? [String: Any] ?? [:]
                var versions = progressVersions[key] as? [String: Any] ?? [:]
                var progressesChanged = false
                for (slot, progressDict) in progresses {
                    let existingSlot = cloudProgresses[slot] as? [String: Any]
                    let previous = ms(existingSlot?["updatedAtMs"])
                    let incoming = ms(progressDict["updatedAtMs"])
                    guard previous <= incoming else { continue }
                    if let existingSlot,
                       abs(previous - incoming) < 1000,
                       Int(ms(existingSlot["episode"])) == Int(ms(progressDict["episode"])),
                       Int(ms(existingSlot["road"])) == Int(ms(progressDict["road"])),
                       abs(ms(existingSlot["progressMs"]) - ms(progressDict["progressMs"])) < 1000 {
                        continue
                    }
                    cloudProgresses[slot] = progressDict
                    versions[slot] = version(Int(incoming))
                    progressesChanged = true
                }
                if progressesChanged {
                    item["progresses"] = cloudProgresses
                    progressVersions[key] = versions
                    itemChanged = true
                }
                let existingWatchMs = ms(item["lastWatchTime"])
                if existingWatchMs <= Double(updatedMs) {
                    let existingEpisode = Int(ms(item["lastWatchEpisode"]))
                    let existingTitle = item["lastWatchEpisodeName"] as? String ?? ""
                    let oldBangumi = item["bangumiItem"] as? [String: Any] ?? [:]
                    let filledBangumi = fillItem(oldBangumi, from: record)
                    let bangumiFilled =
                        ((oldBangumi["nameCn"] as? String ?? "").isEmpty && !(filledBangumi["nameCn"] as? String ?? "").isEmpty)
                        || ((oldBangumi["name"] as? String ?? "").isEmpty && !(filledBangumi["name"] as? String ?? "").isEmpty)
                        || ((oldBangumi["images"] as? [String: Any])?["large"] == nil && (filledBangumi["images"] as? [String: Any])?["large"] != nil)
                    let topChanged =
                        abs(existingWatchMs - Double(updatedMs)) >= 1000
                        || existingEpisode != episode
                        || existingTitle != record.episodeTitle
                        || bangumiFilled
                    if topChanged {
                        item["lastWatchEpisode"] = episode
                        item["lastWatchTime"] = updatedMs
                        item["lastWatchEpisodeName"] = record.episodeTitle
                        item["bangumiItem"] = filledBangumi
                        itemVersions[key] = version(updatedMs)
                        let watchTime = Double(updatedMs)
                        if let existing = newestKeyByBangumiID[record.bangumiID] {
                            if watchTime > existing.time {
                                newestKeyByBangumiID[record.bangumiID] = (key, watchTime)
                            }
                        } else {
                            newestKeyByBangumiID[record.bangumiID] = (key, watchTime)
                        }
                        itemChanged = true
                    }
                }
                if itemChanged {
                    histories[position] = item
                    didChange = true
                }
            } else {
                let itemVersion = version(updatedMs)
                histories.append([
                    "bangumiItem": freshItem(record),
                    "lastWatchEpisode": episode,
                    "adapterName": record.sourceRuleName,
                    "lastWatchTime": updatedMs,
                    "lastSrc": "",
                    "lastWatchEpisodeName": record.episodeTitle,
                    "entryKind": "online",
                    "episodePageUrl": "",
                    "progresses": progresses
                ] as [String: Any])
                index[key] = histories.count - 1
                let watchTime = Double(updatedMs)
                if let existing = newestKeyByBangumiID[record.bangumiID] {
                    if watchTime > existing.time {
                        newestKeyByBangumiID[record.bangumiID] = (key, watchTime)
                    }
                } else {
                    newestKeyByBangumiID[record.bangumiID] = (key, watchTime)
                }
                itemVersions[key] = itemVersion
                progressVersions[key] = progresses.reduce(into: [String: Any]()) { result, pair in
                    result[pair.key] = version(Int(ms(pair.value["updatedAtMs"])))
                }
                didChange = true
            }
        }

        guard didChange else { return false }

        progress?(records.count, records.count)
        root["histories"] = histories
        root["itemVersions"] = itemVersions
        root["progressVersions"] = progressVersions
        root["generatedAt"] = Int(Date().timeIntervalSince1970 * 1000)
        if root["schemaVersion"] == nil { root["schemaVersion"] = 1 }
        if root["deletedVersions"] == nil { root["deletedVersions"] = [String: Any]() }
        let data = try JSONSerialization.data(withJSONObject: root)
        try await client.uploadRaw(path: historySnapshotPath, data: data)
        return true
    }

    private static func entryKey(_ item: [String: Any]) -> String? {
        guard let bangumi = item["bangumiItem"] as? [String: Any] else { return nil }
        let id = Int(ms(bangumi["id"]))
        guard id > 0 else { return nil }
        let rule = item["adapterName"] as? String ?? ""
        let kind = item["entryKind"] as? String ?? "online"
        return "\(rule)\(id)::\(kind)"
    }

    private static func entryKey(
        for record: WatchRecord,
        index: [String: Int],
        newestKeyByBangumiID: [Int: (key: String, time: Double)]
    ) -> String {
        if !record.sourceRuleName.isEmpty || index[record.id] != nil {
            return record.id
        }
        if let newest = newestKeyByBangumiID[record.bangumiID] {
            return newest.key
        }
        return record.id
    }

    private static func fillItem(_ item: [String: Any], from record: WatchRecord) -> [String: Any] {
        var item = item
        if (item["nameCn"] as? String ?? "").isEmpty { item["nameCn"] = record.bangumiName }
        if (item["name"] as? String ?? "").isEmpty { item["name"] = record.bangumiName }
        var images = item["images"] as? [String: Any] ?? [:]
        if images["large"] == nil, !record.imageURL.isEmpty {
            for size in ["small", "grid", "large", "medium", "common"] { images[size] = record.imageURL }
            item["images"] = images
        }
        return item
    }

    private static func freshItem(_ record: WatchRecord) -> [String: Any] {
        var images = [String: Any]()
        if !record.imageURL.isEmpty {
            for size in ["small", "grid", "large", "medium", "common"] { images[size] = record.imageURL }
        }
        return [
            "id": record.bangumiID,
            "type": 2,
            "name": record.bangumiName,
            "nameCn": record.bangumiName,
            "summary": "",
            "airDate": "",
            "airWeekday": 7,
            "rank": 0,
            "images": images,
            "tags": [Any](),
            "alias": [Any](),
            "ratingScore": 0,
            "votes": 0,
            "votesCount": [Any](),
            "info": ""
        ]
    }

    private static func ms(_ value: Any?) -> Double {
        guard let value else { return 0 }
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String, let number = Double(text) { return number }
        return 0
    }

    static func writeShield(_ state: ShieldState, deviceID: String, client: WebDAVClient) async throws {
        let data = try state.encoded()
        try await client.uploadRaw(path: "\(shieldFolder)/\(deviceID).json", data: data)
    }

    private static func version(_ ms: Int) -> String {
        let digits = String(max(ms, 0))
        let pad = String(repeating: "0", count: max(0, 16 - digits.count))
        return "\(pad)\(digits)|kazumi-native:\(UUID().uuidString)"
    }
}
