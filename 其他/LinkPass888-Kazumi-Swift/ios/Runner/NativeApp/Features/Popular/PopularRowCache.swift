//
//  PopularRowCache.swift
//  Kazumi
//
//  推荐页每行结果的落盘缓存。
//
//  口径（LP 2733 / Ato 2734 / LP 2827 / Ato 2828，四行 2026-12-11
//  先后改掉天数过期）：
//  * 热门番组冷启动必拉最新清单，这份缓存只作首屏先画与离线兜底；
//  * 本季新番跟随时间表的季度：键固定不变（旧季清单还能先画、离线还能看），
//    payload 里记拉取时的季身份，时间表进入新季度、身份对不上才重新拉；
//  * 综合排名、收藏榜跟随日历季度：键里带季度标签（如 `ranked-mirror-2025-Q4`），
//    同一季度拉一次就一直用，跨季键变了、读不到才重新拉；
//  * 进推荐页先画缓存，再后台刷新；
//  * **缓存键要带上镜像来源**，否则切了加速方式还在读另一边的旧数据。
//  * 轮播十个番补全后的文字条目信息回写进热门番组缓存，保留原有 `savedAt`。
//  * 推荐页支持下拉刷新强制重拉四行。
//

import Foundation

@MainActor
final class PopularRowCache {
    static let shared = PopularRowCache()

    private struct Payload: Codable, Sendable {
        var savedAt: Date
        var items: [PopularPoster]
        /// 已补全轮播文字条目信息的番剧 ID；随热门清单一起落盘，新清单拉回后重置。
        var enrichedIDs: Set<Int>?
        /// 本季新番行拉取时的时间表季身份（形如 `2026-Q4`）；其余行不记。
        /// 旧版本存的 payload 没有这个字段，解出来是 nil，按身份对不上处理。
        var seasonIdentity: String?
    }

    /// 缓存目录；传 nil 表示用应用自己的存储根（Application Support/Kazumi/popular）。
    ///
    /// 不在 init 里就读 `AppEnvironment.storageRoot`：那是 MainActor 上的东西，
    /// 而 init 的隔离性取哪种写法都能编过，把它推到使用时读（本类所有用法本来就在 MainActor 上）。
    private let directory: URL?
    private let decoder = JSONDecoder()
    /// 内存缓存：避免同会话内反复读盘与 JSON 解码。
    private var memory: [String: Payload] = [:]

    init(directory: URL? = nil) {
        self.directory = directory
    }

    /// 缓存目录路径（写盘时在后台建目录，避免在主线程触碰文件系统）。
    private var root: URL {
        directory ?? AppEnvironment.storageRoot.appending(path: "popular")
    }

    /// 取缓存，**不看新旧**：旧的那份也照样先画出来，
    /// 再由调用方决定要不要后台刷新（这就是「先画缓存再刷新」）。
    func items(for key: String) -> [PopularPoster]? {
        guard let payload = load(key), !payload.items.isEmpty else { return nil }
        return payload.items
    }

    /// 这行缓存里已经补全过文字条目信息的番剧 ID。
    func enrichedIDs(for key: String) -> Set<Int> {
        load(key)?.enrichedIDs ?? []
    }

    /// 这份缓存的写入时间，供单元测试确认回写发生过。
    func savedAt(for key: String) -> Date? {
        load(key)?.savedAt
    }

    func store(
        _ items: [PopularPoster],
        for key: String,
        enrichedIDs: Set<Int> = [],
        seasonIdentity: String? = nil,
        savedAt: Date = Date()
    ) {
        guard !items.isEmpty else { return }
        let payload = Payload(
            savedAt: savedAt,
            items: items,
            enrichedIDs: enrichedIDs.isEmpty ? nil : enrichedIDs,
            seasonIdentity: seasonIdentity
        )
        memory[key] = payload
        writeToDisk(payload, for: key)
    }

    /// 这份缓存拉取时记的季身份（只有本季新番行记），没记过返回 nil。
    func seasonIdentity(for key: String) -> String? {
        load(key)?.seasonIdentity
    }

    /// 将轮播补全后的文字条目信息回写进缓存，同时保留原有 `savedAt`。
    func updateEnrichedItems(_ updatedItems: [PopularPoster], enrichedIDs: Set<Int>, for key: String) {
        guard var payload = load(key), !updatedItems.isEmpty else { return }
        let byID = Dictionary(updatedItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        payload.items = payload.items.map { byID[$0.id] ?? $0 }
        let merged = (payload.enrichedIDs ?? []).union(enrichedIDs)
        payload.enrichedIDs = merged.isEmpty ? nil : merged
        memory[key] = payload
        writeToDisk(payload, for: key)
    }

    private static let diskWrites = DispatchQueue(label: "Kazumi.PopularRowCache.write", qos: .utility)

    private func writeToDisk(_ payload: Payload, for key: String) {
        let targetDirectory = root
        let url = fileURL(key)
        Self.diskWrites.async {
            try? FileManager.default.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
            guard let data = try? JSONEncoder().encode(payload) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 等待当前已入队的后台写盘任务全部完成（主要供冷启动测试使用）。
    func waitForPendingWrites() async {
        await withCheckedContinuation { continuation in
            Self.diskWrites.async {
                continuation.resume()
            }
        }
    }

    // MARK: - 内部

    private func load(_ key: String) -> Payload? {
        if let cached = memory[key] { return cached }
        guard let data = try? Data(contentsOf: fileURL(key)),
              let payload = try? decoder.decode(Payload.self, from: data)
        else { return nil }
        memory[key] = payload
        return payload
    }

    private func fileURL(_ key: String) -> URL {
        // 键里可能带季度、标签、镜像来源，统一换成文件名安全的形状。
        let safe = key.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return root.appending(path: "\(safe).json")
    }
}

extension PopularRowCache {
    /// 一行缓存键的统一拼法。
    ///
    /// `source` 是镜像来源标记：趋势榜与评分榜走哪个域名结果不一样，
    /// 必须算进键里；季度接口只有镜像一条路，但照样带上，口径统一。
    static func key(_ name: String, source: String, extra: String? = nil) -> String {
        var key = "\(name)-\(source)"
        if let extra, !extra.isEmpty { key += "-\(extra)" }
        return key
    }

    /// 当前的来源标记：时间表与榜单线路决定热门 / 季度走缓存还是官方回退，
    /// 搜索线路决定排名 / 收藏走哪个域名，两边都算进键里，换线路不串缓存。
    static var currentSource: String {
        let routes = BangumiAcceleration.routes
        return "\(routes.timeline.rawValue)-\(routes.search.rawValue)"
    }

    /// 读缓存时的兜底来源：当前来源排第一，其余线路组合与旧版
    /// `mirror` / `direct` 标记依次排后。换线路（或升级换了键格式）后
    /// 新键下还没拉回来之前，先拿别的来源那份画首屏、离线兜底，
    /// 不能因为换了镜像就整行消失；新清单拉回来仍写当前来源的键。
    static var fallbackSources: [String] {
        var sources = [currentSource]
        for timeline in BangumiServiceClass.timeline.routes {
            for search in BangumiServiceClass.search.routes {
                let source = "\(timeline.rawValue)-\(search.rawValue)"
                if !sources.contains(source) { sources.append(source) }
            }
        }
        sources.append(contentsOf: ["mirror", "direct"])
        return sources
    }

    /// 本季度的键后缀，形如 `2025-Q4`。换季那一刻键就变了。
    static func currentSeasonTag(now: Date = Date()) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let year = calendar.component(.year, from: now)
        let month = calendar.component(.month, from: now)
        let quarter = (month - 1) / 3 + 1
        return "\(year)-Q\(quarter)"
    }

    /// 上一季度的键后缀。排名/收藏跨季后新键还没拉回来时，
    /// 先拿上一季那份画首屏、离线兜底。
    static func previousSeasonTag(now: Date = Date()) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let previous = calendar.date(byAdding: .month, value: -3, to: now) ?? now
        return currentSeasonTag(now: previous)
    }

    /// 把时间表存的季身份（`AnimeSeason.seasonRange().start`，形如 `2026-09-01`）
    /// 换算成和 `currentSeasonTag()` 同口径的季度标签（`2026-Q4`）。
    ///
    /// seasonRange 的起点刻意回退到季度首月的前一个月（放送日通常比季度起点
    /// 还早几天），所以标签月份是起点月份的下一个月；12 月起点对应下一年 Q1。
    /// 统一成标签再比较，时间表身份和日历退回身份同季时不会误判成换季。
    static func seasonTag(forTimelineSeasonStart start: String) -> String? {
        let parts = start.split(separator: "-")
        guard parts.count >= 2, let year = Int(parts[0]), let month = Int(parts[1]),
              (1...12).contains(month)
        else { return nil }
        let quarterMonth = month % 12 + 1
        let quarterYear = month == 12 ? year + 1 : year
        let quarter = (quarterMonth - 1) / 3 + 1
        return "\(quarterYear)-Q\(quarter)"
    }
}
