import SwiftUI

/// 剧详情入口。选季在本页内原地切换，不再往导航栈里压新的详情：
/// 栈里同时有「条件式」和「按值」两种去向时，每压一层前面的详情会被整个重建、重复请求，选季没反应还越点越卡
struct HGDetailView: View {
    /// 选季列表（专辑首页盒子下面也用）
    static func seasons(_ sid: String) async -> [HGSeason] { await HGDetailBody.fetchSeasons(sid) }
    let series: HGSeries
    /// 从播放页打开时：点播放交回播放页自己切集，不再开一个新播放页
    var onPlay: ((HGPlayerRequest) -> Void)? = nil
    /// 推荐页进来的：双指左滑回推荐页那部剧接着放
    var fromFeed = false
    /// 从这位作者的主页点进来的：再点作者直接退回去，不重复叠一层
    var fromAuthor: String? = nil
    @State private var switched: HGSeries?
    @State private var seasonSeed: [HGSeason] = []

    var body: some View {
        let shown = switched ?? series
        // 从播放页进来的：换季后点播放仍交回播放页（它会换成新一季的会话）；
        // 再往根上塞一个播放请求，会在已经弹着的播放页上叠第二个全屏页，点了没播放还闪回详情
        HGDetailBody(series: shown, onPlay: onPlay, fromFeed: switched == nil && fromFeed,
                     fromAuthor: fromAuthor, seasonSeed: seasonSeed) { next, list in
            seasonSeed = list
            switched = next
        }
        .id(shown.series_id)
    }
}

private struct HGDetailBody: View {
    let series: HGSeries
    var onPlay: ((HGPlayerRequest) -> Void)? = nil
    var fromFeed = false
    var fromAuthor: String? = nil
    var seasonSeed: [HGSeason] = []
    var onSwitchSeason: (HGSeries, [HGSeason]) -> Void
    @State private var detail: HGDetail?
    @State private var error: String?
    @State private var playing: HGPlayerRequest?
    @State private var library = HGLibrary.shared
    @State private var offline = HGOffline.shared
    @State private var showDownload = false
    @State private var info: HGSeriesInfo?
    @State private var seasons: [HGSeason] = []
    @State private var reviews: [HGSeriesReview] = []
    @State private var reviewTotal = 0
    @State private var author: HGAuthor?
    @State private var cast: [HGCastMember] = []
    @State private var openAuthor: HGAuthor?
    @Environment(\.dismiss) private var dismiss

    private let grid = [GridItem(.adaptive(minimum: 56), spacing: 8)]

    private var resolvedSeries: HGSeries {
        var s = series
        if let d = detail {
            if (s.cover ?? "").isEmpty { s.cover = d.cover }
            if (s.description ?? "").isEmpty { s.description = d.description }
            s.episode_count = d.episodes.count
        }
        return s
    }

    var body: some View {
        GeometryReader { geo in
            if let crease = HGTabletop.crease(geo) {
                HGDetailTabletop(series: resolvedSeries, detail: detail, crease: crease,
                                 current: library.progress(for: series.id)?.episodeIndex,
                                 resumeTitle: continueTitle, backToVideo: onPlay != nil || fromFeed) { start(at: $0, resume: $1) }
            } else {
                regular
            }
        }
        .background(HGTheme.background)
        // 从视频进来的详情（播放页 / 推荐页）：双指左滑或右滑 = 回视频接着放。半折叠和展开都管
        .overlay { if onPlay != nil || fromFeed { HGTwoFingerSwipeCatcher { dismiss() }.allowsHitTesting(false) } }
        .navigationBarTitleDisplayMode(.inline)
        // 发现页把导航栏藏了（官方剧场排版），详情要显示回来，不然没有返回键
        .toolbarVisibility(.visible, for: .navigationBar)
        .task { HGTrace.log("ui 打开详情 \(series.series_title)"); if detail == nil { await load() } }
        .task { if !seasonSeed.isEmpty { seasons = seasonSeed }; await loadExtras() }

        .task { await loadAuthor() }
        .navigationDestination(item: $openAuthor) { HGAuthorScreen(author: $0, onPlay: onPlay) }
        .hgPresentsPlayer($playing)
        .sheet(isPresented: $showDownload) {
            if let d = detail {
                HGOfflinePicker(series: resolvedSeries, detail: d, watched: library.progress(for: series.id)?.episodeIndex)
                    .presentationDetents([.medium, .large])
            }
        }
    }

    private var downloadTitle: String {
        guard let e = offline.entry(series.id) else { return "下载" }
        if e.pendingCount > 0 { return "下载中 \(e.doneCount)/\(e.items.count)" }
        return "已下载 \(e.doneCount) 集"
    }

    private var regular: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 14) {
                    HGCover(url: offline.entry(series.id) != nil ? offline.coverURL(resolvedSeries) : resolvedSeries.coverURL).frame(width: 112)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(series.series_title).font(.title3.weight(.semibold)).foregroundStyle(HGTheme.textPrimary)
                        if let n = detail?.episodes.count ?? series.episode_count, n > 0 {
                            Text("全 \(n) 集").font(.footnote).foregroundStyle(HGTheme.textSecondary)
                        }
                        Spacer(minLength: 0)
                        HStack(spacing: 10) {
                            Button { start(at: library.progress(for: series.id)?.episodeIndex ?? 0, resume: true) } label: {
                                Label(continueTitle, systemImage: "play.fill").font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 16).padding(.vertical, 9)
                                    .background(HGTheme.accent, in: Capsule()).foregroundStyle(.white)
                            }
                            .disabled(detail == nil)
                            .accessibilityIdentifier("hg.detail.play")
                            Button { library.toggleFavorite(resolvedSeries) } label: {
                                Image(systemName: library.isFavorite(series.id) ? "heart.fill" : "heart")
                                    .font(.title3).foregroundStyle(library.isFavorite(series.id) ? HGTheme.accent : HGTheme.textSecondary)
                            }
                            // 离线下载：全集 / 没看的 / 自选，坐飞机没网也能看
                            Button { showDownload = true } label: {
                                Image(systemName: offline.entry(series.id).map { $0.pendingCount > 0 ? "arrow.down.circle.dotted" : "arrow.down.circle.fill" } ?? "arrow.down.circle")
                                    .font(.title3).foregroundStyle(offline.entry(series.id) != nil ? HGTheme.accent : HGTheme.textSecondary)
                            }
                            .disabled(detail == nil)
                            .accessibilityLabel(downloadTitle)
                            .accessibilityIdentifier("hg.detail.download")
                        }
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                }
                .fixedSize(horizontal: false, vertical: true)

                if let author {
                    HStack(spacing: 8) {
                        authorRow(author)
                        HGFollowButton(id: author.id, name: author.name) { Task { await loadPeople() } }
                    }
                }
                infoBlock
                if !cast.isEmpty { castRow }
                if seasons.count > 1 { seasonBar }

                if let text = resolvedSeries.description, !text.isEmpty {
                    Text(text).font(.footnote).foregroundStyle(HGTheme.textSecondary).lineSpacing(3)
                }

                if !reviews.isEmpty { reviewBlock }

                if let error { HGErrorView(message: error) { Task { await load() } } }

                if let d = detail {
                    HStack {
                        Text("选集").font(.headline).foregroundStyle(HGTheme.textPrimary)
                        Spacer()
                    }
                    let current = library.progress(for: series.id)?.episodeIndex
                    let watched = library.watchedEpisodes(series.id)
                    LazyVGrid(columns: grid, spacing: 8) {
                        ForEach(Array(d.episodes.enumerated()), id: \.element.id) { i, ep in
                            Button {
                                start(at: i, resume: i == current)
                            } label: {
                                let on = i == current, seen = watched.contains(i)
                                Text("\(ep.number)").font(.subheadline.monospacedDigit())
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .background(on ? HGTheme.accent.opacity(0.18) : seen ? HGTheme.watchedFill : HGTheme.surface,
                                                in: RoundedRectangle(cornerRadius: HGTheme.radiusSmall, style: .continuous))
                                    .foregroundStyle(on ? HGTheme.accent : ep.locked == true ? HGTheme.textTertiary : seen ? HGTheme.watchedText : HGTheme.textPrimary)
                                    .overlay(alignment: .topTrailing) { badge(ep) }
                            }
                            .accessibilityIdentifier("hg.episode.\(ep.number)")
                        }
                    }
                } else if error == nil {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding()
        }
    }

    // MARK: 补充信息 / 选季 / 剧评

    private static func count(_ n: Int) -> String {
        n >= 100_000_000 ? String(format: "%.1f亿", Double(n) / 1e8) : n >= 10_000 ? "\(n / 10_000)万" : "\(n)"
    }

    @ViewBuilder private var infoBlock: some View {
        if let info {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    if let h = info.heat, h > 0 { stat("flame.fill", Self.count(h) + "热度") }
                    if let p = info.plays, p > 0 { stat("play.fill", Self.count(p) + "播放") }
                    if let f = info.followers, f > 0 { stat("heart.fill", Self.count(f) + "在追") }
                    if let b = info.badge {
                        Text(b).font(.caption2.weight(.bold)).foregroundStyle(HGTheme.textPrimary)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(HGTheme.accent, in: Capsule())
                    }
                }
                if let tags = info.tags, !tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(tags, id: \.self) { t in
                                Text(t).font(.caption).foregroundStyle(HGTheme.textSecondary)
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(HGTheme.surface, in: RoundedRectangle(cornerRadius: HGTheme.radiusSmall, style: .continuous))
                            }
                        }
                    }
                }
                if let a = info.actors, !a.isEmpty {
                    Text("演员：\(a)").font(.caption).foregroundStyle(HGTheme.textTertiary).lineLimit(1)
                }
            }
            .accessibilityIdentifier("hg.detail.info")
        }
    }

    private func authorRow(_ a: HGAuthor) -> some View {
        Button { if fromAuthor == a.id { dismiss() } else { openAuthor = a } } label: {
            HStack(spacing: 8) {
                HGCachedImage(url: a.avatar.flatMap(URL.init(string:))) { Circle().fill(HGTheme.surfaceHigh) }
                    .frame(width: 26, height: 26).clipShape(Circle())
                Text(a.name).font(.footnote.weight(.medium)).foregroundStyle(HGTheme.textPrimary).lineLimit(1)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(HGTheme.textTertiary)
            }
            .padding(.leading, 5).padding(.trailing, 12).padding(.vertical, 5)
            .background(HGTheme.surface, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("作者主页，\(a.name)")
        .accessibilityIdentifier("hg.detail.author")
    }

    /// 演职员横排：头像、名字、饰演的角色；点演员进个人主页
    private var castRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(cast.contains { $0.comic } ? "角色" : "演职员") \(cast.count)").font(.headline).foregroundStyle(HGTheme.textPrimary)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(cast) { p in
                        Button { openPerson(p) } label: {
                            VStack(spacing: 4) {
                                HGCachedImage(url: URL(string: p.avatar)) { Circle().fill(HGTheme.surfaceHigh) }
                                    .frame(width: 60, height: 60).clipShape(Circle()).padding(.bottom, 10)
                                Text(p.name).font(.caption.weight(.medium)).foregroundStyle(HGTheme.textPrimary).lineLimit(1)
                                Text(p.role).font(.caption2).foregroundStyle(HGTheme.textTertiary).lineLimit(1)
                            }
                            .frame(width: 76).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .overlay(alignment: .top) {
                            HGFollowButton(id: p.id, name: p.name, size: .small) { Task { await loadPeople() } }.padding(.top, 47)
                        }
                        .accessibilityLabel("\(p.name)，\(p.role)")
                        .accessibilityIdentifier("hg.detail.cast")
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func openPerson(_ p: HGCastMember) {
        if fromAuthor == p.id { dismiss() } else { openAuthor = HGAuthor(id: p.id, name: p.name, avatar: p.avatar) }
    }

    private func loadAuthor() async {
        guard series.source == .hongguo, author == nil, cast.isEmpty else { return }
        await loadPeople()
    }

    private func loadPeople() async {
        do {
            let people = try await HGAPI.seriesPeople(series.series_id)
            author = people.author; cast = people.cast
            let store = HGFollowStore.shared
            var all = people.cast.map { (id: $0.id, listed: $0.followed) }
            if let a = people.author { all.insert((id: a.id, listed: a.followed), at: 0) }
            // 列表说「已关注」可以先信，说「没关注」不能盖掉已知状态，等资料接口核对
            for p in all where p.listed == true { store.set(p.id, true) }
            if people.signedIn == true { await store.verify(all) }
        }
        catch { HGTrace.log("detail 作者：\(error.localizedDescription)") }
    }

    private func stat(_ icon: String, _ text: String) -> some View {
        Label(text, systemImage: icon).font(.caption.weight(.medium)).foregroundStyle(HGTheme.textSecondary).labelStyle(.titleAndIcon)
    }

    private var seasonBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("选季").font(.headline).foregroundStyle(HGTheme.textPrimary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(seasons) { s in
                        let on = s.series_id == series.series_id
                        // 已公布但还没有分集的季：点进去是空列表，只标「待上线」不让点
                        if s.episode_count == 0 && !on {
                            Text("第\(s.season)季 待上线").font(.subheadline)
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(HGTheme.surface, in: Capsule())
                                .foregroundStyle(HGTheme.textTertiary)
                                .accessibilityIdentifier("hg.season.\(s.season)")
                        } else {
                            Button { onSwitchSeason(s.series, seasons) } label: {
                                Text("第\(s.season)季").font(.subheadline.weight(on ? .semibold : .regular))
                                    .padding(.horizontal, 14).padding(.vertical, 7)
                                    .background(on ? HGTheme.accent : HGTheme.surface, in: Capsule())
                                    .foregroundStyle(on ? HGTheme.textPrimary : HGTheme.textSecondary)
                            }
                            .buttonStyle(.plain)
                            .disabled(on)
                            .accessibilityIdentifier("hg.season.\(s.season)")
                        }
                    }
                }
            }
        }
    }

    private var reviewBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink(value: HGReviewsRoute(seriesID: series.series_id, title: series.series_title)) {
                HStack {
                    Text("剧评").font(.headline).foregroundStyle(HGTheme.textPrimary)
                    Text("\(reviewTotal)").font(.subheadline).foregroundStyle(HGTheme.textTertiary)
                    Spacer()
                    Text("全部").font(.subheadline).foregroundStyle(HGTheme.textSecondary)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(HGTheme.textTertiary)
                }
                // 整行可点（中间 Spacer 默认点不中）
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hg.detail.reviews")
            ForEach(reviews.prefix(2)) { r in HGSeriesReviewRow(review: r, lines: 3) }
        }
    }

    private func loadExtras() async {
        guard series.source == .hongguo else { return }
        async let i = try? HGAPI.seriesInfo(series.series_id)
        async let r = try? HGAPI.reviews(series.series_id, offset: 0)
        async let s = seasons.isEmpty ? Self.fetchSeasons(series.series_id) : []
        info = await i
        if let r = await r { reviews = r.items; reviewTotal = r.total }
        let list = await s
        if seasons.isEmpty, list.count > 1 { seasons = list }
    }

    /// 选季不再依赖上面的补充信息：补充信息（JS 详情接口）偶尔连续失败，以前它一失败选季就整栏不出。
    /// 先用原生核心查（跟电视版、安卓版同一套），没结果再用 JS 自己按剧集查系列，隔 2 秒重试共 3 次。
    static func fetchSeasons(_ sid: String) async -> [HGSeason] {
        do {
            let list: [HGSeason] = try await withCheckedThrowingContinuation { cont in
                let once = HGOnce()
                Task { do { let l = try await LVCore.shared.seasons(sid); if once.take() { cont.resume(returning: l) } }
                       catch { if once.take() { cont.resume(throwing: error) } } }
                Task { try? await Task.sleep(for: .seconds(8)); if once.take() { cont.resume(throwing: HGError.message("超时")) } }
            }
            let sorted = list.sorted { $0.season < $1.season }
            if sorted.count > 1 { return sorted }
        } catch { HGTrace.log("detail 选季：原生核心失败 \(error.localizedDescription)") }
        for n in 0..<3 {
            if Task.isCancelled { break }
            if n > 0 { try? await Task.sleep(for: .seconds(2)) }
            if let r = try? await HGAPI.seasons(sid, album: nil) { return r.results }
        }
        HGTrace.log("detail 选季：JS 查季失败 sid=\(sid.suffix(6))")
        return []
    }

    @ViewBuilder private func badge(_ ep: HGEpisode) -> some View {
        if ep.locked == true {
            Image(systemName: "lock.fill").font(.system(size: 8)).padding(4).foregroundStyle(HGTheme.textTertiary)
        } else if let st = offline.state(ep.vid) {
            switch st {
            case .done: Image(systemName: "arrow.down.circle.fill").font(.system(size: 9)).padding(3).foregroundStyle(HGTheme.textSecondary)
            case .downloading, .queued: Image(systemName: "arrow.down.circle").font(.system(size: 9)).padding(3).foregroundStyle(HGTheme.textTertiary)
            case .failed: Image(systemName: "exclamationmark.circle").font(.system(size: 9)).padding(3).foregroundStyle(HGTheme.accent)
            }
        }
    }

    private var continueTitle: String {
        if let p = library.progress(for: series.id) { return "续播第 \(p.episodeIndex + 1) 集" }
        return "播放"
    }

    private func start(at index: Int, resume: Bool) {
        guard let d = detail else { return }
        let pos = resume ? (library.progress(for: series.id)?.position ?? 0) : 0
        let r = HGPlayerRequest(series: resolvedSeries, episodes: d.episodes, index: index, startAt: pos)
        if let onPlay { onPlay(r) } else { playing = r }
    }

    private func load() async {
        error = nil
        do { detail = try await HGAPI.detail(series.series_id) }
        catch where offline.detail(series.id) != nil { detail = offline.detail(series.id); return }   // 没网：用下载时存的集列表
        catch { self.error = error.localizedDescription }
    }
}

/// 一条剧评
struct HGSeriesReviewRow: View {
    let review: HGSeriesReview
    var lines: Int? = nil
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            HGCachedImage(url: review.avatar.flatMap(URL.init(string:))) { Circle().fill(HGTheme.surfaceHigh) }
            .frame(width: 30, height: 30).clipShape(Circle())
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(review.author).font(.caption.weight(.medium)).foregroundStyle(HGTheme.textSecondary)
                    if let s = review.score, s > 0 {
                        Text(String(format: "%.0f分", Double(s))).font(.caption2.weight(.semibold)).foregroundStyle(HGTheme.accent)
                    }
                    Spacer()
                    if let l = review.likes, l > 0 {
                        Label("\(l)", systemImage: "hand.thumbsup").font(.caption2).foregroundStyle(HGTheme.textTertiary)
                    }
                }
                Text(review.content).font(.subheadline).foregroundStyle(HGTheme.textPrimary).lineLimit(lines)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// 全部剧评
struct HGReviewsScreen: View {
    let seriesID: String
    let title: String
    @State private var items: [HGSeriesReview] = []
    @State private var total = 0
    @State private var next = 0
    @State private var hasMore = true
    @State private var loading = false
    @State private var error: String?
    var body: some View {
        List {
            if let error, items.isEmpty { Text(error).foregroundStyle(HGTheme.textSecondary).listRowBackground(HGTheme.background) }
            ForEach(items) { r in
                HGSeriesReviewRow(review: r).listRowBackground(HGTheme.background)
                    .onAppear { if r.id == items.last?.id { Task { await load() } } }
            }
            if loading { ProgressView().frame(maxWidth: .infinity).listRowBackground(HGTheme.background) }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(HGTheme.background)
        .toolbarVisibility(.visible, for: .navigationBar)
        .accessibilityIdentifier("hg.reviews.list")
        .navigationTitle(total > 0 ? "剧评 \(total)" : "剧评").navigationBarTitleDisplayMode(.inline)
        .task { if items.isEmpty { await load() } }
    }
    private func load() async {
        guard !loading, hasMore else { return }
        loading = true; defer { loading = false }
        do {
            let r = try await HGAPI.reviews(seriesID, offset: next)
            let seen = Set(items.map(\.id))
            items += r.items.filter { !seen.contains($0.id) }
            total = r.total; next = r.next; hasMore = r.hasMore
        } catch { self.error = error.localizedDescription; hasMore = false }
    }
}

/// 剧评页路由（跟剧集详情一样走根导航栈的 value 导航）
struct HGReviewsRoute: Hashable { let seriesID: String; let title: String }
