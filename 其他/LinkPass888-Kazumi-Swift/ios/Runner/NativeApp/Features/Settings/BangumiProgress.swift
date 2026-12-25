//
//  BangumiProgress.swift
//  Kazumi
//
//  「自动标记看过」的消费端：一集看到 90% 就在 Bangumi 上把它标成看过。
//  对应 lib/services/bangumi_progress/bangumi_progress_service.dart。
//
//  为什么要有这一层：设置里那个开关没有别的读者，播放器不该自己拼接口，
//  也不该自己记住「这集标过了」——进度回调每秒都会来，不记住就会刷出一串重复请求。
//
//  与「自动同步追番」的关系：那是搬收藏状态，这是搬单集进度，两者互不依赖，
//  各自的开关管各自的活。
//
//  离线补标记：原版把没发出去的集数存进设置项 `bangumiProgressQueue`，
//  回到前台再补一次。这里照做（LP 4744「参考 main 的做法」）——不然在车上、
//  在地铁里看完的那一集，永远没人补。
//

import Foundation
import Observation

@MainActor
@Observable
final class BangumiProgressService {
    private let settings: SettingsStore

    /// 这次运行里已经处理过的「番剧:集数」。只记内存：重开 App 再标一次也不会错，
    /// 服务端同状态重复写是幂等的。
    private var handled = Set<String>()
    /// 这次运行里已经提示过失败的「番剧:集数」，避免同一集反复弹 HUD 打扰播放。
    private var notifiedFailureKeys = Set<String>()

    private static let maxQueueRetries = 5
    private static let queueItemTTL: TimeInterval = 7 * 24 * 60 * 60

    /// 标记提示信息（成功或失败提示）。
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

    /// 记一句「刚标记了」并换一个序号，保证消费端每次都算新值。
    private func noteMarked(episodeNumber: Int? = nil) {
        markedNoticeSerial += 1
        let text = episodeNumber.map { String(localized: "已标记第 \($0) 集看过") } ?? String(localized: "已标记本集看过")
        markedNotice = MarkedNotice(
            message: text,
            serial: markedNoticeSerial
        )
    }

    /// 记一句「标记失败」并换一个序号，供播放器 HUD 提示。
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

    /// 番剧 → (集数 → Bangumi 单集 id)。同一次播放里会反复问进度，缓存一次省一批请求。
    private var episodeIndex: [Int: [Int: Int]] = [:]
    /// 串行化：上一集还在标，下一集不要抢在同一条队列前面。
    private var chain: Task<Void, Never>?

    init(settings: SettingsStore) {
        self.settings = settings
        // 回到前台补一次上次没发出去的标记（原版 `attachLifecycle`）。
        // 服务跟着 App 活一辈子，不需要注销这条观察。
        NotificationCenter.default.addObserver(
            forName: .kazumiAppDidBecomeActive,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.flush() }
        }
    }

    /// 开关是否生效：既要拨开，也要有令牌 —— 对应原版 enabled()。
    private var enabled: Bool {
        settings.bangumiAutoMarkWatched
            && !settings.bangumiAccessToken
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
    }

    /// 播放器每次进度回调都调用它；不到 90% 或没开开关时立刻返回。
    ///
    /// 两条下限照原版：时长不到 2 分钟的不算（预览、短片），位置不到 90% 的不算。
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

    /// 手动标记某集为已看（如在选集面板快捷标记）。
    func markManually(subjectID: Int, episodeNumber: Int) async {
        guard subjectID > 0, episodeNumber > 0 else { return }
        guard !settings.bangumiAccessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            noteFailure(String(localized: "请先在设置中绑定 Bangumi 访问令牌"))
            return
        }
        _ = await markOnce(subjectID: subjectID, episodeNumber: episodeNumber, notifyOnFailure: true)
    }

    /// 把队列里欠着的标记补一遍（回前台、以及手动调用时）。
    ///
    /// 一条一条来：补到一半被系统杀掉，队列里剩下的还在，下次接着补。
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
            // 后台补偿队列静默执行，避免历史失败项在每次播放/回前台时反复弹 HUD 打扰用户。
            if await markOnce(subjectID: item.subjectID, episodeNumber: item.episodeNumber, notifyOnFailure: false) {
                incrementRetryOrDrop(item)
            } else {
                dequeue(subjectID: item.subjectID, episodeNumber: item.episodeNumber)
            }
        }
    }

    /// 标一集。返回 true 表示「这集还欠着」，已经写进队列等下次补。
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
            // 列表拉不下来多半是网络：先欠着，回前台再试（原版 eps 为空也入队）。
            enqueue(subjectID: subjectID, episodeNumber: episodeNumber)
            if notifyOnFailure {
                noteFailure(String(localized: "获取 Bangumi 剧集失败，已加入稍后重试"), key: key)
            }
            return true
        case .noSuchEpisode:
            // 服务端没有这一集（特别篇、未开播）：再试多少次也一样，丢掉。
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
            // 令牌没了或过期：这次就算了，不要拿一个失效凭据反复重试。
            // 403 附带服务端原因（邮箱未验证等），提示里带上，别误导用户换令牌。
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
            // 这部番不在收藏里。Bangumi 的单集接口挂在 `/collections/{subject_id}/`
            // 下面，没收藏就是 400，标不了。
            KazumiLog.network.notice(
                "Bangumi: 该番未收藏，跳过本集标记（不改收藏状态）"
            )
            dequeue(subjectID: subjectID, episodeNumber: episodeNumber)
            if notifyOnFailure {
                noteFailure(String(localized: "Bangumi 标记看过失败：请先将番剧加入收藏"), key: key)
            }
            return false
        case let .failed(reason):
            // 兜底核对远端实际状态：若请求超时但服务端已标成已看（或用户在网页手动标过），直接视作成功并出队。
            if await BangumiAPI.isEpisodeWatched(episodeID: episodeID) == true {
                KazumiLog.network.notice(
                    "Bangumi: 远端确认 \(subjectID, privacy: .public) 第 \(episodeNumber, privacy: .public) 集已看过，移除重试队列"
                )
                handled.insert(key)
                dequeue(subjectID: subjectID, episodeNumber: episodeNumber)
                return false
            }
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
        /// 找到了对应的 Bangumi 单集 id。
        case found(Int)
        /// 列表拉下来了，但没有这一集。
        case noSuchEpisode
        /// 列表没拉到（网络 / 接口失败），下次还能再试。
        case listUnavailable
    }

    /// 集数 → Bangumi 单集 id。
    ///
    /// 认集先用「当季话数」`ep`，再用绝对话数 `sort`，只看本篇（`type == 0`）——
    /// 原版 `bangumi_episode_matcher.dart` 的规矩。不能只看 `sort`：
    /// 第二季之后的 sort 接着上一季往下数，第三季第 1 集 sort 是 49，
    /// 拿播放器里的第 1 集去查 sort 永远查不到，标记就被当成「没有这一集」丢掉（LP 4744）。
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

    /// 队列原文：`[{"s": 番剧 id, "e": 集数, "r": 重试次数, "t": 入队时间戳}, …]`，向后兼容原版。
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
