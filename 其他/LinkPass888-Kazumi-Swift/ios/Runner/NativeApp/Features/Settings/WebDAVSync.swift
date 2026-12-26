import Foundation

enum WebDAVSync {
    enum Content: String, CaseIterable, Sendable {
        case history
        case collect
        case shield

        var rowTitle: String {
            switch self {
            case .history: String(localized: "观看记录")
            case .collect: String(localized: "收藏")
            case .shield: String(localized: "弹幕屏蔽词")
            }
        }

        var doneMessage: String {
            switch self {
            case .history: String(localized: "观看记录已同步")
            case .collect: String(localized: "收藏已同步")
            case .shield: String(localized: "弹幕屏蔽词已同步")
            }
        }

        var runningMessage: String {
            switch self {
            case .history: String(localized: "正在同步观看记录…")
            case .collect: String(localized: "正在同步收藏…")
            case .shield: String(localized: "正在同步弹幕屏蔽词…")
            }
        }
    }

    struct Outcome: Sendable {
        var ok: Bool
        var message: String
        var log: String
        var summary: String = ""
    }

    struct ProgressEvent: Sendable {
        var text: String
        var current: Int
        var total: Int
    }

    private struct LocalSnapshot: Sendable {
        let webDAVURL: String
        let client: WebDAVClient
        let localRules: String
        let deviceID: String
        let localHistory: [WatchRecord]
        let localEntries: [LibraryEntry]
        let localRemovals: [RemovedEntry]
    }

    private enum RemoteDownloadResult: Sendable {
        case payload(WebDAVClient.Payload?)
        case emptyBackup
        case failure(Error)
    }

    @MainActor
    static func enabledContents(_ settings: SettingsStore) -> [Content] {
        var contents: [Content] = []
        if settings.webDavEnableHistory { contents.append(.history) }
        if settings.webDavEnableCollect { contents.append(.collect) }
        if settings.webDavEnableDanmakuShield { contents.append(.shield) }
        return contents
    }

    static func sync(
        _ contents: [Content],
        settings: SettingsStore,
        library: LibraryStore,
        progress: (@MainActor @Sendable (ProgressEvent) -> Void)? = nil
    ) async -> Outcome {
        guard !contents.isEmpty else {
            return Outcome(ok: true, message: "", log: "")
        }

        let snapshot: LocalSnapshot = await MainActor.run {
            LocalSnapshot(
                webDAVURL: settings.webDAVURL.trimmingCharacters(in: .whitespacesAndNewlines),
                client: WebDAVClient(settings: settings),
                localRules: settings.danmakuFilterRulesText,
                deviceID: settings.webDAVDeviceID,
                localHistory: library.history,
                localEntries: library.entries,
                localRemovals: library.removedEntries
            )
        }

        guard !snapshot.webDAVURL.isEmpty else {
            return Outcome(ok: false, message: String(localized: "先填 WebDAV 地址"), log: "同步跳过：没配地址")
        }

        let client = snapshot.client
        if let progress {
            await MainActor.run {
                progress(ProgressEvent(text: String(localized: "正在读取云盘…"), current: 0, total: 0))
            }
        }

        let needHistory = contents.contains(.history)
        let needCollect = contents.contains(.collect)
        let needShield = contents.contains(.shield)

        async let remoteFetch: RemoteDownloadResult = {
            do {
                return .payload(try await client.download())
            } catch WebDAVClient.WebDAVError.notFound, WebDAVClient.WebDAVError.badStatus(404) {
                return .payload(nil)
            } catch WebDAVClient.WebDAVError.emptyBackup {
                return .emptyBackup
            } catch {
                return .failure(error)
            }
        }()

        async let legacyHistoryFetch: WebDAVLegacy.LegacyHistory? = needHistory
            ? (try? await WebDAVLegacy.history(client: client))
            : nil

        async let collectModifiedFetch: Date? = needCollect
            ? await Self.modifiedDate(of: WebDAVLegacy.collectiblesPath, client: client)
            : nil

        async let shieldSnapshotFetch: WebDAVLegacy.ShieldSnapshot? = needShield
            ? (try? await WebDAVLegacy.shieldState(client: client, deviceID: snapshot.deviceID))
            : nil

        let remoteResult = await remoteFetch
        let legacyHistoryResult = await legacyHistoryFetch
        let boxModified = await collectModifiedFetch
        let readShieldSnapshot = await shieldSnapshotFetch

        let remote: WebDAVClient.Payload?
        var cloudBackupWasEmpty = false
        switch remoteResult {
        case .payload(let payload):
            remote = payload
        case .emptyBackup:
            cloudBackupWasEmpty = true
            remote = nil
        case .failure(let error):
            return Outcome(
                ok: false,
                message: String(localized: "同步没能完成：\(Self.friendlyText(error))"),
                log: String(localized: "同步读云盘失败：\(String(describing: Self.technicalText(error)))")
            )
        }

        let localRules = snapshot.localRules
        var history = remote?.history ?? []
        var entries = remote?.entries ?? []
        var rules = remote?.danmakuRules ?? ""

        var legacyHistoryCount = 0
        var legacyRules: [String] = []
        var mergedShieldState: WebDAVLegacy.ShieldState?
        var legacyHistoryRead = false
        var legacySnapshot: Data?
        if needHistory {
            if let legacy = legacyHistoryResult {
                legacyHistoryRead = legacy.raw != nil
                legacySnapshot = legacy.raw
                legacyHistoryCount = legacy.records.count
                history = mergeHistory(
                    local: adoptLegacyRuleNames(snapshot.localHistory, from: legacy.records),
                    remote: history + legacy.records
                )
            } else {
                history = mergeHistory(local: snapshot.localHistory, remote: history)
            }
        } else {
            history = remote?.history ?? []
        }

        var legacyCollectCount = 0
        var legacyCollectRemovals: [Int: Date] = [:]
        var legacyCollectMergedAt = remote?.legacyCollectMergedAt
        var mergedRemovals: [RemovedEntry] = remote?.removedEntries ?? []
        if needCollect {
            var legacyEntries: [LibraryEntry] = []
            let stored = remote?.legacyCollectMergedAt
            if let boxModified, stored == nil || boxModified > stored! {
                if let legacy = try? await WebDAVLegacy.collectibles(client: client) {
                    legacyEntries = legacy.entries
                    legacyCollectRemovals = legacy.removals
                    legacyCollectCount = legacy.entries.count
                    legacyCollectMergedAt = boxModified
                }
            }
            entries = mergeEntries(local: snapshot.localEntries, remote: entries, legacy: legacyEntries)

            var removals: [Int: Date] = [:]
            func noteRemoval(_ id: Int, _ date: Date) {
                if let existing = removals[id], existing >= date { return }
                removals[id] = date
            }
            for item in remote?.removedEntries ?? [] { noteRemoval(item.id, item.removedAt) }
            for item in snapshot.localRemovals { noteRemoval(item.id, item.removedAt) }
            for (id, date) in legacyCollectRemovals { noteRemoval(id, date) }
            entries.removeAll { entry in
                guard let removedAt = removals[entry.id] else { return false }
                return removedAt > entry.updatedAt
            }
            let collectedIDs = Set(entries.map(\.id))
            removals = removals.filter { !collectedIDs.contains($0.key) }
            mergedRemovals = removals
                .map { RemovedEntry(id: $0.key, removedAt: $0.value) }
                .sorted { $0.id < $1.id }
        } else {
            entries = remote?.entries ?? []
        }

        if needShield {
            let localList = Self.ruleLines(localRules)
            let backupList = Self.ruleLines(rules)
            let shieldSnapshot = readShieldSnapshot ?? WebDAVLegacy.ShieldSnapshot()
            legacyRules = shieldSnapshot.merged.rules

            var merged = shieldSnapshot.merged
            for rule in localList where merged.entries[rule] == nil {
                merged.insert(WebDAVLegacy.ShieldEntry(
                    rule: rule,
                    updatedAt: 0,
                    deviceId: snapshot.deviceID,
                    deleted: false
                ))
            }
            for rule in backupList where merged.entries[rule] == nil {
                merged.insert(WebDAVLegacy.ShieldEntry(
                    rule: rule,
                    updatedAt: 0,
                    deviceId: snapshot.deviceID,
                    deleted: false
                ))
            }
            let localSet = Set(localList)
            let now = Int(Date().timeIntervalSince1970 * 1000)
            var latest = merged.latestTimestamp
            for rule in shieldSnapshot.own.order {
                guard let entry = shieldSnapshot.own.entries[rule],
                      !entry.deleted,
                      !localSet.contains(rule),
                      merged.entries[rule]?.deleted == false
                else { continue }
                latest = latest == Int.max ? Int.max : max(now, latest + 1)
                merged.insert(WebDAVLegacy.ShieldEntry(
                    rule: rule,
                    updatedAt: latest,
                    deviceId: snapshot.deviceID,
                    deleted: true
                ))
            }
            var lines: [String] = []
            var seen = Set<String>()
            for rule in localList {
                guard let entry = merged.entries[rule], !entry.deleted else { continue }
                if seen.insert(rule).inserted { lines.append(rule) }
            }
            for rule in backupList {
                guard let entry = merged.entries[rule], !entry.deleted else { continue }
                if seen.insert(rule).inserted { lines.append(rule) }
            }
            for rule in merged.order {
                guard let entry = merged.entries[rule], !entry.deleted else { continue }
                if seen.insert(rule).inserted { lines.append(rule) }
            }
            rules = lines.joined(separator: "\n")
            mergedShieldState = readShieldSnapshot == nil ? nil : merged
        } else {
            rules = remote?.danmakuRules ?? ""
        }

        let payload = WebDAVClient.Payload(
            entries: entries,
            history: history,
            danmakuRules: rules,
            legacyCollectMergedAt: legacyCollectMergedAt,
            removedEntries: mergedRemovals
        )
        let isRemoteIdentical = (remote != nil && !cloudBackupWasEmpty) &&
            Self.isPayloadIdentical(
                remote!,
                entries: entries,
                history: history,
                danmakuRules: rules,
                legacyCollectMergedAt: legacyCollectMergedAt,
                removedEntries: mergedRemovals
            )

        if !isRemoteIdentical {
            if let progress {
                await MainActor.run {
                    progress(ProgressEvent(text: String(localized: "正在上传合并结果…"), current: 0, total: 0))
                }
            }
            do {
                try await client.uploadAndVerify(payload)
            } catch {
                return Outcome(
                    ok: false,
                    message: String(localized: "同步没能完成：\(Self.friendlyText(error))"),
                    log: String(localized: "同步写云盘失败：\(String(describing: Self.technicalText(error)))")
                )
            }
        }

        let finalRules = rules
        let uploadedEntries = entries
        let uploadedHistory = history
        let uploadedRemovals = mergedRemovals
        let applied: (history: [WatchRecord], entries: [LibraryEntry], libraryHistoryCount: Int, libraryEntriesCount: Int) =
            await MainActor.run {
                var finalEntries = uploadedEntries
                var finalRemovals = uploadedRemovals
                if needCollect {
                    finalEntries = Self.mergeEntries(local: library.entries, remote: finalEntries)
                    var removals: [Int: Date] = [:]
                    func noteRemoval(_ id: Int, _ date: Date) {
                        if let existing = removals[id], existing >= date { return }
                        removals[id] = date
                    }
                    for item in finalRemovals { noteRemoval(item.id, item.removedAt) }
                    for item in library.removedEntries { noteRemoval(item.id, item.removedAt) }
                    finalEntries.removeAll { entry in
                        guard let removedAt = removals[entry.id] else { return false }
                        return removedAt > entry.updatedAt
                    }
                    let collectedIDs = Set(finalEntries.map(\.id))
                    finalRemovals = removals
                        .filter { !collectedIDs.contains($0.key) }
                        .map { RemovedEntry(id: $0.key, removedAt: $0.value) }
                        .sorted { $0.id < $1.id }
                }
                var finalHistory = uploadedHistory
                if needHistory {
                    finalHistory = Self.mergeHistory(local: library.history, remote: finalHistory)
                }

                let localEntries = needCollect ? finalEntries : library.entries
                let localHistory = needHistory ? finalHistory : library.history
                library.replace(
                    entries: localEntries,
                    history: localHistory,
                    removals: needCollect ? finalRemovals : nil
                )
                if needShield {
                    settings.danmakuFilterRulesText = finalRules
                }
                return (finalHistory, finalEntries, library.history.count, library.entries.count)
            }

        history = applied.history
        entries = applied.entries

        var writeBackError: String?
        if needHistory, legacyHistoryRead {
            do {
                _ = try await WebDAVLegacy.writeHistory(
                    history,
                    existing: legacySnapshot,
                    client: client
                ) { _, total in
                    guard let progress else { return }
                    let event = ProgressEvent(
                        text: String(localized: "正在上传原版观看记录（\(total) 条）…"),
                        current: 0,
                        total: 0
                    )
                    Task { @MainActor in
                        progress(event)
                    }
                }
            } catch {
                writeBackError = Self.technicalText(error)
            }
        }
        if needShield, let mergedShieldState,
           mergedShieldState.entries != (readShieldSnapshot?.own.entries ?? [:]) {
            do {
                try await WebDAVLegacy.writeShield(
                    mergedShieldState,
                    deviceID: snapshot.deviceID,
                    client: client
                )
            } catch {
                writeBackError = Self.technicalText(error)
            }
        }

        var summaryParts: [String] = []
        if needHistory { summaryParts.append(String(localized: "观看记录 \(history.count) 条")) }
        if needCollect { summaryParts.append(String(localized: "收藏 \(entries.count) 部")) }
        if needShield { summaryParts.append(String(localized: "屏蔽词 \(Self.ruleCount(rules)) 条")) }
        let summary = summaryParts.joined(separator: " · ")

        let counts = String(localized: "观看记录 \(applied.libraryHistoryCount) 条 / 收藏 \(applied.libraryEntriesCount) 部 / 屏蔽词 \(Self.ruleCount(rules)) 条")
        var legacyParts: [String] = []
        if legacyHistoryCount > 0 { legacyParts.append(String(localized: "历史 \(legacyHistoryCount) 条")) }
        if !legacyRules.isEmpty { legacyParts.append(String(localized: "屏蔽词 \(legacyRules.count) 条")) }
        if legacyCollectCount > 0 { legacyParts.append(String(localized: "收藏 \(legacyCollectCount) 部")) }
        let listSep = "、"
        let legacy = legacyParts.isEmpty ? "" : String(localized: "；原版旧数据：\(legacyParts.joined(separator: listSep))")
        if let writeBackError {
            return Outcome(
                ok: false,
                message: String(localized: "已同步，但没能写回旧版格式：\(writeBackError)"),
                log: String(localized: "多设备同步完成但写回原版格式失败（\(String(describing: counts))\(String(describing: legacy))）：\(String(describing: writeBackError))"),
                summary: String(localized: "\(summary) · 写回旧版格式失败")
            )
        }
        let base = contents.count == 1 ? contents[0].doneMessage : String(localized: "同步完成")
        let message = cloudBackupWasEmpty
            ? String(localized: "\(base)（云盘上原来那份是空的，已用这次的结果覆盖）")
            : base
        let emptyNote = cloudBackupWasEmpty ? ")；云盘原文件为 0 字节，已覆盖" : ""
        return Outcome(
            ok: true,
            message: message,
            log: String(localized: "多设备同步完成（\(String(describing: counts))\(String(describing: legacy))\(String(describing: emptyNote))"),
            summary: summary
        )
    }

    private static func modifiedDate(of path: String, client: WebDAVClient) async -> Date? {
        (try? await client.modifiedDate(path: path)) ?? nil
    }

    // MARK: - 秒级等价判定（消除 ISO-8601 截断亚秒导致的误判重传）

    private static func sameSecond(_ lhs: Date, _ rhs: Date) -> Bool {
        abs(lhs.timeIntervalSince(rhs)) < 1
    }

    private static func sameOptionalSecond(_ lhs: Date?, _ rhs: Date?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (a?, b?):
            return sameSecond(a, b)
        default:
            return false
        }
    }

    private static func sameEntry(_ lhs: LibraryEntry, _ rhs: LibraryEntry) -> Bool {
        lhs.id == rhs.id &&
            lhs.type == rhs.type &&
            lhs.name == rhs.name &&
            lhs.nameCn == rhs.nameCn &&
            lhs.summary == rhs.summary &&
            lhs.airDate == rhs.airDate &&
            lhs.imageURL == rhs.imageURL &&
            lhs.rating == rhs.rating &&
            lhs.rank == rhs.rank &&
            lhs.tags == rhs.tags &&
            lhs.totalEpisodes == rhs.totalEpisodes &&
            lhs.currentEpisode == rhs.currentEpisode &&
            sameSecond(lhs.addedAt, rhs.addedAt) &&
            sameSecond(lhs.updatedAt, rhs.updatedAt)
    }

    private static func sameProgress(_ lhs: EpisodeProgress, _ rhs: EpisodeProgress) -> Bool {
        lhs.episode == rhs.episode &&
            lhs.road == rhs.road &&
            lhs.progressSeconds == rhs.progressSeconds &&
            sameSecond(lhs.updatedAt, rhs.updatedAt)
    }

    private static func sameRecord(_ lhs: WatchRecord, _ rhs: WatchRecord) -> Bool {
        guard lhs.bangumiID == rhs.bangumiID,
              lhs.bangumiName == rhs.bangumiName,
              lhs.imageURL == rhs.imageURL,
              lhs.sourceRuleName == rhs.sourceRuleName,
              lhs.episodeTitle == rhs.episodeTitle,
              lhs.episodeNumber == rhs.episodeNumber,
              lhs.durationSeconds == rhs.durationSeconds,
              lhs.detailURL == rhs.detailURL,
              sameSecond(lhs.updatedAt, rhs.updatedAt),
              lhs.progresses.count == rhs.progresses.count
        else { return false }
        for (slot, leftProgress) in lhs.progresses {
            guard let rightProgress = rhs.progresses[slot],
                  sameProgress(leftProgress, rightProgress)
            else { return false }
        }
        return true
    }

    private static func sameRemoval(_ lhs: RemovedEntry, _ rhs: RemovedEntry) -> Bool {
        lhs.id == rhs.id && sameSecond(lhs.removedAt, rhs.removedAt)
    }

    private static func isPayloadIdentical(
        _ remote: WebDAVClient.Payload,
        entries: [LibraryEntry],
        history: [WatchRecord],
        danmakuRules: String,
        legacyCollectMergedAt: Date?,
        removedEntries: [RemovedEntry]
    ) -> Bool {
        guard remote.danmakuRules == danmakuRules,
              sameOptionalSecond(remote.legacyCollectMergedAt, legacyCollectMergedAt),
              remote.entries.count == entries.count,
              remote.history.count == history.count,
              remote.removedEntries.count == removedEntries.count
        else { return false }
        guard zip(remote.entries, entries).allSatisfy(sameEntry) else { return false }
        guard zip(remote.history, history).allSatisfy(sameRecord) else { return false }
        return zip(remote.removedEntries, removedEntries).allSatisfy(sameRemoval)
    }

    // MARK: - 合并


    private static func mergeHistory(local: [WatchRecord], remote: [WatchRecord]) -> [WatchRecord] {
        LibraryStore.deduplicated(remote + local)
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private static func adoptLegacyRuleNames(
        _ local: [WatchRecord],
        from legacy: [WatchRecord]
    ) -> [WatchRecord] {
        var rulesByBangumiID: [Int: Set<String>] = [:]
        rulesByBangumiID.reserveCapacity(legacy.count)
        for record in legacy where !record.sourceRuleName.isEmpty {
            rulesByBangumiID[record.bangumiID, default: []].insert(record.sourceRuleName)
        }
        var result = local
        for index in result.indices where result[index].sourceRuleName.isEmpty {
            if let rules = rulesByBangumiID[result[index].bangumiID],
               rules.count == 1,
               let rule = rules.first {
                result[index].sourceRuleName = rule
            }
        }
        return result
    }

    private static func mergeEntries(
        local: [LibraryEntry],
        remote: [LibraryEntry],
        legacy: [LibraryEntry] = []
    ) -> [LibraryEntry] {
        var remoteByID: [Int: LibraryEntry] = [:]
        for entry in remote {
            if let existing = remoteByID[entry.id], existing.updatedAt >= entry.updatedAt { continue }
            remoteByID[entry.id] = entry
        }

        var merged: [LibraryEntry] = []
        merged.reserveCapacity(local.count + remote.count)
        var seen = Set<Int>()

        for localEntry in local where seen.insert(localEntry.id).inserted {
            if let remoteEntry = remoteByID[localEntry.id], remoteEntry.updatedAt > localEntry.updatedAt {
                var updated = remoteEntry
                if updated.totalEpisodes == 0, localEntry.totalEpisodes > 0 {
                    updated.totalEpisodes = localEntry.totalEpisodes
                }
                if updated.airDate.isEmpty, !localEntry.airDate.isEmpty {
                    updated.airDate = localEntry.airDate
                }
                merged.append(updated)
            } else {
                merged.append(localEntry)
            }
        }
        for entry in remote where seen.insert(entry.id).inserted {
            merged.append(entry)
        }
        for entry in legacy where seen.insert(entry.id).inserted {
            merged.append(entry)
        }
        return merged
    }

    private static func ruleCount(_ text: String) -> Int {
        text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
    }

    private static func ruleLines(_ text: String) -> [String] {
        text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func technicalText(_ error: Error) -> String {
        (error as? WebDAVClient.WebDAVError)?.logDescription ?? error.localizedDescription
    }

    static func friendlyText(_ error: Error) -> String {
        if let webdav = error as? WebDAVClient.WebDAVError {
            return webdav.errorDescription ?? String(localized: "云盘读写失败。")
        }
        if error is URLError {
            return String(localized: "连不上服务器，请检查网络或服务器地址。")
        }
        return error.localizedDescription
    }
}
