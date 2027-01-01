import SwiftUI

/// 我的（官方同款）：头像 / 昵称 / 红果号 / 关注·粉丝·获赞 → 快捷入口 → 历史 / 收藏 / 点赞 / 预约 标签 + 封面网格
struct HGMineView: View {
    enum Shelf: String, CaseIterable { case history = "历史", favorites = "收藏", likes = "点赞", reserve = "预约" }
    enum Filter: String, CaseIterable { case all = "全部", comic = "漫剧", ten = "看10集以上" }
    @State private var library = HGLibrary.shared
    @State private var feedbackStore = FCFeedbackStore.shared
    @ObservedObject private var noticeStore = ODNoticeStore.shared
    @State private var account: HGAccountStatus?
    @State private var info: HGAccountInfo?
    @State private var cloud: [HGCloudHistoryRow] = []
    @State private var cloudFavorites: [HGCloudFavorite] = []
    @State private var reserved: [HGSeries] = []
    @State private var cloudError: String?
    @State private var showLogin = false
    @State private var showSettings = false
    @State private var resume: HGPlayerRequest?
    @AppStorage("hg.mine.shelf") private var shelf: Shelf = .history
    @AppStorage(HGOffline.modeKey) private var offlineMode = false
    @State private var offline = HGOffline.shared
    @State private var filter: Filter = .all
    @State private var managing = false

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    quickRow
                    sourcesRow
                    VStack(alignment: .leading, spacing: 12) {
                        shelfTabs
                        if shelf == .history { filterRow }
                        if let cloudError { Text(cloudError).font(.caption).foregroundStyle(HGTheme.textTertiary).padding(.horizontal, 16) }
                        grid(width: geo.size.width - 32)
                            .padding(.horizontal, 16)
                    }
                    .padding(.vertical, 14)
                    .background(HGTheme.surface.opacity(0.55), in: UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous))
                    HGBrandFooter().padding(.horizontal, 16).padding(.bottom, 24)
                }
                .padding(.top, 8)
                .frame(width: geo.size.width)
            }
            .refreshable { await refreshAccount() }
        }
        .background(HGTheme.background)
        .toolbarVisibility(.hidden, for: .navigationBar)
        .navigationTitle("我的")
        .task { await refreshAccount() }
        .sheet(isPresented: $showLogin, onDismiss: { Task { await refreshAccount() } }) {
            HGLoginSheet { showLogin = false }.presentationDetents([.large])
        }
        .sheet(isPresented: $showSettings) { NavigationStack { HGMineSettings(signedIn: signedIn, onLogout: {
            Task { await logout() }
        }) }.presentationDetents([.large]) }
        .hgPresentsPlayer($resume)
        .navigationDestination(item: $openDetail) { HGDetailView(series: $0) }
    }

    // MARK: 顶部：头像 / 昵称 / 红果号 / 数字

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                // 未登录：头像和说明文字也能点开登录（原来只有「登录红果账号」标题可点）
                HStack(spacing: 14) {
                HGCachedImage(url: signedIn ? info?.avatar.flatMap(URL.init(string:)) : nil) {
                    Circle().fill(HGTheme.surfaceHigh).overlay(Image(systemName: "person.fill").font(.title).foregroundStyle(HGTheme.textTertiary))
                }
                .frame(width: 60, height: 60).clipShape(Circle())
                VStack(alignment: .leading, spacing: 6) {
                    if signedIn {
                        Text(info?.name ?? account?.account?.nickname ?? "红果用户").font(.headline).foregroundStyle(HGTheme.textPrimary).lineLimit(1)
                        if let uid = info?.uid ?? account?.account?.id {
                            Button { UIPasteboard.general.string = uid } label: {
                                HStack(spacing: 4) {
                                    Text("红果号：\(uid)").font(.caption).foregroundStyle(HGTheme.textTertiary)
                                    Image(systemName: "doc.on.doc").font(.caption2).foregroundStyle(HGTheme.textTertiary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        Button { showLogin = true } label: {
                            Text("登录红果账号").font(.headline).foregroundStyle(HGTheme.textPrimary)
                        }
                        .accessibilityIdentifier("hg.mine.login")
                        Text("手机号登录后同步推荐、观看记录、收藏、预约").font(.caption).foregroundStyle(HGTheme.textTertiary)
                    }
                }
                Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .onTapGesture { if !signedIn { showLogin = true } }
                // 遥控果多 TV：跟扫一扫并排，不用钻进设置
                NavigationLink { DTVRemoteScreen() } label: {
                    Image(systemName: "appletvremote.gen4").font(.system(size: 21, weight: .regular))
                        .foregroundStyle(HGTheme.textPrimary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("遥控")
                .accessibilityIdentifier("hg.mine.remote")
                // 扫一扫放到「我的」右上，不用钻进设置
                Button { HGRootRouter.shared.scan() } label: {
                    Image(systemName: "qrcode.viewfinder").font(.system(size: 22, weight: .regular))
                        .foregroundStyle(HGTheme.textPrimary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("扫一扫")
                .accessibilityIdentifier("hg.mine.scan")
            }
            if signedIn {
                HStack(alignment: .bottom, spacing: 22) {
                    stat(info?.follows ?? 0, "关注"); stat(info?.fans ?? 0, "粉丝"); stat(info?.likes ?? 0, "获赞")
                    Spacer()
                    if let m = info?.watchMinutes, m > 0 {
                        Text("累计观看 \(m >= 60 ? "\(m / 60)小时" : "\(m)分钟")").font(.caption).foregroundStyle(HGTheme.textTertiary)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private func stat(_ n: Int, _ title: String) -> some View {
        VStack(spacing: 2) {
            Text(n >= 10_000 ? String(format: "%.1fw", Double(n) / 1e4) : "\(n)").font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(HGTheme.textPrimary)
            Text(title).font(.caption2).foregroundStyle(HGTheme.textSecondary)
        }
    }

    // MARK: 快捷入口：一排图标，按屏宽均分（离线 / 下载 / 储存 / 设置）

    private var quickRow: some View {
        HStack(spacing: 0) {
            // 离线播放：点一下切换，首页换成「离线影片」专辑架（坐飞机没网也能看）
            Button {
                offlineMode.toggle()
                if offlineMode { HGRootRouter.shared.go(.discover) }
            } label: {
                quickTile(offlineMode ? "airplane.circle.fill" : "airplane", "离线",
                          sub: offlineMode ? "已开启" : "\(offline.playable.count) 部可看", on: offlineMode)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hg.mine.offline")
            NavigationLink { HGOfflineManager() } label: {
                quickTile("arrow.down.circle", "下载",
                          sub: offline.all.isEmpty ? "离线管理" : ByteCountFormatter.string(fromByteCount: offline.totalBytes, countStyle: .file))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hg.mine.downloads")
            NavigationLink { DYStorageScreen() } label: { quickTile("internaldrive", "储存", sub: "清理缓存") }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hg.mine.storage")
            Button { showSettings = true } label: {
                quickTile("gearshape", "设置", sub: noticeStore.unread > 0 ? "有新通知" : feedbackStore.unreadCount > 0 ? "反馈有进度" : "主题 / 更新",
                          dot: noticeStore.unread > 0 || feedbackStore.unreadCount > 0)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hg.mine.settings")
        }
        .padding(.vertical, 12)
        .background(HGTheme.surface, in: RoundedRectangle(cornerRadius: HGTheme.radius + 4, style: .continuous))
        .padding(.horizontal, 16)
    }

    /// 我的片源：自己添加的直播源、家里 NAS 的影库
    private var sourcesRow: some View {
        NavigationLink { HGSourcesScreen() } label: {
            HStack(spacing: 12) {
                Image(systemName: "play.tv").font(.system(size: 20)).foregroundStyle(HGTheme.textPrimary).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("我的片源").font(.footnote.weight(.medium)).foregroundStyle(HGTheme.textPrimary)
                    Text("自己添加的直播源、NAS 影库").font(.caption2).foregroundStyle(HGTheme.textTertiary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(HGTheme.textTertiary)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(HGTheme.surface, in: RoundedRectangle(cornerRadius: HGTheme.radius + 4, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .accessibilityIdentifier("hg.mine.sources")
    }

    /// 图标在上、名字、一行小字；四格均分整行宽
    private func quickTile(_ icon: String, _ t: String, sub: String, on: Bool = false, dot: Bool = false) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 21, weight: .regular))
                .frame(height: 26)
                .foregroundStyle(on ? HGTheme.accent : HGTheme.textPrimary)
                .overlay(alignment: .topTrailing) {
                    if dot { Circle().fill(HGTheme.accent).frame(width: 7, height: 7).offset(x: 4, y: -1) }
                }
            Text(t).font(.footnote.weight(.medium)).foregroundStyle(on ? HGTheme.accent : HGTheme.textPrimary)
            Text(sub).font(.caption2).foregroundStyle(HGTheme.textTertiary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    // MARK: 历史 / 收藏 / 点赞 / 预约

    private var shelfTabs: some View {
        HStack(alignment: .firstTextBaseline, spacing: 22) {
            ForEach(Shelf.allCases, id: \.self) { t in
                Button { shelf = t; managing = false; expanded = false } label: {
                    Text(t.rawValue).font(t == shelf ? .headline : .subheadline)
                        .foregroundStyle(t == shelf ? HGTheme.textPrimary : HGTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hg.mine.tab.\(t.rawValue)")
            }
            Spacer()
        }
        .padding(.horizontal, 16)
    }

    private var filterRow: some View {
        HStack(spacing: 8) {
            ForEach(Filter.allCases, id: \.self) { f in
                let on = f == filter
                Button { filter = f } label: {
                    Text(f.rawValue).font(.caption).padding(.horizontal, 12).frame(height: 28)
                        .background(on ? HGTheme.accent.opacity(0.2) : HGTheme.surfaceHigh, in: RoundedRectangle(cornerRadius: HGTheme.radiusSmall + 2, style: .continuous))
                        .foregroundStyle(on ? HGTheme.accent : HGTheme.textSecondary)
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Button(managing ? "完成" : "管理") { managing.toggle() }.font(.caption).foregroundStyle(HGTheme.textPrimary)
                .accessibilityIdentifier("hg.mine.manage")
        }
        .padding(.horizontal, 16)
    }

    private struct Cell: Identifiable { let series: HGSeries; let sub: String?; let history: HGCloudHistoryRow?; var id: String { series.id } }

    private var cells: [Cell] {
        switch shelf {
        case .history:
            return mergedHistory.filter { r in
                switch filter {
                case .all: true
                case .comic: (r.series.tags ?? []).contains("漫剧") || r.series_title.contains("漫")
                case .ten: r.vid_index >= 10
                }
            }.map { Cell(series: $0.series, sub: "\(max(1, $0.vid_index))集/\($0.total.map(String.init) ?? "?")集", history: $0) }
        case .favorites:
            let seen = seenIndex
            return mergedFavorites.map { Cell(series: $0, sub: favoriteSub($0, seen: seen), history: nil) }
        case .likes:
            let seen = seenIndex
            return likedSeries.map { Cell(series: $0, sub: favoriteSub($0, seen: seen), history: nil) }
        case .reserve:
            return reserved.map { Cell(series: $0, sub: $0.heat ?? ($0.upcoming == true ? "待上线" : "已上线"), history: nil) }
        }
    }

    /// 点过赞的剧（本机记录；红果账号的点赞列表没有公开接口）
    private var likedSeries: [HGSeries] { library.likedSeries }

    /// 历史 / 收藏 / 点赞 / 预约：默认只露最近 6 部，其余折叠，点「展开」看全部
    @State private var expanded = false
    private static let foldLimit = 6

    @ViewBuilder private func grid(width: CGFloat) -> some View {
        let full = cells
        let list = expanded || managing ? full : Array(full.prefix(Self.foldLimit))
        if list.isEmpty {
            Text(emptyText).font(.footnote).foregroundStyle(HGTheme.textTertiary).frame(maxWidth: .infinity).padding(.vertical, 40)
        } else {
            // 封面宽约 110（官方外屏一排 3 个），列数按宽度自适应
            let n = max(3, Int((width + 10) / 120))
            let w = (width - CGFloat(n - 1) * 10) / CGFloat(n)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(w), spacing: 10, alignment: .top), count: n), spacing: 16) {
                ForEach(list) { c in
                    Button { open(c) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Color.clear.aspectRatio(3 / 4, contentMode: .fit)
                                .overlay { HGCoverFill(url: c.series.coverURL) }
                                .overlay(alignment: .topTrailing) {
                                    if let b = c.series.badge ?? (c.series.upcoming == true ? "待上线" : nil) {
                                        Text(b).font(.caption2.weight(.semibold)).foregroundStyle(.white)
                                            .padding(.horizontal, 5).padding(.vertical, 2)
                                            .background(.black.opacity(0.5), in: UnevenRoundedRectangle(bottomLeadingRadius: 6, style: .continuous))
                                    }
                                }
                                .overlay(alignment: .topLeading) {
                                    if managing { Image(systemName: "minus.circle.fill").font(.title3).foregroundStyle(.white, HGTheme.accent).padding(4) }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: HGTheme.radius, style: .continuous))
                            Text(c.series.series_title).font(.footnote).foregroundStyle(HGTheme.textPrimary).lineLimit(1)
                            if let sub = c.sub { Text(sub).font(.caption2).foregroundStyle(HGTheme.textTertiary).lineLimit(1) }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("hg.mine.cell")
                }
            }
            .accessibilityIdentifier(shelf == .history ? "hg.shelf.history" : "hg.shelf.\(shelf)")
            if full.count > Self.foldLimit && !managing {
                Button { withAnimation(.snappy(duration: 0.25)) { expanded.toggle() } } label: {
                    HStack(spacing: 4) {
                        Text(expanded ? "收起" : "展开全部 \(full.count) 部")
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2.weight(.semibold))
                    }
                    .font(.footnote).foregroundStyle(HGTheme.textSecondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(HGTheme.surface, in: RoundedRectangle(cornerRadius: HGTheme.radius, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.top, 12)
                .accessibilityIdentifier("hg.mine.fold")
            }
        }
    }

    private var emptyText: String {
        switch shelf {
        case .history: "还没有观看记录"
        case .favorites: "还没有收藏"
        case .likes: "还没有点赞"
        case .reserve: signedIn ? "还没有预约" : "登录红果账号后显示预约"
        }
    }

    @State private var openDetail: HGSeries?

    private func open(_ c: Cell) {
        if managing {
            switch shelf {
            case .history: library.removeHistory(c.id); cloud.removeAll { $0.series_id == c.id }
            case .favorites: if library.isFavorite(c.id) { library.toggleFavorite(c.series) }
            case .likes: library.removeLikedSeries(c.id)
            default: break
            }
            return
        }
        if let h = c.history { Task { await play(h) } } else { openDetail = c.series }
    }

    private var signedIn: Bool { account?.signedIn == true }

    /// 本机记录 + 云端记录：同一部取最后看的那条（本机记录转成同一种行，episode_id 为空 = 按集序号定位）
    private var mergedHistory: [HGCloudHistoryRow] {
        let local = library.history.map { p in
            HGCloudHistoryRow(series_id: p.series.id, series_title: p.series.series_title, cover: p.series.cover,
                              episode_id: "", vid_index: p.episodeIndex + 1, currentTime: p.position,
                              total: p.series.episode_count, updatedAt: p.updatedAt.timeIntervalSince1970 * 1000)
        }
        var best: [String: HGCloudHistoryRow] = [:]
        for r in library.visibleCloud(cloud) + local {
            if let old = best[r.series_id], (old.updatedAt ?? 0) >= (r.updatedAt ?? 0) {
                // 封面 / 集数互相补
                if (old.cover ?? "").isEmpty, let c = r.cover, !c.isEmpty { best[r.series_id] = old.with(cover: c) }
                continue
            }
            var r = r
            if (r.cover ?? "").isEmpty, let c = best[r.series_id]?.cover { r = r.with(cover: c) }
            best[r.series_id] = r
        }
        return best.values.sorted { ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0) }
    }

    /// 剧 id → 看到第几集。云端 + 本机合并只算一次，别在每个封面里各算一遍（登录后记录多，会卡主线程）
    private var seenIndex: [String: Int] {
        Dictionary(mergedHistory.map { ($0.series_id, max(1, $0.vid_index)) }, uniquingKeysWith: { a, _ in a })
    }

    private func favoriteSub(_ s: HGSeries, seen index: [String: Int]) -> String? {
        let total = s.episode_count.map { "共\($0)集" }
        let seen: Int? = index[s.id] ?? library.progress(for: s.id).map { $0.episodeIndex + 1 }
        guard let seen else { return total }
        return ["看到第\(seen)集", total].compactMap { $0 }.joined(separator: " · ")
    }

    /// 红果 App 收藏在前（按收藏时间），再接本机收藏里云端没有的
    private var mergedFavorites: [HGSeries] {
        var seen = Set<String>()
        return (cloudFavorites.map(\.series) + library.favorites).filter { seen.insert($0.id).inserted }
    }

    private func row(_ s: HGSeries, subtitle: String?) -> some View {
        HStack(spacing: 12) {
            HGCover(url: s.coverURL).frame(width: 46)
            VStack(alignment: .leading, spacing: 4) {
                Text(s.series_title).foregroundStyle(HGTheme.textPrimary).lineLimit(1)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(HGTheme.textSecondary) }
            }
        }
    }

    @State private var refreshGen = 0

    private func logout() async {
        refreshGen += 1
        account = HGAccountStatus(signedIn: false, account: nil)
        info = nil; cloud = []; cloudFavorites = []; reserved = []; cloudError = nil
        library.switchAccount(nil)
        showSettings = false
        do { try await HGAPI.logout() } catch { cloudError = "退出失败：\(error.localizedDescription)" }
        await refreshAccount()
    }

    private func refreshAccount() async {
        refreshGen += 1
        let g = refreshGen
        #if DEBUG
        // 测试：假装已登录、云端有 N 条记录（看排版用，不连红果账号）
        if let n = Int(ProcessInfo.processInfo.environment["HG_DEMO_CLOUD"] ?? ""),
           let page = try? await HGAPI.browse(.hot, page: 1) {
            account = HGAccountStatus(signedIn: true, account: HGAccountProfile(id: "demo", nickname: "用户 演示"))
            let now = Date().timeIntervalSince1970 * 1000
            cloud = page.results.prefix(n).enumerated().map { i, s in
                HGCloudHistoryRow(series_id: s.series_id, series_title: s.series_title, cover: s.cover,
                                  episode_id: "", vid_index: i % 9 + 1, currentTime: 0, total: s.episode_count,
                                  updatedAt: now - Double(i) * 3_600_000 - 60_000)
            }
            cloudFavorites = page.results.suffix(4).map { HGCloudFavorite(series_id: $0.series_id, series_title: $0.series_title, cover: $0.cover, episode_count: $0.episode_count) }
            return
        }
        #endif
        let st = try? await HGAPI.accountStatus()
        guard g == refreshGen else { return }
        account = st
        guard account?.signedIn == true else { cloud = []; cloudFavorites = []; reserved = []; info = nil; return }
        async let h = Result { try await HGAPI.cloudHistoryAll() }
        async let f = Result { try await HGAPI.cloudFavorites() }
        async let i = try? HGAPI.accountInfo()
        async let r = try? HGAPI.reservations()
        let (iv, rv, hv, fv) = (await i, await r, await h, await f)
        // 中途退出 / 又刷了一次：这批结果作废
        guard g == refreshGen, account?.signedIn == true else { return }
        info = iv
        reserved = rv ?? []
        var errors: [String] = []
        switch hv {
        case .success(let rows): cloud = rows
        case .failure(let e): errors.append("观看记录读取失败：\(e.localizedDescription)")
        }
        switch fv {
        case .success(let rows): cloudFavorites = rows
        case .failure(let e): errors.append("收藏读取失败：\(e.localizedDescription)")
        }
        cloudError = errors.isEmpty ? nil : errors.joined(separator: "\n")
    }

    /// 云端记录续播：按分集编号定位，找不到就从记录的集序号开始，不把云端进度套到第 1 集。
    private func play(_ r: HGCloudHistoryRow) async {
        guard let d = try? await HGAPI.detail(r.series_id) else { return }
        let byVid = r.episode_id.isEmpty ? nil : d.episodes.firstIndex { $0.vid == r.episode_id }
        let idx = byVid ?? (r.vid_index > 0 && !d.episodes.isEmpty ? min(d.episodes.count - 1, r.vid_index - 1) : nil)
        guard let idx else { return }
        var s = r.series; s.episode_count = d.episodes.count
        if (s.cover ?? "").isEmpty { s.cover = d.cover }
        // 云端记录：分集编号对上才续进度；本机记录（没有分集编号）按集序号续
        let exact = byVid != nil || (r.episode_id.isEmpty && idx == r.vid_index - 1)
        resume = HGPlayerRequest(series: s, episodes: d.episodes, index: idx, startAt: exact ? r.currentTime : 0)
    }
}

/// 登录红果账号：手机号 + 验证码（默认，照绿果TV）/ 另一台手机扫码。
/// 红果 App「扫一扫」只认相机实时扫，不认相册截图 → 扫码只适合拿另一台手机对着屏幕扫。
struct HGLoginSheet: View {
    enum Mode: String, CaseIterable { case phone = "手机号登录", qr = "扫码登录" }
    let done: () -> Void
    @State private var mode: Mode = .phone

    var body: some View {
        VStack(spacing: 14) {
            Picker("登录方式", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("hg.login.mode")
            switch mode {
            case .phone: HGPhoneLogin(done: done)
            case .qr: HGQRLoginPane(done: done)
            }
            Spacer(minLength: 0)
            Text("登录后推荐按你的红果账号来，并同步观看记录、收藏、预约（只读，不会改动账号）。")
                .font(.caption2).foregroundStyle(HGTheme.textTertiary).multilineTextAlignment(.center)
        }
        .padding(20)
    }
}

/// 手机号 + 验证码；红果风控时要求「用这个手机号发一条短信」做二次验证
struct HGPhoneLogin: View {
    let done: () -> Void
    @AppStorage("hg.login.area") private var area = "86"
    @State private var phone = ""
    @State private var code = ""
    @State private var sentAt: Date?
    @State private var busy = false
    @State private var message: String?
    @State private var mfa: HGPhoneStep?
    @State private var polling: Task<Void, Never>?
    @State private var now = Date()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    @Environment(\.openURL) private var openURL

    private var digits: String { phone.filter { $0.isASCII && $0.isNumber } }
    /// 区号留空按 86
    private var areaCode: String { let a = area.filter { $0.isASCII && $0.isNumber }; return a.isEmpty ? "86" : String(a.prefix(4)) }
    /// 大陆号固定 11 位；其他国家 / 地区长度不一，只挡明显不对的
    private var phoneValid: Bool { areaCode == "86" ? digits.count == 11 : (5...14).contains(digits.count) }
    private var cooldown: Int { sentAt.map { max(0, 60 - Int(now.timeIntervalSince($0))) } ?? 0 }

    var body: some View {
        VStack(spacing: 12) {
            if let mfa, let number = mfa.number, let content = mfa.content {
                mfaPane(number: number, content: content)
            } else {
                HStack(spacing: 8) {
                    HStack(spacing: 1) {
                        Text("+").foregroundStyle(HGTheme.textSecondary)
                        TextField("86", text: $area)
                            .keyboardType(.numberPad).frame(width: 42)
                            .accessibilityLabel("国家 / 地区区号").accessibilityIdentifier("hg.login.area")
                    }
                    TextField("手机号", text: $phone)
                        .keyboardType(.numberPad).textContentType(.telephoneNumber)
                        .accessibilityIdentifier("hg.login.phone")
                }
                .padding(.horizontal, 14).frame(height: 46)
                .background(HGTheme.surfaceHigh, in: RoundedRectangle(cornerRadius: HGTheme.radius, style: .continuous))
                HStack(spacing: 8) {
                    TextField("验证码", text: $code)
                        .keyboardType(.numberPad).textContentType(.oneTimeCode)
                        .accessibilityIdentifier("hg.login.code")
                    Button(cooldown > 0 ? "\(cooldown) 秒后重发" : (sentAt == nil ? "获取验证码" : "重新获取")) { Task { await send() } }
                        .font(.subheadline).disabled(busy || cooldown > 0 || !phoneValid)
                        .accessibilityIdentifier("hg.login.send")
                }
                .padding(.horizontal, 14).frame(height: 46)
                .background(HGTheme.surfaceHigh, in: RoundedRectangle(cornerRadius: HGTheme.radius, style: .continuous))
                Button { Task { await login() } } label: {
                    Group { if busy { ProgressView() } else { Text("登录") } }
                        .font(.headline).frame(maxWidth: .infinity).frame(height: 46)
                }
                .buttonStyle(.borderedProminent).tint(HGTheme.accent)
                .disabled(busy || sentAt == nil || code.count < 4)
                .accessibilityIdentifier("hg.login.submit")
                Text("验证码由红果发到你的手机，果多只转交给红果登录，不保存手机号。")
                    .font(.caption2).foregroundStyle(HGTheme.textTertiary).multilineTextAlignment(.center)
            }
            if let message { Text(message).font(.footnote).foregroundStyle(HGTheme.textSecondary).multilineTextAlignment(.center) }
        }
        .onReceive(tick) { now = $0 }
        .onDisappear { polling?.cancel(); Task { await HGAPI.phoneCancel() } }
    }

    private func mfaPane(number: String, content: String) -> some View {
        VStack(spacing: 10) {
            Text("红果要求短信验证").font(.headline)
            Text("用 +\(areaCode) \(digits.suffix(4).isEmpty ? "" : "尾号 \(digits.suffix(4)) ")的手机，发送下面这条短信。发出后这里会自动登录。")
                .font(.footnote).foregroundStyle(HGTheme.textSecondary).multilineTextAlignment(.center)
            VStack(spacing: 4) {
                Text("发送到").font(.caption).foregroundStyle(HGTheme.textTertiary)
                Text(number).font(.title3.monospacedDigit().weight(.semibold)).textSelection(.enabled)
                Text("短信内容").font(.caption).foregroundStyle(HGTheme.textTertiary).padding(.top, 4)
                Text(content).font(.title3.monospacedDigit().weight(.semibold)).textSelection(.enabled)
            }
            .frame(maxWidth: .infinity).padding(12)
            .background(HGTheme.surfaceHigh, in: RoundedRectangle(cornerRadius: HGTheme.radius, style: .continuous))
            Button {
                let body = content.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? content
                if let url = URL(string: "sms:\(number.replacingOccurrences(of: " ", with: ""))&body=\(body)") { openURL(url) }
            } label: { Text("去发短信").font(.headline).frame(maxWidth: .infinity).frame(height: 46) }
                .buttonStyle(.borderedProminent).tint(HGTheme.accent)
                .accessibilityIdentifier("hg.login.sms")
            Button("已发送，立即验证") { Task { await verifyOnce() } }.font(.subheadline)
            Button("换个号码 / 重新获取验证码") { polling?.cancel(); mfa = nil; code = ""; sentAt = nil; message = nil }
                .font(.footnote).foregroundStyle(HGTheme.textSecondary)
        }
    }

    private func send() async {
        busy = true; message = nil
        defer { busy = false }
        do { try await HGAPI.phoneSend("+\(areaCode)\(digits)"); sentAt = Date(); now = Date(); message = "验证码已发送" }
        catch { message = error.localizedDescription }
    }

    private func login() async {
        busy = true; message = nil
        defer { busy = false }
        do { handle(try await HGAPI.phoneLogin(code.filter(\.isNumber))) }
        catch { message = error.localizedDescription }
    }

    private func handle(_ step: HGPhoneStep) {
        switch step.state {
        case "ok":
            // 轮询和手点共用同一次验证结果，只收尾一次
            polling?.cancel()
            guard message != "登录成功" else { return }
            message = "登录成功"; done()
        case "mfa":
            mfa = step; message = nil
            polling?.cancel()
            // 发完短信服务端要几秒才收到：每 4 秒问一次，最多 3 分钟
            polling = Task {
                for _ in 0..<45 {
                    try? await Task.sleep(for: .seconds(4))
                    if Task.isCancelled { return }
                    do {
                        let s = try await HGAPI.phoneVerify()
                        if s.state != "pending" { handle(s); return }
                    } catch let e as HGError where ["MFA_EXPIRED", "INPUT"].contains(e.code) {
                        // 验证已结束就别再空转，把原因亮出来
                        if !Task.isCancelled { message = e.localizedDescription }
                        return
                    } catch {}
                }
            }
        case "pending": message = "还没收到你发的短信，发出后稍等几秒"
        default: message = "登录已取消，请重试"
        }
    }

    private func verifyOnce() async {
        do { handle(try await HGAPI.phoneVerify()) } catch { message = error.localizedDescription }
    }
}

/// 扫码：红果「扫一扫」只认相机实时扫，截图/相册里的码扫不了 → 用另一台手机对着本屏扫
struct HGQRLoginPane: View {
    let done: () -> Void
    @State private var qr: HGQRLogin?
    @State private var image: UIImage?
    @State private var message = "正在获取二维码…"
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: HGTheme.radius).fill(.white).frame(width: 200, height: 200)
                if let image { Image(uiImage: image).interpolation(.none).resizable().scaledToFit().frame(width: 184, height: 184) }
                else { ProgressView().tint(.black) }
            }
            Text(message).font(.footnote).foregroundStyle(HGTheme.textSecondary).multilineTextAlignment(.center)
            Text("用另一台已登录红果的手机，打开红果 App「我的 → 右上角扫一扫」，对准这个二维码扫描并确认。\n红果不支持识别截图或相册里的二维码；只有这一台手机时请用「手机号登录」。")
                .font(.caption2).foregroundStyle(HGTheme.textTertiary).multilineTextAlignment(.center)
            Button("刷新二维码") { start() }.font(.footnote)
        }
        .onAppear { start() }
        .onDisappear { task?.cancel(); if let id = qr?.loginId { Task { await HGAPI.cancelLogin(id) } } }
    }

    private func start() {
        task?.cancel()
        image = nil; message = "正在获取二维码…"
        task = Task {
            do {
                let q = try await HGAPI.startLogin()
                qr = q
                if let b64 = q.image.split(separator: ",").last, let data = Data(base64Encoded: String(b64)) { image = UIImage(data: data) }
                message = "等待另一台手机扫码…"
                let deadline = Date().addingTimeInterval(TimeInterval(max(30, q.expiresIn)))
                while !Task.isCancelled, Date() < deadline {
                    try await Task.sleep(for: .seconds(2))
                    let p = try await HGAPI.pollLogin(q.loginId)
                    if p.signedIn == true || p.status == "signed-in" { message = "登录成功"; done(); return }
                    switch p.status {
                    case "expired": message = "二维码已过期，点刷新"; return
                    case "cancelled": message = "已取消，点刷新重试"; return
                    default: break
                    }
                }
                if !Task.isCancelled { message = "二维码已过期，点刷新" }
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }
}


/// 一排横滑卡片（前 8 部）+ 右上角「全部 N」
struct HGShelfSection<Destination: View>: View {
    let title: String
    let empty: String
    let id: String
    let items: [(HGSeries, String?)]
    /// 给了就点卡片回调（如云端记录直接续播），不给就推详情页
    var tap: ((HGSeries) -> Void)? = nil
    @ViewBuilder let all: () -> Destination
    private static var limit: Int { 8 }

    var body: some View {
        Section {
            if items.isEmpty {
                Text(empty).foregroundStyle(HGTheme.textTertiary)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(items.prefix(Self.limit), id: \.0.id) { s, sub in
                            if let tap {
                                Button { tap(s) } label: { HGSeriesCard(series: s, subtitle: sub).frame(width: 96) }
                                    .buttonStyle(.plain)
                            } else {
                                NavigationLink(value: s) { HGSeriesCard(series: s, subtitle: sub).frame(width: 96) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                }
                .scrollIndicators(.hidden)
                .listRowInsets(EdgeInsets())
                .accessibilityIdentifier("hg.shelf.\(id)")
            }
        } header: {
            HStack {
                Text(title)
                Spacer()
                if !items.isEmpty {
                    NavigationLink { all() } label: {
                        HStack(spacing: 2) {
                            Text("全部 \(items.count)")
                            Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                        }
                        .font(.footnote)
                        .foregroundStyle(HGTheme.textSecondary)
                    }
                    .accessibilityIdentifier("hg.shelf.\(id).all")
                }
            }
            .textCase(nil)
        }
        .listRowBackground(Color.clear)
    }
}

/// 「全部」页：完整网格，长按删除 / 取消收藏
struct HGSeriesListScreen: View {
    enum Kind { case history, favorites }
    let title: String
    let kind: Kind
    /// 云端 + 本机合并后的「已看到第几集」（series_id → 集序号）
    var watched: [String: Int] = [:]
    @State private var library = HGLibrary.shared
    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 12, alignment: .top)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                switch kind {
                case .history:
                    ForEach(library.history, id: \.series.id) { p in
                        NavigationLink(value: p.series) { HGSeriesCard(series: p.series, subtitle: "看到第 \(p.episodeIndex + 1) 集") }
                            .buttonStyle(.plain)
                            .contextMenu { Button("删除记录", systemImage: "trash", role: .destructive) { library.removeHistory(p.series.id) } }
                    }
                case .favorites:
                    ForEach(library.favorites) { s in
                        NavigationLink(value: s) { HGSeriesCard(series: s, subtitle: { let parts = [(watched[s.id] ?? library.progress(for: s.id).map { $0.episodeIndex + 1 }).map { "看到第 \($0) 集" }, s.episode_count.map { "共 \($0) 集" }].compactMap { $0 }; return parts.isEmpty ? nil : parts.joined(separator: " · ") }()) }
                            .buttonStyle(.plain)
                            .contextMenu { Button("取消收藏", systemImage: "heart.slash", role: .destructive) { library.toggleFavorite(s) } }
                    }
                }
            }
            .padding(16)
        }
        .background(HGTheme.background)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 「我的」最底下：logo、名字、一句介绍、仓库链接
struct HGBrandFooter: View {
    @Environment(\.openURL) private var openURL
    var body: some View {
        VStack(spacing: 10) {
            Image("AppLogo").resizable().scaledToFit()
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .accessibilityHidden(true)
            Text("果多").font(.headline).foregroundStyle(HGTheme.textPrimary)
            Text("原生 SwiftUI 的红果短剧客户端，适配 iPhone Duo 折叠屏、iPad 与普通 iPhone。开源免费，非官方。")
                .font(.caption).foregroundStyle(HGTheme.textSecondary)
                .multilineTextAlignment(.center)
            Button { openURL(HGUpdateChecker.repoURL) } label: {
                Text("github.com/\(HGUpdateChecker.repo)").font(.caption.monospaced())
            }
            .tint(HGTheme.accent)
            .accessibilityIdentifier("hg.footer.repo")
            Text("片源来自红果 / 西饭 / 河马公开接口，接口变化时可能失效。仅供个人学习使用。")
                .font(.caption2).foregroundStyle(HGTheme.textTertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hg.footer")
    }
}


/// 红果 App 云端观看记录「全部」页：网格，点了从云端进度续播
struct HGCloudHistoryScreen: View {
    let rows: [HGCloudHistoryRow]
    let play: (HGCloudHistoryRow) -> Void
    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 12, alignment: .top)]
    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(rows) { r in
                    Button { play(r) } label: { HGSeriesCard(series: r.series, subtitle: "看到第 \(max(1, r.vid_index)) 集") }
                        .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
        .background(HGTheme.background)
        .navigationTitle("继续观看")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 登录后的收藏「全部」页（红果 App 收藏 + 本机收藏）；本机收藏可长按取消
struct HGSeriesGridScreen: View {
    let title: String
    let items: [HGSeries]
    @State private var library = HGLibrary.shared
    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 12, alignment: .top)]
    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(items) { s in
                    NavigationLink(value: s) { HGSeriesCard(series: s, subtitle: s.episode_count.map { "共 \($0) 集" }) }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if library.isFavorite(s.id) {
                                Button("取消本机收藏", systemImage: "heart.slash", role: .destructive) { library.toggleFavorite(s) }
                            }
                        }
                }
            }
            .padding(16)
        }
        .background(HGTheme.background)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension HGCloudHistoryRow {
    func with(cover: String) -> HGCloudHistoryRow {
        HGCloudHistoryRow(series_id: series_id, series_title: series_title, cover: cover, episode_id: episode_id,
                          vid_index: vid_index, currentTime: currentTime, total: total, updatedAt: updatedAt)
    }
}

/// 设置：苹果「设置」同款——分组列表、统一分组定色图标块（5 个系统色）、绿色开关。
/// 首页只留常用项和分类入口，细项在各自的二级页（下面的 HG*SettingsPage）。
struct HGMineSettings: View {
    let signedIn: Bool
    let onLogout: () -> Void
    @AppStorage(HGHomeStyle.key) private var homeStyle = HGHomeStyle.shelf.rawValue
    @AppStorage(HGAppearance.key) private var appearance = HGAppearance.dark.rawValue
    @AppStorage("hg.discover.topCard") private var showTopCard = true
    @State private var cacheBytes: Int64?
    @State private var feedback = FCFeedbackStore.shared
    @ObservedObject private var notices = ODNoticeStore.shared

    private var unread: Int { feedback.unreadCount + notices.unread }

    var body: some View {
        List {
            Section {
                HGSettingRow(icon: "circle.lefthalf.filled", tint: HGTheme.settingGray, title: "外观") {
                    Picker("外观", selection: $appearance) {
                        ForEach(HGAppearance.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("hg.settings.appearance")
                }
                HGSettingRow(icon: "rectangle.grid.1x2.fill", tint: HGTheme.settingGray, title: "首页主题") {
                    Picker("首页主题", selection: $homeStyle) {
                        Text("奈飞").tag(HGHomeStyle.netflix.rawValue)
                        Text("红果").tag(HGHomeStyle.classic.rawValue)
                        Text("专辑").tag(HGHomeStyle.shelf.rawValue)
                        Text("片塔").tag(HGHomeStyle.wall.rawValue)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 164)
                    .accessibilityIdentifier("hg.home.style")
                }
                if homeStyle == HGHomeStyle.classic.rawValue {
                    HGSettingRow(icon: "list.number", tint: HGTheme.settingGray, title: "推荐榜卡", subtitle: "真人剧 / 漫剧 / AI剧 顶部的前三名卡片") {
                        Toggle("推荐榜卡", isOn: $showTopCard).labelsHidden().tint(HGTheme.toggleOn)
                            .accessibilityIdentifier("hg.settings.topCard")
                    }
                }
            } header: { Text("外观") } footer: {
                Text(homeStyle == HGHomeStyle.classic.rawValue ? "红果：两列瀑布流、榜单按分区排，跟红果 App 一样。"
                     : homeStyle == HGHomeStyle.shelf.rawValue ? "专辑：一排影碟盒左右翻，点中间那盒播放；底部胶囊能静音、关自动播放、换分类和片源、看详情。"
                     : homeStyle == HGHomeStyle.wall.rawValue ? "片塔：往哪个方向都能滑，上下挑片，左右转分类；停下来自动预览，点封面播放；双指捏合放大缩小，底部胶囊能静音、关自动播放、换分类和片源、看详情。"
                     : "奈飞：大海报 + 一行一个榜单，横着滑。")
            }
            .listRowBackground(HGTheme.groupedRow)

            Section {
                NavigationLink { HGPlaybackSettingsPage() } label: {
                    HGSettingRow(icon: "play.rectangle.fill", tint: HGTheme.settingOrange, title: "播放与沉浸",
                                 subtitle: "清晰度、倍速、环境光、听书、进度圈") { EmptyView() }
                }
                .accessibilityIdentifier("hg.settings.group.playback")
                NavigationLink { HGDanmakuSettingsPage() } label: {
                    HGSettingRow(icon: "text.bubble.fill", tint: HGTheme.settingOrange, title: "弹幕",
                                 subtitle: "开关、行数、位置、发弹幕按钮") { EmptyView() }
                }
                .accessibilityIdentifier("hg.settings.group.danmaku")
                NavigationLink { HGMenuSettingsPage() } label: {
                    HGSettingRow(icon: "hand.draw.fill", tint: HGTheme.settingOrange, title: "菜单与手势",
                                 subtitle: "胶囊颜色和位置、双指滑动、手势说明") { EmptyView() }
                }
                .accessibilityIdentifier("hg.settings.group.menu")
            } header: { Text("播放") }
            .listRowBackground(HGTheme.groupedRow)

            Section {
                NavigationLink { DYStorageScreen() } label: {
                    HGSettingRow(icon: "externaldrive.fill", tint: HGTheme.settingGreen, title: "缓存管理", subtitle: "封面、播放缓存") {
                        if let cacheBytes {
                            Text(ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))
                                .font(.subheadline.monospacedDigit()).foregroundStyle(HGTheme.textSecondary)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .accessibilityIdentifier("hg.settings.cache")
            } header: { Text("存储") }
            .listRowBackground(HGTheme.groupedRow)

            Section {
                NavigationLink { HGTVSettingsPage() } label: {
                    HGSettingRow(icon: "tv.fill", tint: HGTheme.settingBlue, title: "电视与壁纸",
                                 subtitle: "遥控器、安装到电视、桌面、壁纸广场") { EmptyView() }
                }
                .accessibilityIdentifier("hg.settings.group.tv")
            } header: { Text("电视") }
            .listRowBackground(HGTheme.groupedRow)

            Section {
                NavigationLink { HGHelpSettingsPage() } label: {
                    HGSettingRow(icon: "exclamationmark.bubble.fill", tint: HGTheme.settingBlue, title: "反馈与通知",
                                 subtitle: "问题反馈、处理进度、新功能") {
                        if unread > 0 {
                            Text("\(unread)").font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(.white)
                                .frame(minWidth: 20, minHeight: 20).background(Color.red, in: Capsule())
                        }
                    }
                }
                .accessibilityIdentifier("hg.settings.group.help")
                NavigationLink { HGAboutScreen() } label: {
                    HGSettingRow(icon: "info.circle.fill", tint: HGTheme.settingGray, title: "关于果多") {
                        Text("v\(HGUpdateChecker.currentVersion)").font(.subheadline.monospacedDigit()).foregroundStyle(HGTheme.textSecondary)
                    }
                }
                .accessibilityIdentifier("hg.about.entry")
            } header: { Text("关于") }
            .listRowBackground(HGTheme.groupedRow)

            if signedIn {
                Section {
                    Button(role: .destructive, action: onLogout) {
                        Text("退出登录").frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("hg.mine.logout")
                }
                .listRowBackground(HGTheme.groupedRow)
            }
        }
        .modifier(HGSettingsPage(title: "设置", large: true))
        // 等页面弹出动画走完再扫，且用低优先级，别和滑动、动画抢 CPU / 磁盘
        .task(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            await loadCacheSize()
        }
    }

    /// 只算缓存（封面 + 播放缓存 + 半截下载），不含 App 本体
    private func loadCacheSize() async {
        guard let u = try? await DYStorageFiles.shared.scan(includeApp: false) else { return }
        cacheBytes = [.video, .images, .web].reduce(Int64(0)) { $0 + (u.categories[$1] ?? 0) }
    }
}

/// 设置首页和二级页的公共外观
private struct HGSettingsPage: ViewModifier {
    let title: String
    let large: Bool
    func body(content: Content) -> some View {
        content
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(HGTheme.groupedBackground)
            // 苹果设置同款：菜单当前值灰色，开关绿色
            .tint(HGTheme.textSecondary)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(large ? .large : .inline)
    }
}

/// 设置 → 播放与沉浸
private struct HGPlaybackSettingsPage: View {
    @Bindable private var library = HGLibrary.shared
    @AppStorage(HGQuality.key) private var qualityRaw = HGQuality.auto.rawValue
    @AppStorage("hg.fillWidth") private var fillWidth = true
    @AppStorage(DYVideoAmbient.key) private var ambientLevel = DYVideoAmbient.defaultLevel
    @AppStorage("hg.bgPlay.v2") private var bgPlay = false
    @AppStorage(HGNowPlaying.key) private var nowPlayingCard = true
    @AppStorage(HGWatchCare.key) private var watchCare = true
    @AppStorage(HGImmersive.autoKey) private var autoImmersive = true
    @AppStorage(HGCameraCutout.key) private var cameraRing = true
    @AppStorage(HGCameraCutout.innerStatusKey) private var innerStatus = false
    @AppStorage(HGRingTint.key) private var ringTintRaw = HGRingTint.fallback.rawValue

    var body: some View {
        List {
            Section {
                HGSettingRow(icon: "4k.tv.fill", tint: HGTheme.settingOrange, title: "默认清晰度", subtitle: "没有这一档时自动换最近的一档") {
                    Picker("默认清晰度", selection: $qualityRaw) {
                        ForEach(HGQuality.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("hg.settings.quality")
                }
                HGSettingRow(icon: "speedometer", tint: HGTheme.settingOrange, title: "默认倍速", subtitle: "在播放页换了倍速，这里也跟着变") {
                    Picker("默认倍速", selection: $library.rate) {
                        ForEach(HGLibrary.rates, id: \.self) { Text(String(format: "%g×", $0)).tag($0) }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("hg.settings.rate")
                }
                HGSettingRow(icon: "arrow.up.left.and.arrow.down.right", tint: HGTheme.settingOrange, title: "铺满全屏", subtitle: "竖版剧放大到屏幕宽度，关了是完整画面") {
                    Toggle("铺满全屏", isOn: $fillWidth).labelsHidden().tint(HGTheme.toggleOn)
                        .accessibilityIdentifier("hg.settings.fill")
                }
                HGSettingRow(icon: "sun.max.fill", tint: HGTheme.settingOrange, title: "环境光") {
                    Picker("环境光", selection: $ambientLevel) {
                        ForEach(DYVideoAmbient.levels, id: \.self) { Text(DYVideoAmbient.title($0)).tag($0) }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("hg.settings.ambient")
                }
                HGSettingRow(icon: "headphones", tint: HGTheme.settingOrange, title: "听书模式", subtitle: "退出 App 后继续播放声音") {
                    Toggle("听书模式", isOn: $bgPlay).labelsHidden().tint(HGTheme.toggleOn)
                }
                HGSettingRow(icon: "bell.badge.fill", tint: HGTheme.settingOrange, title: "锁屏播放卡片",
                             subtitle: "关闭后灵动岛、锁屏、通知中心不再显示正在播放，耳机按键也不控制播放") {
                    Toggle("锁屏播放卡片", isOn: $nowPlayingCard).labelsHidden().tint(HGTheme.toggleOn)
                        .accessibilityIdentifier("hg.settings.nowPlayingCard")
                }
                HGSettingRow(icon: "hourglass", tint: HGTheme.settingOrange, title: "久看提醒", subtitle: "连续观看每满 1 小时提示一次，不打断播放") {
                    Toggle("久看提醒", isOn: $watchCare).labelsHidden().tint(HGTheme.toggleOn)
                        .accessibilityIdentifier("hg.settings.watchCare")
                }
            } header: { Text("播放") }
            .listRowBackground(HGTheme.groupedRow)

            Section {
                HGSettingRow(icon: "arrow.up.left.and.arrow.down.right", tint: HGTheme.settingOrange, title: "自动沉浸式",
                             subtitle: "播放 5 秒自动隐藏菜单，暂停时显示") {
                    Toggle("自动沉浸式", isOn: $autoImmersive).labelsHidden().tint(HGTheme.toggleOn)
                        .accessibilityIdentifier("hg.settings.autoImmersive")
                }
                .onChange(of: autoImmersive) { _, _ in HGImmersive.shared.override = nil }
                HGSettingRow(icon: "circle.dashed", tint: HGTheme.settingOrange, title: "灵动岛进度圈",
                             subtitle: "沉浸式播放时，进度绕着灵动岛 / 前摄画一圈") {
                    Toggle("灵动岛进度圈", isOn: $cameraRing).labelsHidden().tint(HGTheme.toggleOn)
                        .accessibilityIdentifier("hg.settings.cameraRing")
                }
                if DYDuoMetrics.isDuoHardware {
                    HGSettingRow(icon: "clock.fill", tint: HGTheme.settingOrange, title: "内屏显示时间信号",
                                 subtitle: "展开内屏沉浸式播放时保留时间和信号，进度绕着它画一圈") {
                        Toggle("内屏显示时间信号", isOn: $innerStatus).labelsHidden().tint(HGTheme.toggleOn)
                            .accessibilityIdentifier("hg.settings.innerStatus")
                    }
                }
                if cameraRing || HGPadClock.supported || (innerStatus && DYDuoMetrics.isDuoHardware) {
                    NavigationLink { HGRingTintScreen() } label: {
                        HGSettingRow(icon: "paintpalette.fill", tint: HGTheme.settingOrange, title: "进度圈颜色") {
                            Text(HGRingTint.of(ringTintRaw).title).foregroundStyle(HGTheme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("hg.settings.ringTint")
                }
            } header: { Text("沉浸式") }
            .listRowBackground(HGTheme.groupedRow)
        }
        .modifier(HGSettingsPage(title: "播放与沉浸", large: false))
    }
}

/// 设置 → 弹幕
private struct HGDanmakuSettingsPage: View {
    @AppStorage("hg.danmaku.on") private var danmakuOn = true
    @AppStorage(HGDanmakuEntry.key) private var danmakuEntryOn = HGDanmakuEntry.defaultOn
    @AppStorage(DYDanmakuPolicy.styleKey) private var danmakuStyleRaw = DYDanmakuPolicy.Style.top.rawValue
    @AppStorage(DYDanmakuPolicy.topLinesKey) private var danmakuTopLines = DYDanmakuPolicy.Style.top.defaultLines
    @AppStorage(DYDanmakuPolicy.bubbleLinesKey) private var danmakuBubbleLines = DYDanmakuPolicy.Style.bubble.defaultLines
    private var danmakuStyle: DYDanmakuPolicy.Style { .init(rawValue: danmakuStyleRaw) ?? .top }
    /// 行数跟着当前样式走：读写的都是这个样式自己那一份
    private var danmakuLines: Int { danmakuStyle == .top ? danmakuTopLines : danmakuBubbleLines }
    private func setDanmakuLines(_ v: Int) { if danmakuStyle == .top { danmakuTopLines = v } else { danmakuBubbleLines = v } }

    var body: some View {
        List {
            Section {
                HGSettingRow(icon: "text.bubble.fill", tint: HGTheme.settingOrange, title: "弹幕") {
                    Toggle("弹幕", isOn: $danmakuOn).labelsHidden().tint(HGTheme.toggleOn)
                }
                HGSettingRow(icon: "rectangle.portrait.bottomleft.inset.filled", tint: HGTheme.settingOrange, title: "显示位置") {
                    Picker("显示位置", selection: $danmakuStyleRaw) {
                        ForEach(DYDanmakuPolicy.Style.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented).frame(width: 176)
                    .disabled(!danmakuOn)
                    .accessibilityIdentifier("hg.settings.danmakuPlacement")
                }
                HGSettingRow(icon: "list.number", tint: HGTheme.settingOrange, title: "显示行数") {
                    Picker("显示行数", selection: Binding(get: { danmakuLines }, set: { setDanmakuLines($0) })) {
                        ForEach(danmakuStyle.lineOptions, id: \.value) { Text($0.title).tag($0.value) }
                    }
                    .labelsHidden()
                    .disabled(!danmakuOn)
                    .accessibilityIdentifier("hg.settings.danmakuLines")
                }
            } footer: {
                Text(danmakuStyle.note + (danmakuStyle == .bubble ? "行数选「自动」就按屏幕高度算能放几行。" : "") + "行数两种位置各记各的，切过去就换成那一种上次选的行数。")
            }
            .listRowBackground(HGTheme.groupedRow)

            Section {
                HGSettingRow(icon: "character.bubble", tint: HGTheme.settingOrange, title: "「弹」按钮",
                             subtitle: "在剧名上方显示发弹幕按钮") {
                    Toggle("「弹」按钮", isOn: $danmakuEntryOn).labelsHidden().tint(HGTheme.toggleOn)
                        .accessibilityIdentifier("hg.settings.danmakuEntry")
                }
            }
            .listRowBackground(HGTheme.groupedRow)
        }
        .modifier(HGSettingsPage(title: "弹幕", large: false))
    }
}

/// 设置 → 菜单与手势
private struct HGMenuSettingsPage: View {
    @AppStorage(DYNavTint.key) private var navTintRaw = DYNavTint.black.rawValue
    @AppStorage(HGNavMetrics.leftKey) private var capsuleLeft = false
    @AppStorage(HGNavPlacement.insetKey) private var navExtraInset = 0.0
    @AppStorage(HGTwoFingerChoice.upKey) private var twoUp = HGTwoFingerChoice.upDefault.rawValue
    @AppStorage(HGTwoFingerChoice.downKey) private var twoDown = HGTwoFingerChoice.downDefault.rawValue
    @State private var gestureGuide = false

    var body: some View {
        List {
            Section {
                NavigationLink { DYNavTintScreen() } label: {
                    HGSettingRow(icon: "paintpalette.fill", tint: HGTheme.settingOrange, title: "菜单胶囊颜色") {
                        Text((DYNavTint(rawValue: navTintRaw) ?? .black).title).foregroundStyle(HGTheme.textSecondary)
                    }
                }
                .accessibilityIdentifier("hg.settings.navTint")
                HGSettingRow(icon: "sidebar.squares.right", tint: HGTheme.settingOrange, title: "菜单栏位置") {
                    Picker("菜单栏位置", selection: $capsuleLeft) {
                        Text("右下").tag(false)
                        Text("左下").tag(true)
                    }
                    .pickerStyle(.segmented).frame(width: 120)
                    .accessibilityIdentifier("hg.settings.capsuleSide")
                }
                // 展开 / 直板机竖屏时右侧状态胶囊会压住下胶囊：往里收一点
                HGSettingRow(icon: "arrow.left.to.line", tint: HGTheme.settingOrange, title: "下胶囊离边") {
                    HStack(spacing: 8) {
                        Slider(value: $navExtraInset, in: 0...60, step: 2).frame(width: 120)
                        Text("\(Int(navExtraInset))").monospacedDigit().foregroundStyle(HGTheme.textSecondary).frame(width: 26, alignment: .trailing)
                    }
                    .accessibilityIdentifier("hg.settings.navInset")
                }
            } header: { Text("菜单胶囊") } footer: {
                Text("菜单是一根竖胶囊，按住上下滑有放大镜，松手就点；点「…」弹出更多。")
            }
            .listRowBackground(HGTheme.groupedRow)

            Section {
                HGSettingRow(icon: "hand.draw.fill", tint: HGTheme.settingOrange, title: "双指上滑") {
                    Picker("双指上滑", selection: $twoUp) {
                        ForEach(HGTwoFingerChoice.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .labelsHidden().fixedSize()
                    .accessibilityIdentifier("hg.settings.twoUp")
                }
                HGSettingRow(icon: "hand.draw", tint: HGTheme.settingOrange, title: "双指下滑") {
                    Picker("双指下滑", selection: $twoDown) {
                        ForEach(HGTwoFingerChoice.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .labelsHidden().fixedSize()
                    .accessibilityIdentifier("hg.settings.twoDown")
                }
                Button { gestureGuide = true } label: {
                    HGSettingRow(icon: "questionmark.circle", tint: HGTheme.settingOrange, title: "手势说明") {
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(HGTheme.textSecondary)
                    }
                    .contentShape(Rectangle())   // 整行可点，不只是文字和箭头
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hg.settings.gestureGuide")
            } header: { Text("手势") } footer: {
                Text("上下滑切集，左右滑快进快退，长按 2 倍速，双击点赞，双指捏合切铺满，双指左滑详情、右滑返回。")
            }
            .listRowBackground(HGTheme.groupedRow)
        }
        .modifier(HGSettingsPage(title: "菜单与手势", large: false))
        .overlay {
            if gestureGuide {
                HGGestureGuideCard(items: HGGestureGuide.items(up: HGTwoFingerChoice(rawValue: twoUp) ?? .more,
                                                               down: HGTwoFingerChoice(rawValue: twoDown) ?? .immersive),
                                   onDone: { withAnimation(.easeOut(duration: 0.2)) { gestureGuide = false } })
                    .transition(.opacity)
            }
        }
    }
}

/// 设置 → 电视与壁纸
private struct HGTVSettingsPage: View {
    var body: some View { DTVSettingsList().modifier(HGSettingsPage(title: "电视与壁纸", large: false)) }
}

/// 设置 → 反馈与通知
private struct HGHelpSettingsPage: View {
    @State private var feedback = FCFeedbackStore.shared
    @ObservedObject private var notices = ODNoticeStore.shared

    var body: some View {
        List {
            Section {
                NavigationLink { FCFeedbackScreen() } label: {
                    HGSettingRow(icon: "exclamationmark.bubble.fill", tint: HGTheme.settingBlue, title: "问题反馈", subtitle: "遇到 Bug 或有建议，告诉我们") { EmptyView() }
                }
                .accessibilityIdentifier("hg.settings.feedback")
                NavigationLink { FCMyFeedbackScreen() } label: {
                    HGSettingRow(icon: "tray.full.fill", tint: HGTheme.settingBlue, title: "我的反馈",
                                 subtitle: feedback.unreadCount > 0 ? "有 \(feedback.unreadCount) 条新进度" : nil) {
                        if feedback.unreadCount > 0 {
                            Text("\(feedback.unreadCount)").font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(HGTheme.textPrimary)
                                .frame(minWidth: 20, minHeight: 20).background(HGTheme.accent, in: Capsule())
                        } else if feedback.records.count > 0 {
                            Text("\(feedback.records.count)").font(.subheadline.monospacedDigit()).foregroundStyle(HGTheme.textSecondary)
                        }
                    }
                }
                .accessibilityIdentifier("hg.settings.myFeedback")
                NavigationLink {
                    ODNoticesScreen(accent: HGTheme.accent, rowBackground: HGTheme.groupedRow,
                                    titleColor: HGTheme.textPrimary, subtitleColor: HGTheme.textSecondary)
                        .scrollContentBackground(.hidden)
                        .background(HGTheme.groupedBackground)
                } label: {
                    HGSettingRow(icon: "bell.badge.fill", tint: HGTheme.settingBlue, title: "通知",
                                 subtitle: notices.unread > 0 ? "有 \(notices.unread) 条新通知" : "新功能、使用教程") {
                        if notices.unread > 0 {
                            Text("\(notices.unread)").font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(.white)
                                .frame(minWidth: 20, minHeight: 20).background(Color.red, in: Capsule())
                        }
                    }
                }
                .accessibilityIdentifier("hg.settings.notices")
            }
            .listRowBackground(HGTheme.groupedRow)
        }
        .modifier(HGSettingsPage(title: "反馈与通知", large: false))
    }
}

