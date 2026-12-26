import Foundation
import Observation
import UIKit

enum BangumiSyncPriority: Int, CaseIterable, Identifiable, Sendable {
    case localFirst = 0
    case bangumiFirst = 1
    case timeFirst = 2

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .localFirst: String(localized: "本地优先")
        case .bangumiFirst: String(localized: "Bangumi优先")
        case .timeFirst: String(localized: "最新优先")
        }
    }

    var optionTitle: String {
        switch self {
        case .localFirst: String(localized: "以本机为准")
        case .bangumiFirst: String(localized: "以 Bangumi 为准")
        case .timeFirst: String(localized: "保留最近更新")
        }
    }

    var optionDetail: String {
        switch self {
        case .localFirst: String(localized: "用本机状态更新 Bangumi")
        case .bangumiFirst: String(localized: "用 Bangumi 状态更新本机")
        case .timeFirst: String(localized: "比较两边的更新时间")
        }
    }

    static func from(_ value: Int) -> BangumiSyncPriority {
        BangumiSyncPriority(rawValue: value) ?? .localFirst
    }
}

enum BangumiPushResult: Sendable {
    case synced
    case uncertain(String)
    case failed(String, revertTo: CollectType?)
    case superseded
}

@MainActor
@Observable
final class BangumiSyncEngine {
    private let settings: SettingsStore
    private let library: LibraryStore

    private var verifiedToken: String?
    private(set) var username = ""
    private(set) var isConnecting = false
    private(set) var lastError: String?

    @ObservationIgnored private var operations: Task<Void, Never>?

    @ObservationIgnored private var pendingPushes: [Int: PendingPush] = [:]
    @ObservationIgnored private var pushBaselines: [Int: CollectType] = [:]

    private struct PendingPush {
        let id: UUID
        let task: Task<BangumiPushResult, Never>
    }

    private static let pushDebounceNanoseconds: UInt64 = 800_000_000

    @ObservationIgnored private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var pendingOperationCount = 0

    private func enqueue<T: Sendable>(
        _ operation: @escaping @MainActor @Sendable () async -> T
    ) async -> T {
        let previous = operations
        beginBackgroundTaskIfNeeded()
        let task = Task { @MainActor in
            _ = await previous?.value
            let value = await operation()
            finishBackgroundTaskIfIdle()
            return value
        }
        operations = Task { @MainActor in
            _ = await task.value
        }
        return await task.value
    }

    private func enqueueThrowing<T: Sendable>(
        _ operation: @escaping @MainActor @Sendable () async throws -> T
    ) async throws -> T {
        let previous = operations
        beginBackgroundTaskIfNeeded()
        let task = Task { @MainActor in
            _ = await previous?.value
            defer { finishBackgroundTaskIfIdle() }
            return try await operation()
        }
        operations = Task { @MainActor in
            _ = try? await task.value
        }
        return try await task.value
    }

    private func beginBackgroundTaskIfNeeded() {
        pendingOperationCount += 1
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "KazumiBangumiSync") { [weak self] in
            Task { @MainActor in
                self?.endBackgroundTaskIfNeeded()
            }
        }
    }

    private func finishBackgroundTaskIfIdle() {
        pendingOperationCount = max(0, pendingOperationCount - 1)
        guard pendingOperationCount == 0 else { return }
        endBackgroundTaskIfNeeded()
    }

    private func endBackgroundTaskIfNeeded() {
        guard backgroundTaskID != .invalid else { return }
        let id = backgroundTaskID
        backgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    init(settings: SettingsStore, library: LibraryStore) {
        self.settings = settings
        self.library = library
        self.username = settings.bangumiUsername.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var initialized: Bool {
        verifiedToken != nil && !username.isEmpty
    }

    var hasSavedAccount: Bool {
        configured && !username.isEmpty
    }

    var configured: Bool {
        !settings.bangumiAccessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var priority: BangumiSyncPriority {
        BangumiSyncPriority.from(settings.bangumiSyncPriority)
    }

    // MARK: - 连接

    func ping() async {
        await enqueue {
            await self.performPing()
        }
    }

    private func performPing() async {
        isConnecting = true
        lastError = nil
        defer { isConnecting = false }
        do {
            username = try await validateToken(settings.bangumiAccessToken)
            verifiedToken = settings.bangumiAccessToken
            lastError = nil
        } catch {
            verifiedToken = nil
            username = settings.bangumiUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            lastError = Self.describeError(error)
        }
    }

    func saveToken(_ value: String) async throws {
        try await enqueueThrowing {
            let token = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { throw BangumiSyncError.emptyToken }
            self.isConnecting = true
            defer { self.isConnecting = false }
            do {
                let name = try await self.validateToken(token)
                self.settings.bangumiAccessToken = token
                self.settings.bangumiUsername = name
                self.verifiedToken = token
                self.username = name
                self.lastError = nil
            } catch {
                if token == self.settings.bangumiAccessToken {
                    self.verifiedToken = nil
                    self.username = self.settings.bangumiUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.lastError = Self.describeError(error)
                }
                throw error
            }
        }
    }

    func setEnabled(_ enabled: Bool) async {
        await enqueue {
            if enabled {
                await self.performPing()
                guard self.lastError == nil else { return }
            }
            self.settings.bangumiSyncEnable = enabled
        }
    }

    private func validateToken(_ raw: String) async throws -> String {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw BangumiSyncError.emptyToken }
        let previous = BangumiAPI.accessToken
        BangumiAPI.accessToken = token
        defer { BangumiAPI.accessToken = previous }
        switch await BangumiAPI.checkToken() {
        case let .ok(_, _, username):
            guard !username.isEmpty else { throw BangumiSyncError.incompleteUser }
            return username
        case .missing:
            throw BangumiSyncError.emptyToken
        case let .rejected(reason):
            throw BangumiSyncError.rejected(reason)
        case let .unreachable(message):
            throw BangumiSyncError.unreachable(message)
        }
    }

    // MARK: - 立即同步

    func syncCollectibles(
        allowWhenAutoSyncDisabled: Bool = false,
        onProgress: @escaping @Sendable @MainActor (String, Int, Int) -> Void
    ) async throws {
        try await enqueueThrowing {
            try await self.performSyncCollectibles(
                allowWhenAutoSyncDisabled: allowWhenAutoSyncDisabled,
                onProgress: onProgress
            )
        }
    }

    private func performSyncCollectibles(
        allowWhenAutoSyncDisabled: Bool,
        onProgress: @escaping @Sendable @MainActor (String, Int, Int) -> Void
    ) async throws {
        if !allowWhenAutoSyncDisabled {
            guard settings.bangumiSyncEnable else { throw BangumiSyncError.syncDisabled }
        }
        if !initialized { await performPing() }
        if let lastError { throw BangumiSyncError.failed(lastError) }

        onProgress(String(localized: "开始同步 Bangumi 状态"), 0, 0)
        let remote = try await BangumiAPI.remoteCollections(username: username) { message, current, total in
            Task { @MainActor in onProgress(message, current, total) }
        }
        let plan = Self.plan(
            local: library.entries,
            remote: remote,
            priority: priority
        )
        let total = plan.totalOperations
        if total == 0 {
            onProgress(String(localized: "未发现状态差异，无需同步"), 1, 1)
            return
        }

        var done = 0
        if !plan.localOnlyUploads.isEmpty {
            try await uploadBatch(
                plan.localOnlyUploads,
                stageTitle: String(localized: "正在上传本地新增状态"),
                done: &done,
                total: total,
                onProgress: onProgress
            )
        }
        if !plan.remoteOnlyPuts.isEmpty {
            onProgress(String(localized: "正在补全本地缺失状态"), done, total)
            applyMany(plan.remoteOnlyPuts)
            done += plan.remoteOnlyPuts.count
            onProgress(String(localized: "正在补全本地缺失状态"), done, total)
        }
        if !plan.conflictUploads.isEmpty {
            try await uploadBatch(
                plan.conflictUploads,
                stageTitle: String(localized: "\(priority.label)：正在上传冲突状态"),
                done: &done,
                total: total,
                onProgress: onProgress
            )
        }
        if !plan.conflictLocalUpdates.isEmpty {
            onProgress(String(localized: "\(priority.label)：正在更新本地冲突状态"), done, total)
            applyMany(plan.conflictLocalUpdates)
            done += plan.conflictLocalUpdates.count
            onProgress(String(localized: "\(priority.label)：正在更新本地冲突状态"), done, total)
        }
        onProgress(String(localized: "Bangumi 状态同步完成"), 1, 1)
    }

    private func uploadBatch(
        _ uploads: [Upload],
        stageTitle: String,
        done: inout Int,
        total: Int,
        maxConcurrent: Int = 3,
        onProgress: @escaping @Sendable @MainActor (String, Int, Int) -> Void
    ) async throws {
        guard !uploads.isEmpty else { return }
        onProgress(stageTitle, done, total)
        let limit = max(1, maxConcurrent)
        try await withThrowingTaskGroup(of: Void.self) { group in
            var iterator = uploads.makeIterator()
            for _ in 0..<min(limit, uploads.count) {
                if let upload = iterator.next() {
                    group.addTask {
                        let ok = await BangumiAPI.updateCollection(
                            subjectID: upload.subjectID,
                            type: upload.type
                        )
                        guard ok else { throw BangumiSyncError.uploadFailed(upload.subjectID) }
                    }
                }
            }
            while try await group.next() != nil {
                done += 1
                onProgress(stageTitle, done, total)
                if let upload = iterator.next() {
                    group.addTask {
                        let ok = await BangumiAPI.updateCollection(
                            subjectID: upload.subjectID,
                            type: upload.type
                        )
                        guard ok else { throw BangumiSyncError.uploadFailed(upload.subjectID) }
                    }
                }
            }
        }
    }

    @discardableResult
    func pushCollectible(
        bangumiID: Int,
        type: CollectType,
        revertingTo previousType: CollectType? = nil
    ) async -> BangumiPushResult {
        if pushBaselines[bangumiID] == nil, let previousType {
            pushBaselines[bangumiID] = previousType
        }
        let requestID = UUID()
        pendingPushes[bangumiID]?.task.cancel()
        let task = Task { @MainActor [weak self] () -> BangumiPushResult in
            do {
                try await Task.sleep(nanoseconds: BangumiSyncEngine.pushDebounceNanoseconds)
            } catch {
                return .superseded
            }
            guard let self, !Task.isCancelled else { return .superseded }
            return await self.performPushCollectible(
                bangumiID: bangumiID,
                type: type,
                requestID: requestID
            )
        }
        pendingPushes[bangumiID] = PendingPush(id: requestID, task: task)
        let result = await task.value
        guard pendingPushes[bangumiID]?.id == requestID else { return .superseded }
        pendingPushes[bangumiID] = nil
        let baseline = pushBaselines.removeValue(forKey: bangumiID)
        if case let .failed(reason, _) = result {
            return .failed(reason, revertTo: baseline)
        }
        return result
    }

    private func performPushCollectible(
        bangumiID: Int,
        type: CollectType,
        requestID: UUID
    ) async -> BangumiPushResult {
        await enqueue {
            guard self.pendingPushes[bangumiID]?.id == requestID else { return .superseded }
            if !self.initialized { await self.performPing() }
            guard self.initialized else {
                if self.lastError == nil {
                    self.lastError = String(localized: "未配置或未验证 Bangumi 账号")
                }
                let reason = self.lastError ?? String(localized: "未配置或未验证 Bangumi 账号")
                return .failed(reason, revertTo: nil)
            }
            do {
                try await BangumiAPI.updateCollectionThrows(subjectID: bangumiID, type: type)
                self.lastError = nil
                return .synced
            } catch {
                guard !Self.isUncertainWriteError(error) else {
                    let hint = Self.uncertainWriteHint(error)
                    self.lastError = nil
                    return .uncertain(hint)
                }
                let reason = Self.describeError(error)
                self.lastError = reason
                return .failed(reason, revertTo: nil)
            }
        }
    }

    // MARK: - 合并

    struct Plan: Sendable {
        var localOnlyUploads: [Upload] = []
        var remoteOnlyPuts: [LocalPut] = []
        var conflictUploads: [Upload] = []
        var conflictLocalUpdates: [LocalPut] = []

        var totalOperations: Int {
            localOnlyUploads.count + remoteOnlyPuts.count + conflictUploads.count + conflictLocalUpdates.count
        }
    }

    struct Upload: Sendable {
        var subjectID: Int
        var type: CollectType
    }

    struct LocalPut: Sendable {
        var entry: LibraryEntry
        var changeAction: Int
    }

    static func plan(
        local: [LibraryEntry],
        remote: [BangumiAPI.RemoteCollection],
        priority: BangumiSyncPriority
    ) -> Plan {
        var localMap: [Int: LibraryEntry] = [:]
        for entry in local where entry.collectType != .none {
            localMap[entry.id] = entry
        }
        var remoteMap: [Int: BangumiAPI.RemoteCollection] = [:]
        for item in remote {
            guard let type = collectType(bangumiType: item.type), type != .none else { continue }
            remoteMap[item.subjectID] = item
        }

        var plan = Plan()
        for id in localMap.keys.sorted() where remoteMap[id] == nil {
            let localEntry = localMap[id]!
            plan.localOnlyUploads.append(Upload(subjectID: id, type: localEntry.collectType))
        }
        for id in remoteMap.keys.sorted() where localMap[id] == nil {
            plan.remoteOnlyPuts.append(
                LocalPut(entry: entry(from: remoteMap[id]!), changeAction: 1)
            )
        }

        let sharedIDs = localMap.keys.filter { remoteMap[$0] != nil }.sorted()
        for id in sharedIDs {
            let existing = localMap[id]!
            let item = remoteMap[id]!
            guard let remoteType = collectType(bangumiType: item.type),
                  remoteType != existing.collectType else { continue }
            switch priority {
            case .localFirst:
                plan.conflictUploads.append(Upload(subjectID: id, type: existing.collectType))
            case .bangumiFirst:
                plan.conflictLocalUpdates.append(LocalPut(entry: entry(from: item), changeAction: 2))
            case .timeFirst:
                if existing.updatedAt >= item.updatedAt {
                    plan.conflictUploads.append(Upload(subjectID: id, type: existing.collectType))
                } else {
                    plan.conflictLocalUpdates.append(LocalPut(entry: entry(from: item), changeAction: 2))
                }
            }
        }
        return plan
    }

    static func collectType(bangumiType: Int) -> CollectType? {
        switch bangumiType {
        case 0: CollectType.none
        case 1: .wish
        case 2: .watched
        case 3: .watching
        case 4: .onHold
        case 5: .dropped
        default: nil
        }
    }

    private static func entry(from item: BangumiAPI.RemoteCollection) -> LibraryEntry {
        LibraryEntry(
            id: item.subjectID,
            type: collectType(bangumiType: item.type)?.rawValue ?? 0,
            name: item.name,
            nameCn: item.nameCn,
            summary: item.summary,
            airDate: item.airDate,
            imageURL: item.imageURL,
            rating: item.rating,
            rank: item.rank,
            tags: item.tags,
            totalEpisodes: item.totalEpisodes,
            currentEpisode: 0,
            addedAt: item.updatedAt,
            updatedAt: item.updatedAt
        )
    }

    private func apply(_ put: LocalPut) {
        if var existing = library.entry(for: put.entry.id) {
            existing.type = put.entry.type
            existing.updatedAt = put.entry.updatedAt
            if existing.nameCn.isEmpty { existing.nameCn = put.entry.nameCn }
            if existing.imageURL.isEmpty { existing.imageURL = put.entry.imageURL }
            library.upsert(existing)
        } else {
            library.upsert(put.entry)
        }
    }

    private func applyMany(_ puts: [LocalPut]) {
        guard !puts.isEmpty else { return }
        let existingByID = Dictionary(
            library.entries.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var updatedEntries: [LibraryEntry] = []
        updatedEntries.reserveCapacity(puts.count)
        for put in puts {
            if var existing = existingByID[put.entry.id] {
                existing.type = put.entry.type
                existing.updatedAt = put.entry.updatedAt
                if existing.nameCn.isEmpty { existing.nameCn = put.entry.nameCn }
                if existing.imageURL.isEmpty { existing.imageURL = put.entry.imageURL }
                updatedEntries.append(existing)
            } else {
                updatedEntries.append(put.entry)
            }
        }
        library.upsertMany(updatedEntries)
    }

    // MARK: - 错误文案

    nonisolated static func isUncertainWriteError(_ error: Error) -> Bool {
        if error is BangumiWriteError { return false }
        guard let networkError = error as? NetworkError else { return true }
        switch networkError {
        case let .badResponse(status, _, _):
            return status == 408 || !(400..<500).contains(status)
        case .timeout, .transport, .decoding, .cancelled:
            return true
        }
    }

    nonisolated static func uncertainWriteHint(_ error: Error) -> String {
        if let networkError = error as? NetworkError {
            switch networkError {
            case .timeout:
                return String(localized: "推送超时，暂未确认结果")
            case let .badResponse(status, _, _):
                return String(localized: "Bangumi 服务异常（HTTP \(status)），暂未确认推送结果")
            case .cancelled:
                return String(localized: "推送已取消，暂未确认结果")
            default:
                break
            }
        }
        return String(localized: "网络中断，暂未确认推送结果")
    }

    nonisolated static func describeError(_ error: Error) -> String {
        switch error {
        case BangumiSyncError.emptyToken:
            return String(localized: "请先在 Bangumi 配置中填写并保存 Access Token")
        case BangumiSyncError.incompleteUser:
            return String(localized: "Bangumi 用户信息不完整")
        case let BangumiSyncError.rejected(reason):
            if let reason {
                return String(localized: "Bangumi 拒绝访问：\(reason)")
            }
            return String(localized: "Access Token 无效或已过期，请在 Bangumi 配置中更换 Token")
        case let BangumiSyncError.unreachable(message):
            return message
        case BangumiSyncError.syncDisabled:
            return String(localized: "请先开启 Bangumi 同步")
        case let BangumiSyncError.uploadFailed(id):
            return String(localized: "同步失败：条目 \(id) 上传到 Bangumi 失败")
        case let BangumiSyncError.failed(message):
            return message
        case let error as BangumiWriteError:
            return error.localizedDescription
        case let error as NetworkError:
            if case let .badResponse(status, body, _) = error {
                switch status {
                case 401:
                    return String(localized: "Access Token 无效或已过期，请在 Bangumi 配置中更换 Token")
                case 403:
                    if let reason = BangumiAPI.serverDescription(from: body) {
                        return String(localized: "Bangumi 拒绝访问：\(reason)")
                    }
                    return String(localized: "Bangumi 拒绝访问，请检查 Token 权限或稍后重试")
                case 429:
                    return String(localized: "Bangumi 请求过于频繁，请稍后重试")
                default:
                    return String(localized: "Bangumi 服务请求失败（HTTP \(status)），请稍后重试")
                }
            }
            return error.localizedDescription
        case let error as DecodingError:
            return String(localized: "Bangumi 返回的数据格式异常：\(error.localizedDescription)")
        default:
            return String(localized: "Bangumi 操作失败，请稍后重试")
        }
    }
}

enum BangumiSyncError: LocalizedError {
    case emptyToken
    case incompleteUser
    case rejected(String?)
    case unreachable(String)
    case syncDisabled
    case uploadFailed(Int)
    case failed(String)

    var errorDescription: String? {
        BangumiSyncEngine.describeError(self)
    }
}
