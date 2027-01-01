import Foundation
import Observation

import CryptoKit

/// 观看记录（断点）/ 收藏 / 点赞，按账号分开存（照绿果TV：每个账号一份本地库，退出就看不到这个账号的）。
/// 未登录 = 「游客」一份；登录哪个红果账号就切到哪个账号那份。存 Application Support 下的 JSON。
@MainActor @Observable
final class HGLibrary {
    static let shared = HGLibrary()
    /// 当前是哪份库：nil = 未登录
    private(set) var accountID: String?

    struct Progress: Codable, Hashable {
        var series: HGSeries
        var episodeIndex: Int
        var position: Double
        var updatedAt: Date
    }

    private(set) var history: [Progress] = []
    private(set) var favorites: [HGSeries] = []
    private(set) var liked: Set<String> = []
    /// 每部剧看完过的集（下标）：选集里变色用
    private(set) var watched: [String: Set<Int>] = [:]
    /// 在本机删掉的云端观看记录：剧 id → 删除时间（毫秒）。云端每次都会重新拉回来，靠它把删过的挡掉；删除之后又看了才会重新出现
    private(set) var hiddenCloud: [String: Double] = [:]
    /// 倍速档位：播放页、操作台、设置共用；在哪选都一直记住
    static let rates: [Float] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 3.0]
    var rate: Float = 1.0 { didSet { UserDefaults.standard.set(rate, forKey: "hg.rate") } }

    private let dir: URL
    private var file: URL
    private var space = "guest"

    private init() {
        dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("library-guest.json")
        // 旧版本只有一份 library.json（登录前后混在一起）：留给下一个登录的账号认领，游客从空开始
        let legacy = dir.appendingPathComponent("library.json")
        if FileManager.default.fileExists(atPath: legacy.path) {
            try? FileManager.default.moveItem(at: legacy, to: dir.appendingPathComponent("library-legacy.json"))
            let d = UserDefaults.standard
            if let v = d.array(forKey: "hg.liked") { d.set(v, forKey: "hg.liked.legacy"); d.removeObject(forKey: "hg.liked") }
            if let v = d.data(forKey: "hg.likedSeries") { d.set(v, forKey: "hg.likedSeries.legacy"); d.removeObject(forKey: "hg.likedSeries") }
        }
        // 启动先用上次的那份（账号状态要等 JS 核心起来才知道，避免先闪一下游客的）
        load(UserDefaults.standard.string(forKey: "hg.library.account"))
        let r = UserDefaults.standard.float(forKey: "hg.rate")
        rate = r > 0 ? r : 1.0
    }

    private struct Saved: Codable { var history: [Progress]; var favorites: [HGSeries] }

    /// 登录 / 退出 / 换号时调：切到这个账号的那份库（nil = 游客）
    func switchAccount(_ id: String?) {
        let id = id.flatMap { $0.isEmpty ? nil : $0 }
        guard id != accountID else { return }
        load(id)
        UserDefaults.standard.set(id, forKey: "hg.library.account")
    }

    private func load(_ id: String?) {
        accountID = id
        space = id.map { "a-" + SHA256.hash(data: Data($0.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() } ?? "guest"
        file = dir.appendingPathComponent("library-\(space).json")
        // 第一次登录这个账号：认领旧版本那份混合记录
        let legacy = dir.appendingPathComponent("library-legacy.json")
        if id != nil, !FileManager.default.fileExists(atPath: file.path), FileManager.default.fileExists(atPath: legacy.path) {
            try? FileManager.default.moveItem(at: legacy, to: file)
            let d = UserDefaults.standard
            if let v = d.array(forKey: "hg.liked.legacy") { d.set(v, forKey: "hg.liked.\(space)"); d.removeObject(forKey: "hg.liked.legacy") }
            if let v = d.data(forKey: "hg.likedSeries.legacy") { d.set(v, forKey: "hg.likedSeries.\(space)"); d.removeObject(forKey: "hg.likedSeries.legacy") }
        }
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            history = saved.history; favorites = saved.favorites
        } else {
            history = []; favorites = []
        }
        liked = Set(UserDefaults.standard.stringArray(forKey: "hg.liked.\(space)") ?? [])
        watched = (try? Data(contentsOf: watchedFile)).flatMap { try? JSONDecoder().decode([String: Set<Int>].self, from: $0) } ?? [:]
        HGFollowStore.shared.clear()
        hiddenCloud = (UserDefaults.standard.dictionary(forKey: "hg.historyHidden.\(space)") as? [String: Double]) ?? [:]
        likedSeries = UserDefaults.standard.data(forKey: "hg.likedSeries.\(space)").flatMap { try? JSONDecoder().decode([HGSeries].self, from: $0) } ?? []
        likedVids = (UserDefaults.standard.dictionary(forKey: "hg.likedVids.\(space)") as? [String: [String]]) ?? [:]
    }

    func progress(for id: String) -> Progress? { history.first { $0.series.id == id } }

    private var watchedFile: URL { dir.appendingPathComponent("watched-\(space).json") }
    private func saveWatched() { if let d = try? JSONEncoder().encode(watched) { try? d.write(to: watchedFile, options: .atomic) } }
    /// 看过的集。老记录只存了看到第几集：还没开始逐集记的剧，把它前面的都算看过
    func watchedEpisodes(_ id: String) -> Set<Int> {
        watched[id] ?? Set(0..<max(0, progress(for: id)?.episodeIndex ?? 0))
    }
    func markWatched(_ id: String, episode: Int) {
        var s = watchedEpisodes(id)
        guard s.insert(episode).inserted || watched[id] == nil else { return }
        watched[id] = s; saveWatched()
    }

    func record(_ series: HGSeries, episode: Int, position: Double) {
        if watched[series.id] == nil { watched[series.id] = watchedEpisodes(series.id); saveWatched() }
        history.removeAll { $0.series.id == series.id }
        history.insert(Progress(series: series, episodeIndex: episode, position: position, updatedAt: Date()), at: 0)
        if history.count > 200 { history.removeLast(history.count - 200) }
        save()
    }

    /// 观看进度上报官方账号（红果 App「继续看 / 观看历史」）；同一集 30 秒内只报一次，换集立刻报
    private var lastReport: (vid: String, at: Date)?
    func reportCloud(_ series: HGSeries, vid: String, episode: Int, position: Double, force: Bool = false) {
        guard space != "guest", !vid.isEmpty else { return }
        if !force, let l = lastReport, l.vid == vid, Date().timeIntervalSince(l.at) < 30 { return }
        lastReport = (vid, Date())
        let sid = series.id, ms = Int(max(0, position) * 1000)
        Task.detached { await HGAPI.syncProgress(sid, vid: vid, index: episode, positionMs: ms) }
    }

    func removeHistory(_ id: String) {
        history.removeAll { $0.series.id == id }
        save()
        if watched.removeValue(forKey: id) != nil { saveWatched() }
        hiddenCloud[id] = Date().timeIntervalSince1970 * 1000
        if hiddenCloud.count > 500 { hiddenCloud = Dictionary(uniqueKeysWithValues: hiddenCloud.sorted { $0.value > $1.value }.prefix(500).map { ($0.key, $0.value) }) }
        UserDefaults.standard.set(hiddenCloud, forKey: "hg.historyHidden.\(space)")
    }

    /// 云端观看记录去掉本机已删的（删除之后云端又有新进度的保留）
    func visibleCloud(_ rows: [HGCloudHistoryRow]) -> [HGCloudHistoryRow] {
        guard !hiddenCloud.isEmpty else { return rows }
        return rows.filter { r in
            guard let t = hiddenCloud[r.series_id] else { return true }
            return (r.updatedAt ?? 0) > t
        }
    }

    func isFavorite(_ id: String) -> Bool { favorites.contains { $0.id == id } }

    func toggleFavorite(_ series: HGSeries) {
        let add = !isFavorite(series.id)
        if add { favorites.insert(series, at: 0) } else { favorites.removeAll { $0.id == series.id } }
        save()
        // 登录了就同步到红果官方账号「追剧」书架（没登录 / 失败只记日志，本机照常）
        guard space != "guest" else { return }
        let id = series.id
        Task.detached { await HGAPI.syncFavorite(id, add: add) }
    }

    func isLiked(_ vid: String) -> Bool { liked.contains(vid) }
    func toggleLike(_ vid: String, series: HGSeries? = nil) {
        if liked.contains(vid) {
            liked.remove(vid)
            // 这部剧点赞过的集都取消了，「我的 → 点赞」里也跟着去掉
            if let series, var vids = likedVids[series.id] {
                vids.removeAll { $0 == vid }
                if vids.isEmpty {
                    likedVids.removeValue(forKey: series.id)
                    likedSeries.removeAll { $0.id == series.id }
                    saveLikedSeries()
                } else {
                    likedVids[series.id] = vids
                }
                saveLikedVids()
            }
        } else {
            liked.insert(vid)
            // 「我的 → 点赞」按剧列：点过赞的剧放最前
            if let series {
                likedSeries.removeAll { $0.id == series.id }; likedSeries.insert(series, at: 0); saveLikedSeries()
                var vids = likedVids[series.id] ?? []
                if !vids.contains(vid) { vids.append(vid) }
                likedVids[series.id] = vids
                saveLikedVids()
            }
        }
        UserDefaults.standard.set(Array(liked.suffix(5000)), forKey: "hg.liked.\(space)")
        // 登录了就同步到红果官方账号（点赞数、官方 App「我的 → 点赞」）
        guard space != "guest" else { return }
        let like = liked.contains(vid), sid = series?.id ?? ""
        Task.detached { await HGAPI.syncLike(sid, vid: vid, like: like) }
    }
    /// 点过赞的剧（新→旧）
    private(set) var likedSeries: [HGSeries] = []
    /// 剧 id → 这部剧点过赞的集；「我的 → 点赞」里删一部剧时按它撤掉每一集的赞
    private var likedVids: [String: [String]] = [:]
    private func saveLikedSeries() {
        if likedSeries.count > 300 { likedSeries.removeLast(likedSeries.count - 300) }
        if let d = try? JSONEncoder().encode(likedSeries) { UserDefaults.standard.set(d, forKey: "hg.likedSeries.\(space)") }
    }
    private func saveLikedVids() {
        UserDefaults.standard.set(likedVids, forKey: "hg.likedVids.\(space)")
    }

    /// 「我的 → 点赞 → 管理」删一部剧：本机去掉，并把这部剧点过赞的集在红果账号上取消
    func removeLikedSeries(_ seriesID: String) {
        let vids = likedVids.removeValue(forKey: seriesID) ?? []
        likedSeries.removeAll { $0.id == seriesID }
        saveLikedSeries()
        saveLikedVids()
        guard !vids.isEmpty else { return }
        vids.forEach { liked.remove($0) }
        UserDefaults.standard.set(Array(liked.suffix(5000)), forKey: "hg.liked.\(space)")
        guard space != "guest" else { return }
        let sid = seriesID
        Task.detached { for vid in vids { await HGAPI.syncLike(sid, vid: vid, like: false) } }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Saved(history: history, favorites: favorites)) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
