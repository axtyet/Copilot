import Foundation
import Observation

@MainActor
@Observable
final class BangumiProgressService {
    private let settings: SettingsStore

    private var handled = Set<String>()
    private var notifiedFailureKeys = Set<String>()

    private static let maxQueueRetries = 5
    private static let queueItemTTL: TimeInterval = 7 * 24 * 60 * 60

    struct MarkedNotice: Equatable {
        let message: String
        let serial: Int
    }

    private(set) var markedNotice: MarkedNotice?
    private(set) var failureNotice: MarkedNotice?
    private var markedNoticeSerial = 0

    func clearMarkedNotice() {
        markedNotice = nil
    }

    func clearFailureNotice() {
        failureNotice = nil
    }

    private func noteMarked(episodeNumber: Int? = nil) {
        markedNoticeSerial += 1
        let text = episodeNumber.map { String(localized: "已标记第 \($0) 集看过") } ?? String(localized: "已标记本集看过")
        markedNotice = MarkedNotice(
            message: text,
            serial: markedNoticeSerial
        )
    }

    private func noteFailure(_ message: String, key: String? = nil) {
        if let key {
            guard notifiedFailureKeys.insert(key).inserted else { return }
        }
        markedNoticeSerial += 1
        failureNotice = MarkedNotice(
            message: message,
            serial: markedNoticeSerial
        )
    }

    private var episodeIndex: [Int: [Int: Int]] = [:]
    private var chain: Task<Void, Never>?

    init(settings: SettingsStore) {
        self.settings = settings
        NotificationCenter.default.addObserver(
            forName: .kazumiAppDidBecomeActive,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.flush() }
        }
    }

    private var enabled: Bool {
        settings.bangumiAutoMarkWatched
            && !settings.bangumiAccessToken
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
    }

    func onPosition(
        subjectID: Int,
        episodeNumber: Int,
        position: Double,
        duration: Double
    ) {
        guard subjectID > 0, episodeNumber > 0 else { return }
        guard duration.isFinite, duration >= 120 else { return }
        guard position.isFinite, position >= duration * 0.9 else { return }
        guard enabled else { return }
        let key = "\(subjectID):\(episodeNumber)"
        guard handled.insert(key).inserted else { return }
        let previous = chain
        chain = Task { [weak self] in
            _ = await previous?.value
            _ = await self?.markOnce(subjectID: subjectID, episodeNumber: episodeNumber)
        }
    }

    func markManually(subjectID: Int, episodeNumber: Int) async {
        guard subjectID > 0, episodeNumber > 0 else { return }
        guard !settings.bangumiAccessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            noteFailure(String(localized: "请先在设置中绑定 Bangumi 访问令牌"))
            return
        }
        _ = await markOnce(subjectID: subjectID, episodeNumber: episodeNumber, notifyOnFailure: true)
    }

    func flush() {
        guard enabled else { return }
        let previous = chain
        chain = Task { [weak self] in
            _ = await previous?.value
            await self?.drainQueue()
        }
    }

    // MARK: - 标记

    private func drainQueue() async {
        pruneExpiredQueueItems()
        let items = queuedItems
        guard !items.isEmpty else { return }
        for item in items {
            if await markOnce(subjectID: item.subjectID, episodeNumber: item.episodeNumber, notifyOnFailure: false) {
                incrementRetryOrDrop(item)
            } else {
                dequeue(subjectID: item.subjectID, episodeNumber: item.episodeNumber)
            }
        }
    }

    private func markOnce(
        subjectID: Int,
        episodeNumber: Int,
        notifyOnFailure: Bool = true
    ) async -> Bool {
        let key = "\(subjectID):\(episodeNumber)"
        let lookup = await resolveEpisodeID(subjectID: subjectID, episodeNumber: episodeNumber)
        let episodeID: Int
        switch lookup {
        case let .found(id):
            episodeID = id
        case .listUnavailable:
            enqueue(subjectID: subjectID, episodeNumber: episodeNumber)
            if notifyOnFailure {
                noteFailure(String(localized: "获取 Bangumi 剧集失败，已加入稍后重试"), key: key)
            }
            return true
        case .noSuchEpisode:
            KazumiLog.network.notice(
                "Bangumi: \(subjectID, privacy: .public) 没有第 \(episodeNumber, privacy: .public) 集，跳过"
            )
            dequeue(subjectID: subjectID, episodeNumber: episodeNumber)
            if notifyOnFailure {
                noteFailure(String(localized: "Bangumi 未找到第 \(episodeNumber) 集"), key: key)
            }
            return false
        }

        let result = await BangumiAPI.markEpisodeWatched(episodeID: episodeID)
        switch result {
        case .ok:
            KazumiLog.network.notice(
                "Bangumi: 已标记看过 \(subjectID, privacy: .public) 第 \(episodeNumber, privacy: .public) 集"
            )
            handled.insert(key)
            dequeue(subjectID: subjectID, episodeNumber: episodeNumber)
            noteMarked(episodeNumber: episodeNumber)
            return false
        case let .unauthorized(reason):
            KazumiLog.network.error("Bangumi: 自动标记看过失败，令牌无效")
            dequeue(subjectID: subjectID, episodeNumber: episodeNumber)
            if notifyOnFailure {
                if let reason {
                    noteFailure(String(localized: "Bangumi 标记看过失败：\(reason)"), key: key)
                } else {
                    noteFailure(String(localized: "Bangumi 标记看过失败：访问令牌已失效"), key: key)
                }
            }
            return false
        case .rejected:
            KazumiLog.network.error(
                "Bangumi: \(subjectID, privacy: .public) 第 \(episodeNumber, privacy: .public) 集在 Bangumi 上不存在，标记丢弃"
            )
            dequeue(subjectID: subjectID, episodeNumber: episodeNumber)
            if notifyOnFailure {
                noteFailure(String(localized: "Bangumi 标记看过失败：单集不存在"), key: key)
            }
            return false
        case .notCollected:
            KazumiLog.network.notice(
                "Bangumi: 该番未收藏，跳过本集标记（不改收藏状态）"
            )
            dequeue(subjectID: subjectID, episodeNumber: episodeNumber)
            if notifyOnFailure {
                noteFailure(String(localized: "Bangumi 标记看过失败：请先将番剧加入收藏"), key: key)
            }
            return false
        case let .rejectedRequest(reason):
            KazumiLog.network.error(
                "Bangumi: \(subjectID, privacy: .public) 第 \(episodeNumber, privacy: .public) 集标记被拒绝（\(reason, privacy: .public)），标记丢弃"
            )
            dequeue(subjectID: subjectID, episodeNumber: episodeNumber)
            if notifyOnFailure {
                noteFailure(String(localized: "Bangumi 标记看过失败：\(reason)"), key: key)
            }
            return false
        case let .failed(reason):
            KazumiLog.network.error(
                "Bangumi: 自动标记看过失败 \(subjectID, privacy: .public) 第 \(episodeNumber, privacy: .public) 集，进队列等下次补: \(reason)"
            )
            enqueue(subjectID: subjectID, episodeNumber: episodeNumber)
            if notifyOnFailure {
                noteFailure(String(localized: "Bangumi 标记第 \(episodeNumber) 集失败（\(reason)），已加入重试"), key: key)
            }
            return true
        }
    }

    // MARK: - 集数 → 单集 id

    private enum EpisodeLookup {
        case found(Int)
        case noSuchEpisode
        case listUnavailable
    }

    private func resolveEpisodeID(subjectID: Int, episodeNumber: Int) async -> EpisodeLookup {
        if let cached = episodeIndex[subjectID]?[episodeNumber] { return .found(cached) }
        let list = await BangumiAPI.episodes(subjectID: subjectID)
        guard !list.isEmpty else { return .listUnavailable }
        let mains = list.filter { $0.type == 0 }
        var index: [Int: Int] = [:]
        for episode in mains where episode.sort > 0 {
            index[Int(episode.sort)] = episode.id
        }
        for episode in mains where episode.ep > 0 {
            index[Int(episode.ep)] = episode.id
        }
        episodeIndex[subjectID] = index
        guard let id = index[episodeNumber] else { return .noSuchEpisode }
        return .found(id)
    }

    // MARK: - 待补队列（原版 bangumiProgressQueue）

    private struct QueueItem: Hashable {
        var subjectID: Int
        var episodeNumber: Int
        var retries: Int = 0
        var enqueuedAt: TimeInterval = Date().timeIntervalSince1970
    }

    private var queuedItems: [QueueItem] {
        guard let data = settings.bangumiProgressQueue.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }
        let now = Date().timeIntervalSince1970
        return raw.compactMap { item in
            guard let subject = item["s"] as? Int,
                  let episode = item["e"] as? Int,
                  subject > 0, episode > 0
            else { return nil }
            let retries = item["r"] as? Int ?? 0
            let enqueuedAt = item["t"] as? TimeInterval ?? now
            return QueueItem(subjectID: subject, episodeNumber: episode, retries: retries, enqueuedAt: enqueuedAt)
        }
    }

    private func writeQueue(_ items: [QueueItem]) {
        guard !items.isEmpty else {
            settings.bangumiProgressQueue = ""
            return
        }
        let raw: [[String: Any]] = items.map {
            ["s": $0.subjectID, "e": $0.episodeNumber, "r": $0.retries, "t": $0.enqueuedAt]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: raw),
              let text = String(data: data, encoding: .utf8)
        else { return }
        settings.bangumiProgressQueue = text
    }

    private func enqueue(subjectID: Int, episodeNumber: Int) {
        var items = queuedItems
        guard !items.contains(where: { $0.subjectID == subjectID && $0.episodeNumber == episodeNumber }) else { return }
        items.append(QueueItem(subjectID: subjectID, episodeNumber: episodeNumber))
        writeQueue(items)
    }

    private func dequeue(subjectID: Int, episodeNumber: Int) {
        var items = queuedItems
        let before = items.count
        items.removeAll { $0.subjectID == subjectID && $0.episodeNumber == episodeNumber }
        if items.count != before {
            writeQueue(items)
        }
    }

    private func incrementRetryOrDrop(_ item: QueueItem) {
        var items = queuedItems
        guard let idx = items.firstIndex(where: { $0.subjectID == item.subjectID && $0.episodeNumber == item.episodeNumber }) else {
            return
        }
        let nextRetries = items[idx].retries + 1
        if nextRetries >= Self.maxQueueRetries {
            items.remove(at: idx)
        } else {
            items[idx].retries = nextRetries
        }
        writeQueue(items)
    }

    private func pruneExpiredQueueItems() {
        let cutoff = Date().timeIntervalSince1970 - Self.queueItemTTL
        var items = queuedItems
        let before = items.count
        items.removeAll { $0.enqueuedAt < cutoff || $0.retries >= Self.maxQueueRetries }
        if items.count != before {
            writeQueue(items)
        }
    }
}
