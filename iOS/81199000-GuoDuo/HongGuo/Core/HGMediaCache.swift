import Foundation

/// 每集一个 HGProgressive（见 HGStream.swift）：边下边解密写进 episodes/<vid>.mp4.part，下完改名 <vid>.mp4。
/// 播放器拿 stream(for:) 边下边播；预下 / 推荐存货 / 海报等用 file(for:) 等整集落地。同一集只下一遍。
/// 只保留最近几集，避免占满空间。
actor HGMediaCache {
    static let shared = HGMediaCache()

    enum Phase: Equatable { case resolving, downloading(Double), decrypting }

    /// 能开播了：stream = 交给 HGStreamLoader 边下边播；file = 本地已经有整集
    enum Playable { case stream(HGProgressive), file(URL) }

    private let dir: URL
    private var inflight: [String: HGProgressive] = [:]
    private var order: [String] = []
    /// 推荐缓存 10 部（横竖各 5）+ 正在看的剧前后几集
    private let keep = 24
    /// 推荐存货占的名额（备 8 部 + 慢片后台下的几部）；其余 10 个名额给正在看的剧
    private static let pinBudget = 14
    /// 播放缓存上限（MB）：-1 = 默认（只按集数淘汰）；0 = 关闭（只留正在看和预下的）；其余为体积上限
    static let limitKey = "hg.cacheLimitMB"
    nonisolated static var limitMB: Int {
        UserDefaults.standard.object(forKey: limitKey) == nil ? -1 : UserDefaults.standard.integer(forKey: limitKey)
    }
    /// 最近用过的这几集不按体积淘汰（正在看的和前后相邻的）
    private static let recentKeep = 3
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 30
        c.allowsExpensiveNetworkAccess = true
        c.timeoutIntervalForResource = 300
        c.httpCookieAcceptPolicy = .never
        return URLSession(configuration: c)
    }()

    init() {
        dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("episodes", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // 上次的缓存留着（推荐存货下次打开直接用）；只清半截文件，按修改时间重建淘汰顺序
        let fm = FileManager.default
        // 缓存格式代号：换了出片方式（如绿果核心改过 HEVC 等级标注）时整目录清一次，避免旧的坏文件只出声音
        let gen = "lvcore-2", genKey = "hg.episodeCacheGen"
        if UserDefaults.standard.string(forKey: genKey) != gen {
            for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: f) }
            UserDefaults.standard.set(gen, forKey: genKey)
        }
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for f in files where f.pathExtension == "part" { try? fm.removeItem(at: f) }
        order = files.filter { $0.pathExtension == "mp4" }
            .sorted { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast) ?? .distantPast
                    < (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast) ?? .distantPast }
            .map { $0.deletingPathExtension().lastPathComponent }
    }

    /// 推荐存货：淘汰时跳过
    private var pinned = Set<String>()
    func setPinned(_ vids: Set<String>) { pinned = vids }
    /// 正在投到电视的那集：手机接着刷别的时不能被淘汰（电视还在从手机上拉）
    private var castPin: String?
    func setCastPin(_ vid: String?) { castPin = vid }

    /// 同步判断（不进 actor）：推荐存货恢复时用
    nonisolated static func hasFile(_ vid: String) -> Bool {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("episodes", isDirectory: true)
        return FileManager.default.fileExists(atPath: d.appendingPathComponent("\(vid).mp4").path)
    }

    /// 每集旁边的清晰度记录：<vid>.q（这集下的是哪一档、一共有哪些档）
    nonisolated static func tierURL(_ mp4: URL) -> URL { mp4.deletingPathExtension().appendingPathExtension("q") }
    nonisolated static func tierInfo(_ vid: String) -> HGTierInfo? {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("episodes", isDirectory: true)
        guard let data = try? Data(contentsOf: tierURL(d.appendingPathComponent("\(vid).mp4"))) else { return nil }
        return try? JSONDecoder().decode(HGTierInfo.self, from: data)
    }

    /// 缓存的这集不是现在要的清晰度：选了固定档位、而缓存的档位跟它该放的不一样（没记录的老缓存也算）。
    /// 自动档不因网速变化重下，缓存的就用
    private func isStale(_ vid: String) -> Bool {
        let pref = HGQuality.current
        guard pref != .auto else { return false }
        guard let info = Self.tierInfo(vid) else { return true }
        return info.wanted(pref).map { $0 != info.chosen } ?? false
    }

    private func remove(_ vid: String) {
        let t = dir.appendingPathComponent("\(vid).mp4")
        for u in [t, t.appendingPathExtension("part"), Self.tierURL(t)] { try? FileManager.default.removeItem(at: u) }
        order.removeAll { $0 == vid }
    }

    /// 换清晰度：停掉这集在下的、删掉缓存，下次播放按新档位重取。正在投屏的那集不动（电视还在拉）
    func invalidate(_ vid: String) -> Bool {
        guard vid != castPin else { return false }
        inflight.removeValue(forKey: vid)?.cancel()
        remove(vid)
        return true
    }

    private func job(_ vid: String, source: HGSource?, progress: (@Sendable (Phase) -> Void)?) -> HGProgressive {
        if let p = inflight[vid] {
            // 清晰度设置改过：按旧设置在下的不要了（自动档照用）
            if p.pref == HGQuality.current || HGQuality.current == .auto { p.addProgress(progress); return p }
            HGTrace.log("cache \(vid) 清晰度改了（\(p.pref.title) → \(HGQuality.current.title)），重下")
            inflight[vid] = nil; p.cancel()
        }
        let p = HGProgressive(vid: vid, target: dir.appendingPathComponent("\(vid).mp4"), session: session) { [weak self] ok in
            Task { await self?.done(vid, ok: ok) }
        }
        p.addProgress(progress)
        inflight[vid] = p
        p.start(source: source)
        return p
    }

    private func done(_ vid: String, ok: Bool) {
        // 只清已结束的那个任务：换清晰度时旧任务被取消、新任务已经顶上，别把新的清掉
        if inflight[vid]?.settled == true { inflight[vid] = nil }
        if ok { touch(vid) }
    }

    /// 播放用：文件头一到就能开播，不等整集
    func stream(for vid: String, source: HGSource? = nil, progress: (@Sendable (Phase) -> Void)? = nil) async throws -> Playable {
        if let offline = HGOffline.localFile(vid) { return .file(offline) }   // 离线下载过：直接放本地
        let target = dir.appendingPathComponent("\(vid).mp4")
        if FileManager.default.fileExists(atPath: target.path) {
            if isStale(vid) { HGTrace.log("cache \(vid) 缓存清晰度不符，按 \(HGQuality.current.title) 重下"); remove(vid) }
            else { touch(vid); return .file(target) }
        }
        let p = job(vid, source: source, progress: progress)
        switch try await p.ready() {
        case .stream: return .stream(p)
        case .file(let u): return .file(u)
        }
    }

    /// 等整集落地（预下、推荐存货、离线、海报）
    func file(for vid: String, source: HGSource? = nil, progress: (@Sendable (Phase) -> Void)? = nil) async throws -> URL {
        if let offline = HGOffline.localFile(vid) { return offline }
        let target = dir.appendingPathComponent("\(vid).mp4")
        if FileManager.default.fileExists(atPath: target.path) {
            if isStale(vid) { remove(vid) } else { touch(vid); return target }
        }
        let p = job(vid, source: source, progress: progress)
        let url = try await p.finishedFile()
        touch(vid)
        return url
    }

    /// 储存空间页「清理缓存」：停掉在下的、删掉整集缓存目录重建（正在播放的那集 AVPlayer 已打开文件句柄，照常播完）
    func clearForStorage() -> Bool {
        inflight.values.forEach { $0.cancel() }
        inflight.removeAll()
        order.removeAll()
        let ok = DYStorageFiles.resetCacheDirectory(dir)
        return ok && DYStorageFiles.removeVideoWork()
    }

    func prefetch(_ vid: String) {
        guard inflight[vid] == nil, !FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(vid).mp4").path) else { return }
        _ = job(vid, source: nil, progress: nil)
    }

    private func touch(_ vid: String) {
        order.removeAll { $0 == vid }
        order.append(vid)
        var i = 0
        while order.count - pinned.count > keep - Self.pinBudget, i < order.count {
            let old = order[i]
            if pinned.contains(old) || old == castPin { i += 1; continue }
            order.remove(at: i)
            let f = dir.appendingPathComponent("\(old).mp4")
            try? FileManager.default.removeItem(at: f)
            try? FileManager.default.removeItem(at: Self.tierURL(f))
        }
        enforceLimit()
    }

    /// 按设置的体积上限淘汰最久没用的整集；推荐存货、投屏中、正在下和最近几集不动
    func enforceLimit() {
        let mb = Self.limitMB
        guard mb >= 0 else { return }
        let budget = Int64(mb) << 20
        func bytes(_ vid: String) -> Int64 {
            let u = dir.appendingPathComponent("\(vid).mp4")
            return Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        var total = order.reduce(Int64(0)) { $0 + bytes($1) }
        let recent = Set(order.suffix(Self.recentKeep))
        var i = 0
        while total > budget, i < order.count {
            let old = order[i]
            if pinned.contains(old) || old == castPin || recent.contains(old) || inflight[old] != nil { i += 1; continue }
            total -= bytes(old)
            remove(old)
        }
    }

    /// 已经下好解密的本地文件（不触发下载）
    func cachedFile(_ vid: String) -> URL? {
        let u = dir.appendingPathComponent("\(vid).mp4")
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }
}
