import AVFoundation
import CoreText
import SwiftUI
import UIKit

// 专辑架首页（照音多听歌模式的 CD 架）：
// 黑玻璃台面 + 一排竖长方形「影碟盒」，中间那盒正对、两侧斜着露书脊，台面上有倒影；
// 左右滑翻盒子，点中间那盒播放（继续观看按断点续播），点两侧的盒子把它挪到中间。
// 底部一颗玻璃胶囊 = 当前分类，点开切换（继续观看 / 我的追剧 / 今日热播 …）。
// 右侧主菜单仍是系统标签栏（Duo 上是竖向玻璃胶囊），不动。

/// 架子上的一盒
struct HGShelfItem: Identifiable, Equatable {
    let series: HGSeries
    /// 盒子下面第二行：继续观看「第3集 / 共80集」，榜单用热度 / 题材
    let subtitle: String
    /// 继续观看那一行的断点（有就按它续播）
    var resume: HGCloudHistoryRow? = nil
    /// 来自「我的片源」（NAS / 影视接口）：不走短剧那一套取详情和播放
    var external: HGShelfExternal? = nil
    var id: String { series.id }
}

/// 一个分类（底部胶囊里切换）
struct HGShelfCategory: Identifiable, Hashable {
    enum Kind: Hashable { case continueWatching, favorites, offline, rank(zone: String, board: String), nas(library: String, genre: String), vod(site: String, type: String) }
    let id: String
    let title: String
    let icon: String
    let kind: Kind
    /// 来自「我的片源」
    var isSource: Bool { switch kind { case .nas, .vod: true; default: false } }

    /// 离线播放模式下首页只有这一架
    static let offline = HGShelfCategory(id: "offline", title: "离线影片", icon: "arrow.down.circle", kind: .offline)

    static let all: [HGShelfCategory] = [
        .init(id: "continue", title: "继续观看", icon: "play.circle", kind: .continueWatching),
        .init(id: "favorites", title: "我的追剧", icon: "heart", kind: .favorites),
        .init(id: "hot", title: "今日热播", icon: "flame", kind: .rank(zone: "all", board: "ranklist_hot_play_sc")),
        .init(id: "foryou", title: "为你推荐", icon: "sparkles", kind: .rank(zone: "all", board: "ranklist_hot_sc")),
        .init(id: "new", title: "新剧上线", icon: "film", kind: .rank(zone: "all", board: "ranklist_new_rank_sc")),
        .init(id: "must", title: "口碑必看", icon: "star", kind: .rank(zone: "all", board: "ranklist_must_watch")),
        .init(id: "search", title: "大家都在搜", icon: "magnifyingglass", kind: .rank(zone: "all", board: "ranklist_hot_search_sc")),
        .init(id: "chase", title: "正在追更", icon: "clock.arrow.circlepath", kind: .rank(zone: "all", board: "ranklist_chase_update")),
        .init(id: "human", title: "真人剧热播", icon: "person.2", kind: .rank(zone: "human", board: "human_hot_play")),
        .init(id: "comic", title: "漫剧推荐", icon: "paintpalette", kind: .rank(zone: "comic_series_rank", board: "comic_series_hot_rank")),
        .init(id: "ai", title: "AI剧推荐", icon: "wand.and.stars", kind: .rank(zone: "ai_playlet", board: "ai_playlet_hot_sc")),
        .init(id: "season", title: "系列剧新季", icon: "square.stack.3d.up", kind: .rank(zone: "series_album", board: "series_album_new_rank")),
        .init(id: "followed", title: "收藏最多", icon: "bookmark", kind: .rank(zone: "all", board: "ranklist_followed")),
        .init(id: "prestige", title: "臻果精选", icon: "crown", kind: .rank(zone: "all", board: "ranklist_prestige")),
        // 另外两个片源各一架（board 空 = 它们的默认题材），不再往下细分
        .init(id: "xifan", title: "西饭热播", icon: "play.square.stack", kind: .rank(zone: "xifan", board: "")),
        .init(id: "hema", title: "河马短剧", icon: "play.rectangle.on.rectangle", kind: .rank(zone: "hema", board: "")),
    ]
}

/// 台面主色：首页算出来，根视图拿去把右侧竖向标签栏底下也铺成同一块台面（Duo 上内容区不含标签栏那一条）
@MainActor @Observable
final class HGShelfTint {
    static let shared = HGShelfTint()
    var color: Color = Color(white: 0.3)
}

/// 黑玻璃台面：近黑底 + 中间那盒封面主色当「玻璃里的光」，上沿极淡白光、底下压暗（音多听歌模式同款）
struct HGShelfBackdrop: View {
    let tint: Color
    var body: some View {
        GeometryReader { geo in
            let r = max(geo.size.width, geo.size.height)
            ZStack {
                Color(white: 0.025)
                RadialGradient(colors: [tint.opacity(0.55), tint.opacity(0.16), .clear],
                               center: UnitPoint(x: 0.5, y: 0.22), startRadius: 0, endRadius: r * 0.75)
                RadialGradient(colors: [tint.opacity(0.2), .clear],
                               center: UnitPoint(x: 0.5, y: 1.05), startRadius: 0, endRadius: r * 0.6)
                LinearGradient(colors: [tint.opacity(0.12), .clear, tint.opacity(0.12)], startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.white.opacity(0.05), .clear, .black.opacity(0.3)], startPoint: .top, endPoint: .bottom)
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - 几何（竖长方形盒子版 CD 架）

struct HGShelfGeometry: Equatable {
    static let sideAngle: Double = 60
    static let firstGap: CGFloat = 0.82
    static let step: CGFloat = 0.27
    static let perspective: CGFloat = 0.22
    /// 盒子厚度（按盒宽算）
    static let depth: CGFloat = 0.085

    let w: CGFloat
    let h: CGFloat
    let center: CGPoint
    let reach: Int

    /// 倒影露出来的那截（按盒高算）：下面的片名一律排在它下面，不盖倒影
    static let reflection: CGFloat = 0.3

    /// 从底部胶囊往上排：胶囊 → 片名区 → 倒影 → 盒子。盒子高度 = 剩下的空间，再按屏宽 / 屏高封顶。
    /// bottom = 片名区下沿到屏幕底的距离（胶囊位置 + 间距），captionH = 片名区高度
    init(size: CGSize, top: CGFloat, bottom: CGFloat, captionH: CGFloat) {
        let avail = size.height - top - bottom - captionH
        h = max(120, min(avail / (1 + Self.reflection), size.height * 0.56, size.width * 0.56 / 0.75))
        w = h * 0.75
        let boxBottom = size.height - bottom - captionH - h * Self.reflection
        center = CGPoint(x: size.width / 2, y: boxBottom - h / 2)
        let slots = (size.width / 2 / w - Self.firstGap) / Self.step
        reach = max(2, Int(slots.rounded(.up)) + 2)
    }

    /// 半折叠：盒底正好压在上半屏最底（折痕上沿），盒子撑满上半屏，倒影落到下半屏
    init(width: CGFloat, top: CGFloat, boxBottom: CGFloat) {
        h = max(120, min(boxBottom - top, width * 0.62 / 0.75))
        w = h * 0.75
        center = CGPoint(x: width / 2, y: boxBottom - h / 2)
        let slots = (width / 2 / w - Self.firstGap) / Self.step
        reach = max(2, Int(slots.rounded(.up)) + 2)
    }

    /// 横屏矮屏：盒子放左边一块（regionX…regionX+regionW 的正中），撑满屏高，右边留给信息栏
    init(regionX: CGFloat, regionW: CGFloat, top: CGFloat, bottom: CGFloat, height: CGFloat) {
        h = max(120, min((height - top - bottom) / (1 + Self.reflection * 0.4), regionW * 0.62 / 0.75))
        w = h * 0.75
        center = CGPoint(x: regionX + regionW / 2, y: top + h / 2)
        let slots = (regionW / 2 / w - Self.firstGap) / Self.step
        reach = max(2, Int(slots.rounded(.up)) + 2)
    }

    var thickness: CGFloat { max(5, w * Self.depth) }
    /// 手指走多远挪一盒
    var pitch: CGFloat { max(40, w * 0.55) }

    func x(_ d: CGFloat) -> CGFloat {
        let near = min(1, max(-1, d))
        // 离中间越近挪得越慢（1.3 次方）：盒子还没转过来时不往邻居身上撞，翻页全程互不相碰
        let ease = CGFloat(pow(Double(abs(near)), 1.3)) * (near < 0 ? -1 : 1)
        return (ease * Self.firstGap + (d - near) * Self.step) * w
    }

    func angle(_ d: CGFloat) -> Double {
        let near = min(1, max(-1, d))
        let t = min(1, abs(near) / 0.4)
        let ease = t * t * (3 - 2 * t)
        let centered = 1 - abs(near)
        // 中间那盒微微侧一点，露出一丝盒子厚度（不死板正对）
        let rest = -12 * Double(centered * centered)
        return -Double(near < 0 ? -ease : ease) * Self.sideAngle + rest
    }

    func dimming(_ d: CGFloat) -> Double {
        let a = abs(d)
        return Double(min(0.45, min(1, a) * 0.12 + max(0, a - 1) * 0.05))
    }

    private func pose(_ d: CGFloat) -> CATransform3D {
        var persp = CATransform3DIdentity
        persp.m34 = -Self.perspective / w
        let rot = CATransform3DMakeRotation(angle(d) * .pi / 180, 0, 1, 0)
        return CATransform3DConcat(rot, persp)
    }

    /// 封面那一面（视图 = w × h，左上角起）
    func transform(_ d: CGFloat) -> CATransform3D {
        let a = CATransform3DMakeTranslation(-w / 2, -h / 2, 0)
        let b = CATransform3DMakeTranslation(w / 2, h / 2, 0)
        return CATransform3DConcat(CATransform3DConcat(a, pose(d)), b)
    }

    /// 书脊那一面（视图 = 厚度 × h）：竖在靠外那条边上，往后伸一个厚度
    func spineTransform(_ d: CGFloat) -> CATransform3D {
        let t = thickness
        let outer: CGFloat = angle(d) > 0 ? -1 : 1
        var m = CATransform3DMakeTranslation(-t / 2, -h / 2, 0)
        m = CATransform3DConcat(m, CATransform3DMakeRotation(outer * .pi / 2, 0, 1, 0))
        m = CATransform3DConcat(m, CATransform3DMakeTranslation(outer * w / 2, 0, -t / 2))
        m = CATransform3DConcat(m, pose(d))
        return CATransform3DConcat(m, CATransform3DMakeTranslation(w / 2, h / 2, 0))
    }

    func spineFacing(_ d: CGFloat) -> CGFloat { CGFloat(abs(sin(angle(d) * .pi / 180))) }

    func visible(_ position: CGFloat, count: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let c = min(count - 1, max(0, Int(position.rounded())))
        return max(0, c - reach)..<min(count, c + reach + 1)
    }
}

// MARK: - 首页

struct HGShelfHome: View {
    /// true = 旋转片塔：同样的分类和播放，盒子换成一座塔
    var wall = false
    /// 片塔每一列看到第几部
    /// 从分类列表里点选过几次：点选的从第一部看起，左右转过去的停在那一列自己的位置
    @State private var wallTop = 0
    @State private var detailInfo: HGShelfItem?
    @State private var wallMoving = false
    @State private var wallSpan = 2
    /// 比露出来的多备两列，甩过去就有封面
    private var wallReach: Int { wallSpan + 2 }
    @State private var model = HGHomeModel.shared
    @State private var library = HGLibrary.shared
    @State private var preview = HGShelfPreview.shared
    @AppStorage("hg.shelf.category") private var categoryID = ""
    @State private var cloud: [HGCloudHistoryRow] = []
    @State private var cloudFavorites: [HGSeries] = []
    @State private var accountLoaded = false
    @State private var position: CGFloat = 0
    @State private var dragOrigin: CGFloat?
    @State private var tint: Color = Color(white: 0.3)
    @State private var playing: HGPlayerRequest?
    @State private var openSeries: HGSeries?
    @State private var busy = false
    /// 当前停着的那部（按剧认，不按位置）：列表重排（继续观看里刚看的那部挪到最前）后照样停在它上面
    @State private var anchorID: String?
    /// 继续观看一直按最近观看排；只在播放页弹出来那一下先按这个旧顺序摆，免得盒子在眼前跳走
    @State private var heldOrder: [String] = []
    private var router: HGRootRouter { HGRootRouter.shared }
    /// 盒子下面的统计 / 选季（按剧缓存，翻回来不重拉）
    @State private var infos: [String: HGSeriesInfo] = [:]
    @State private var seasons: [String: [HGSeason]] = [:]
    /// 底部分类胶囊：拉开 = 伸出所有分类；横拖 = 翻到上 / 下一个分类
    @State private var dockOpen = false
    @State private var dockDrag: CGFloat = 0
    /// 盒面预览：出声 / 自动播放（记住用户选择）
    @AppStorage("hg.shelf.sound") private var sound = true
    @AppStorage(HGNavMetrics.leftKey) private var capsuleLeft = false
    @AppStorage("hg.shelf.autoplay") private var autoplay = true
    /// 离线播放模式（「我的 → 离线」）：首页只放下载好的剧
    @AppStorage(HGOffline.modeKey) private var offlineMode = false
    @State private var offline = HGOffline.shared
    @State private var sources = HGShelfSources.shared
    @State private var openVod: HGVodItem?
    @State private var openNAS: HGJellyfinItem?
    @State private var note: String?
    /// 胶囊拉开时正在看哪一组分类（nil = 当前这组）
    @State private var dockGroup: String?
    private var groups: [HGShelfGroup] {
        if offlineMode { return [HGShelfGroup(id: "offline", title: "离线", categories: [.offline])] }
        return [HGShelfGroup(id: "guoduo", title: "短剧", categories: HGShelfCategory.all)] + sources.groups()
    }
    private var group: HGShelfGroup { let c = category; return groups.first { $0.categories.contains(c) } ?? groups[0] }
    /// 横拖只在当前这组里换，不会从短剧滑进别的片源
    private var categories: [HGShelfCategory] { group.categories }
    private var shownGroup: HGShelfGroup { groups.first { $0.id == dockGroup } ?? group }

    /// 底部胶囊收起时的高度、离底的距离；盒子 / 片名整体按它往上排
    private let dockH: CGFloat = 66
    private let dockBottom: CGFloat = 14
    private let captionH: CGFloat = 116
    private let headerH: CGFloat = 96
    private let tallCaptionH: CGFloat = 46

    private var category: HGShelfCategory {
        if offlineMode { return .offline }
        if let c = groups.lazy.flatMap(\.categories).first(where: { $0.id == categoryID }) { return c }
        // 没选过：有观看记录先给继续观看，没有给今日热播
        return continueItems.isEmpty ? HGShelfCategory.all[2] : HGShelfCategory.all[0]
    }
    private var categoryIndex: Int { categories.firstIndex(of: category) ?? 0 }

    private var items: [HGShelfItem]? { items(for: category) }

    private func items(for c: HGShelfCategory) -> [HGShelfItem]? {
        switch c.kind {
        case .continueWatching:
            var rows = continueItems
            if rows.isEmpty && !accountLoaded { return nil }
            if !heldOrder.isEmpty {
                let rank = Dictionary(heldOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
                rows = rows.enumerated().sorted { a, b in
                    let ra = rank[a.element.series_id] ?? Int.max, rb = rank[b.element.series_id] ?? Int.max
                    return ra != rb ? ra < rb : a.offset < b.offset
                }.map(\.element)
            }
            return rows.map { r in
                let ep = max(1, r.vid_index)
                return HGShelfItem(series: r.series, subtitle: r.total.map { "看到第\(ep)集 / 共\($0)集" } ?? "看到第\(ep)集", resume: r)
            }
        case .offline:
            return offline.playable.map { e in
                var s = e.series
                s.cover = offline.coverURL(e.series)?.absoluteString ?? s.cover
                s.episode_count = e.episodes.count
                let watched = HGLibrary.shared.progress(for: s.id).map { "看到第\($0.episodeIndex + 1)集 · " } ?? ""
                return HGShelfItem(series: s, subtitle: "\(watched)已下载 \(e.doneCount)/\(e.episodes.count) 集", resume: nil)
            }
        case .favorites:
            var seen = Set<String>()
            let list = (library.favorites + cloudFavorites).filter { seen.insert($0.id).inserted }
            if list.isEmpty && !accountLoaded { return nil }
            let watched = watchedEpisodes
            return list.map { s in
                HGShelfItem(series: s, subtitle: watched[s.id].map { "看到第\($0)集" } ?? (s.episode_count.map { "共\($0)集" } ?? "追剧中"))
            }
        case .nas, .vod: return sources.items(c)
        case let .rank(zone, board):
            guard let list = model.rows["\(zone)|\(board)"] else { return nil }
            return list.map { s in
                let tags = (s.tags ?? []).prefix(2).joined(separator: " · ")
                return HGShelfItem(series: s, subtitle: tags.isEmpty ? (s.episode_count.map { "共\($0)集" } ?? "") : tags)
            }
        }
    }

    private var selected: Int {
        let n = items?.count ?? 0
        guard n > 0 else { return 0 }
        return min(n - 1, max(0, Int(position.rounded())))
    }
    private var selectedItem: HGShelfItem? {
        guard let items, items.indices.contains(selected) else { return nil }
        return items[selected]
    }
    /// 停稳才有值：拖动中 / 没数据 = nil（片段预览、统计都等停稳再拉）
    private var settledID: String? { dragOrigin == nil && !wallMoving ? selectedItem?.id : nil }

    var body: some View {
        GeometryReader { geo in
            // 顶部安全区让出来自己排（台面铺到状态栏底下）：坐标原点 = 屏幕顶
            // 左右安全区（Duo 右侧竖着的状态列）也算进来：专辑、片名、分类胶囊按整块屏幕居中
            let size = CGSize(width: geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing,
                              height: geo.size.height + geo.safeAreaInsets.top)
            // 半折叠（桌面姿态）：上半屏只放专辑，下半屏放信息 + 分类胶囊
            let crease = HGTabletop.crease(geo).map { (top: $0.top + geo.safeAreaInsets.top, bottom: $0.bottom + geo.safeAreaInsets.top) }
            // 直板机竖屏（细长）：片名 + 热度挪到盒子上面填空白，盒子下面只放选季
            let tall = crease == nil && size.height / max(size.width, 1) > 1.75
            // 直板机横屏（矮屏）：左边大盒子、右边信息栏 + 分类胶囊
            let wide = crease == nil && size.width / max(size.height, 1) > 1.6 && size.height < 520
            let inL = geo.safeAreaInsets.leading
            let shelfW = (size.width - inL) * 0.5
            let infoX = inL + shelfW + 4
            let infoW = size.width - infoX - (capsuleLeft ? 12 : HGNavPlacement.reserve(left: false))
            let top = max(geo.safeAreaInsets.top, 20) + 20 + (tall ? headerH : 0)
            let g = crease.map { c in
                HGShelfGeometry(width: size.width, top: max(geo.safeAreaInsets.top, 20) + 8, boxBottom: c.top)
            } ?? (wide ? HGShelfGeometry(regionX: inL, regionW: shelfW, top: 18, bottom: 14, height: size.height) : nil) ?? HGShelfGeometry(size: size, top: top, bottom: dockBottom + dockH + 14, captionH: tall ? tallCaptionH : captionH)
            ZStack(alignment: .topLeading) {
                if wall {
                    ZStack(alignment: .topLeading) { wallStage(size: size, safe: geo.safeAreaInsets, crease: crease) }
                        .frame(width: size.width, height: size.height, alignment: .topLeading)
                        // 自成一个容器：外层的 hg.shelf 别盖掉里面按钮的标识
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("hg.tower")
                } else if let items {
                    if items.isEmpty {
                        emptyState.frame(width: size.width, height: g.center.y + g.h / 2)
                    } else {
                        HGShelfStage(position: position, items: items, geo: g,
                                     video: preview.player ?? preview.linger, videoID: preview.id ?? preview.lingerID)
                            .frame(width: size.width, height: size.height, alignment: .topLeading)

                            .allowsHitTesting(false)
                            // 横屏：两边的盒子只在左半块里，不钻到信息栏底下
                            .mask(alignment: .leading) {
                                if wide {
                                    LinearGradient(stops: [.init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                                                   startPoint: .leading, endPoint: .trailing)
                                        .frame(width: inL + shelfW + 8)
                                } else { Color.black }
                            }
                            .id(category.id)
                            .transition(.opacity)
                        if wide {
                            widePanel(items, x: infoX, w: infoW, h: size.height - (dockBottom + dockH + 12))
                        } else if let crease {
                            // 下半屏信息从倒影的后半截开始（倒影越往下越淡，文字压在淡的那头）
                            foldPanel(items, g: g, size: size, from: crease.bottom + g.h * HGShelfGeometry.reflection * 0.45)
                        } else {
                            caption(items, g: g, tall: tall, headerTop: top - headerH)
                        }
                    }
                } else {
                    ProgressView().tint(.white)
                        .frame(width: size.width, height: g.center.y + g.h / 2)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(drag(g), isEnabled: !wall)
            .simultaneousGesture(SpatialTapGesture().onEnded { tap($0.location, g: g) }, isEnabled: !wall)
            .overlay {
                if dockOpen {
                    Color.black.opacity(0.35).contentShape(Rectangle())
                        .onTapGesture { setDock(false) }
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottom) {
                // 在「屏幕边 → 竖胶囊内沿」这一段里居中（不是整屏居中），宽度跟着这一段走
                // 原长度；在「屏幕边 → 竖胶囊内沿」这段里居中；底边跟竖胶囊底边对齐
                let sb = geo.safeAreaInsets.bottom
                dock(size, width: wide && !wall ? infoW : nil)
                    // 单独成组，里面按钮的标识才不会被外层的 hg.shelf 盖掉
                    .accessibilityElement(children: .contain).accessibilityIdentifier("hg.shelf.dock")
                    .padding(.bottom, max(0, HGNavPlacement.bottom - sb))
                    .offset(x: wide && !wall ? infoX + infoW / 2 - size.width / 2
                                    : (capsuleLeft ? 1 : -1) * (HGNavPlacement.reserve(left: capsuleLeft) - 8) / 2,
                            y: max(0, sb - HGNavPlacement.bottom))
            }
            .offset(x: -geo.safeAreaInsets.leading, y: -geo.safeAreaInsets.top)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .background { HGShelfBackdrop(tint: tint) }
        }
        .environment(\.colorScheme, .dark)
        .toolbarVisibility(.hidden, for: .navigationBar)
        // 标签栏不垫底色：黑玻璃台面一直铺到底，标签栏玻璃透出台面
        .toolbarBackgroundVisibility(.hidden, for: .tabBar)
        .navigationTitle("首页")
        .task { await loadAccount() }
        .task(id: sources.libraries.map(\.id)) { await sources.loadGenres() }
        .task(id: category.id) { await loadCategory() }
        .task(id: selectedItem?.id) { await loadTint() }
        .task(id: settledID) { await loadInfo() }
        .task(id: "\(settledID ?? "")|\(autoplay)|\(HGRootRouter.shared.player == nil)") { await autoPreview() }
        .onChange(of: category.id) { _, _ in if !wall { position = 0 }; anchorID = nil; heldOrder = [] }
        .onChange(of: settledID) { _, id in if let id { anchorID = id } }
        .onChange(of: items?.map(\.id) ?? []) { old, ids in
            guard dragOrigin == nil, !wall else { return }   // 片塔自己跟着挪
            // 继续观看：刚看的那部排到了第一个，盒子跟过去；本来就停在第一个的，重排后还停在第一个
            if category.kind == .continueWatching, let first = ids.first, first != old.first,
               selected == 0 || first == library.history.first?.series.id {
                position = 0; anchorID = first
                return
            }
            // 其余的重排：别让盒子跳到别的剧
            guard let a = anchorID, let j = ids.firstIndex(of: a), j != selected else { return }
            position = CGFloat(j)
        }
        .onChange(of: selected) { _, i in loadMoreIfNeeded(at: i) }
        .onChange(of: sound) { _, on in preview.setMuted(!on) }
        .onChange(of: autoplay) { _, on in if !on { preview.cancel() } }
        // 设置是盖在上面的弹窗，这页不会消失：打开就停住，关掉从原处接着放
        .onChange(of: router.settings) { _, open in if open { preview.pauseForSettings() } else { preview.resumeAfterSettings() } }
        .onDisappear {
            // 只是盖上了播放页（专辑页还在底下）：盒面那台播放器已经交给播放页
            guard router.player == nil else { return }
            preview.cancel(); heldOrder = []
        }
        .navigationDestination(item: $openSeries) { HGDetailView(series: $0) }
        .navigationDestination(item: $openVod) { HGVodDetail(item: $0) }
        .navigationDestination(item: $openNAS) { HGJellyfinEpisodes(series: $0) }
        .alert("放不了", isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) { Button("好") {} } message: { Text(note ?? "") }
        .sheet(item: $detailInfo) { it in HGTowerInfo(item: it) { Task { await play(it) } } }
        .hgPresentsPlayer($playing)
        .accessibilityIdentifier("hg.shelf")
    }

    // MARK: 旋转片塔

    /// 横竖都一样：塔占满，底下一条胶囊；半折叠：塔在上半屏，简介和胶囊在下半屏
    @ViewBuilder private func wallStage(size: CGSize, safe: EdgeInsets, crease: (top: CGFloat, bottom: CGFloat)?) -> some View {
        let nav = HGNavPlacement.reserve(left: capsuleLeft)
        let x0 = capsuleLeft ? nav : max(8, safe.leading), x1 = size.width - (capsuleLeft ? 12 : nav)
        let headerY = max(safe.top, 14) + 24
        let top = headerY + 26
        let barY = size.height + safe.bottom - HGNavPlacement.bottom - dockH      // 胶囊上沿
        let region = CGRect(x: x0, y: top, width: x1 - x0, height: (crease?.top ?? barY - 6) - top)
        let i = categoryIndex, n = categories.count
        let near = Set((-wallReach...wallReach).map { categories[((i + $0) % n + n) % n] })
        let lists = Dictionary(uniqueKeysWithValues: near.compactMap { c in items(for: c).map { (c.id, $0) } })
        HGTower(categories: categories, current: category.id, top: wallTop, lists: lists, region: region, headerY: headerY,
                onTurn: { categoryID = $0 },
                onSettle: { id, r in if id == category.id { position = CGFloat(r) } },
                onNeedMore: { loadMoreIfNeeded(at: (items?.count ?? 0) - 1) },
                onPlay: { it in Task { await play(it) } }, onPick: { setDock(true) },
                onMove: { wallMoving = $0 },
                onSpan: { wallSpan = $0; preloadHeads(all: false) },
                video: preview.player ?? preview.linger, videoID: preview.id ?? preview.lingerID)
            .frame(width: size.width, height: (crease?.top ?? size.height + safe.bottom))
        if let list = items, list.isEmpty {
            emptyState.frame(width: region.width, height: region.height).offset(x: region.minX, y: region.minY)
        }
        if let it = selectedItem, let crease {
            wallPanel(it).frame(width: x1 - x0 - 24, height: max(0, barY - crease.bottom - 22), alignment: .top).clipped()
                .offset(x: x0 + 12, y: crease.bottom + 14)
        }
    }

    /// 红果片单里的 description 有时是网友热评：等详情里的真简介，没拿到就先不显示
    private func wallIntro(_ it: HGShelfItem) -> String? {
        it.external == nil && it.series.source == .hongguo && !offlineMode ? infos[it.id]?.intro : it.series.description
    }

    /// 半折叠时下半屏的简介；按钮都在胶囊上
    private func wallPanel(_ it: HGShelfItem) -> some View {
        let info = infos[it.id]
        let list = seasons[it.id] ?? []
        return VStack(spacing: 11) {
            Text(it.series.series_title).font(HGShelfFont.brush(32)).foregroundStyle(HGShelfFont.gold)
                .shadow(color: .black.opacity(0.6), radius: 3, y: 1).lineLimit(1).minimumScaleFactor(0.6)
            if it.external == nil { stats(it, info: info) }
            if let tags = info?.tags?.prefix(3).joined(separator: " · "), !tags.isEmpty {
                Text(tags).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            }
            if let d = wallIntro(it), !d.isEmpty {
                Text(d).font(.system(size: 14)).lineSpacing(4).foregroundStyle(.white.opacity(0.72)).lineLimit(3)
            }
            if list.count > 1 { seasonBar(list, current: it.id) }
        }
        .animation(.easeOut(duration: 0.2), value: it.id)
    }

    private func openDetail(_ it: HGShelfItem) {
        switch it.external {
        case nil: openSeries = it.series
        case .vod(let v)?: openVod = v
        case .nas(let i)?: if i.isSeries { openNAS = i } else { detailInfo = it }
        }
    }

    // MARK: 横屏右栏：片名（点了播放）/ 热度 / 标签 / 简介 / 选季，竖着居中；左右滑 = 翻专辑

    @ViewBuilder private func widePanel(_ items: [HGShelfItem], x: CGFloat, w: CGFloat, h: CGFloat) -> some View {
        let it = items[selected]
        let info = infos[it.id]
        let list = seasons[it.id] ?? []
        VStack(alignment: .leading, spacing: 10) {
            Spacer(minLength: 0)
            Button { Task { await play(it) } } label: {
                HStack(spacing: 8) {
                    title(it)
                    Image(systemName: "play.circle.fill").font(.system(size: 24)).foregroundStyle(HGShelfFont.gold)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hg.shelf.wide.title")
            stats(it, info: info)
            if let tags = info?.tags, !tags.isEmpty {
                Text(tags.prefix(3).joined(separator: " · ")).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55)).lineLimit(1)
            }
            if let d = it.series.description, !d.isEmpty {
                Text(d).font(.system(size: 13)).foregroundStyle(.white.opacity(0.62)).lineLimit(4)
            } else if !it.subtitle.isEmpty {
                Text(it.subtitle).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
            }
            if list.count > 1 { seasonBar(list, current: it.id, leading: true).frame(width: w) }
            Spacer(minLength: 0)
        }
        .frame(width: w, height: h, alignment: .leading)
        .contentShape(Rectangle())
        .offset(x: x)
        .animation(.easeOut(duration: 0.2), value: it.id)
    }

    // MARK: 半折叠下半屏：片名（点了播放）/ 热度 / 演员标签 / 简介 / 选季；整块左右滑 = 翻专辑

    @ViewBuilder private func foldPanel(_ items: [HGShelfItem], g: HGShelfGeometry, size: CGSize, from y0: CGFloat) -> some View {
        let it = items[selected]
        let info = infos[it.id]
        let list = seasons[it.id] ?? []
        let segW = size.width - 8 - HGNavPlacement.reserve(left: capsuleLeft)
        let h = size.height - y0 - (dockBottom + dockH + 12)
        VStack(spacing: 10) {
            Button { Task { await play(it) } } label: {
                HStack(spacing: 8) {
                    title(it)
                    Image(systemName: "play.circle.fill").font(.system(size: 24))
                        .foregroundStyle(HGShelfFont.gold)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hg.shelf.fold.title")
            stats(it, info: info)
            let meta = [info?.tags?.prefix(3).joined(separator: " · "), info?.actors.map { "主演 \($0)" }]
                .compactMap { $0 }.filter { !$0.isEmpty }
            ForEach(meta, id: \.self) { m in
                Text(m).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
            }
            if let d = it.series.description, !d.isEmpty {
                Text(d).font(.system(size: 13)).foregroundStyle(.white.opacity(0.62))
                    .lineLimit(3).multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            } else if !it.subtitle.isEmpty {
                Text(it.subtitle).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
            }
            if list.count > 1 {
                seasonBar(list, current: it.id).frame(width: segW)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 4)
        .frame(width: segW, height: max(80, h), alignment: .top)
        .contentShape(Rectangle())
        // 下半屏左右滑 = 翻专辑（跟上半屏同一个拖动）
        .highPriorityGesture(drag(g))
        .offset(x: capsuleLeft ? HGNavPlacement.reserve(left: true) : 8, y: y0)
        .animation(.easeOut(duration: 0.2), value: it.id)
    }

    // MARK: 盒子下面：毛笔金字片名 / 热度·播放·在追 / 选季（排在倒影下面，不盖倒影）

    @ViewBuilder private func caption(_ items: [HGShelfItem], g: HGShelfGeometry, tall: Bool, headerTop: CGFloat) -> some View {
        let it = items[selected]
        let info = infos[it.id]
        let list = seasons[it.id] ?? []
        let colW = max(200, g.center.x * 2 - 2 * HGNavPlacement.reserve(left: capsuleLeft))
        let colX = g.center.x - colW / 2
        if tall {
            // 上：片名 + 热度（填直板机上方空白）
            VStack(spacing: 8) {
                title(it)
                stats(it, info: info)
                if list.count <= 1, !it.subtitle.isEmpty {
                    Text(it.subtitle).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                }
            }
            // 放在状态栏和盒顶之间的正中，不贴着状态栏也不压盒子
            .frame(width: colW, height: headerH, alignment: .center)
            .offset(x: colX, y: (headerTop - 20 + (g.center.y - g.h / 2)) / 2 - headerH / 2)
            .animation(.easeOut(duration: 0.2), value: it.id)
            // 下：选季，从最左排起
            if list.count > 1 {
                let segW = g.center.x * 2 - 8 - HGNavPlacement.reserve(left: capsuleLeft)
                seasonBar(list, current: it.id)
                    .frame(width: segW, height: tallCaptionH, alignment: .top)
                    .offset(x: capsuleLeft ? HGNavPlacement.reserve(left: true) : 8, y: g.center.y + g.h / 2 + g.h * HGShelfGeometry.reflection)
                    .animation(.easeOut(duration: 0.2), value: list.count)
            }
        } else {
            wideCaption(it, info: info, list: list, g: g, colW: colW, colX: colX)
        }
    }

    private func title(_ it: HGShelfItem) -> some View {
        Text(it.series.series_title)
            .font(HGShelfFont.brush(31))
            .foregroundStyle(HGShelfFont.gold)
            .shadow(color: Color(red: 1, green: 0.86, blue: 0.6).opacity(0.55), radius: 9)
            .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
            .lineLimit(1).minimumScaleFactor(0.55)
    }

    @ViewBuilder private func wideCaption(_ it: HGShelfItem, info: HGSeriesInfo?, list: [HGSeason], g: HGShelfGeometry,
                                          colW: CGFloat, colX: CGFloat) -> some View {
        let segW = g.center.x * 2 - 8 - HGNavPlacement.reserve(left: capsuleLeft)
        VStack(spacing: 9) {
            title(it)
            stats(it, info: info)
            if list.count > 1 {
                // 选季跟分类胶囊同一段：屏幕最左边 → 竖胶囊内沿
                seasonBar(list, current: it.id)
                    .frame(width: segW)
                    .offset(x: (capsuleLeft ? 1 : -1) * (HGNavPlacement.reserve(left: capsuleLeft) - 8) / 2)
            } else if !it.subtitle.isEmpty {
                Text(it.subtitle).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
            }
        }
        // 片名居中；两边对称让出下胶囊列，季按钮从最左排、不钻到胶囊底下
        .frame(width: colW, height: captionH, alignment: .top)
        .offset(x: colX, y: g.center.y + g.h / 2 + g.h * HGShelfGeometry.reflection)
        .animation(.easeOut(duration: 0.2), value: it.id)
        .animation(.easeOut(duration: 0.2), value: list.count)
    }

    private func stats(_ it: HGShelfItem, info: HGSeriesInfo?) -> some View {
        let heat = info?.heat.map { "\(HGShelfFont.count($0))热度" } ?? it.series.heat
        let plays = (info?.plays ?? it.series.plays).map { "\(HGShelfFont.count($0))播放" }
        let follow = info?.followers.map { "\(HGShelfFont.count($0))人在追" }
        let parts: [(String, String)] = [("flame.fill", heat), ("play.fill", plays), ("heart.fill", follow)]
            .compactMap { icon, text in text.flatMap { $0.isEmpty ? nil : (icon, $0) } }
        return HStack(spacing: 14) {
            if parts.isEmpty {
                Text(it.series.episode_count.map { "共\($0)集" } ?? " ")
            }
            ForEach(parts, id: \.0) { icon, text in
                HStack(spacing: 4) {
                    Image(systemName: icon).font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color(red: 0.95, green: 0.78, blue: 0.5))
                    Text(text)
                }
            }
        }
        .font(.system(size: 13, weight: .medium).monospacedDigit())
        .foregroundStyle(.white.opacity(0.72))
        .lineLimit(1).minimumScaleFactor(0.7)
    }

    /// 选季：放得下就居中一排（2 季就在中间），放不下从最左排起横滑
    private func seasonBar(_ list: [HGSeason], current: String, leading: Bool = false) -> some View {
        let row = HStack(spacing: 8) {
            ForEach(list) { s in
                let on = s.series_id == current
                Button { preview.cancel(); openSeries = s.series } label: {
                    Text("第\(s.season)季")
                        .font(.system(size: 13, weight: on ? .bold : .medium))
                        .foregroundStyle(on ? Color.black.opacity(0.85) : .white.opacity(0.85))
                        .padding(.horizontal, 14).frame(height: 30)
                        .background {
                            if on { Capsule().fill(HGShelfFont.gold) }
                            else { Capsule().fill(.white.opacity(0.08)).overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.6)) }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hg.shelf.season")
            }
        }
        .padding(.horizontal, 4)
        return ViewThatFits(in: .horizontal) {
            row.frame(maxWidth: .infinity, alignment: leading ? .leading : .center)
            ScrollView(.horizontal, showsIndicators: false) { row }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.9),
                                             .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
        }
        .frame(height: 30)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: category.icon).font(.system(size: 34)).foregroundStyle(.white.opacity(0.5))
            Text(sources.error(category) ?? (category.kind == .offline ? "还没有下载的剧\n在剧集详情页点「下载」" : category.kind == .continueWatching ? "还没有看过的剧" : category.kind == .favorites ? "还没有追的剧" : "这一架暂时是空的"))
                .multilineTextAlignment(.center)
                .font(.subheadline).foregroundStyle(.white.opacity(0.6))
            if sources.error(category) != nil {
                Button("重试") { let c = category; Task { await sources.retry(c) } }.buttonStyle(.bordered).tint(.white)
            }
        }
    }

    // MARK: 底部分类胶囊（音多横屏「今天」翻页条的做法：横拖换分类，点一下伸出全部分类）

    private func head(_ c: HGShelfCategory) -> HGShelfItem? { items(for: c)?.first }

    @ViewBuilder private func dock(_ size: CGSize, width: CGFloat? = nil) -> some View {
        // 屏幕居中、两边对称让出下胶囊那一列（胶囊外沿 + 8 缝），宽度随屏宽自适应
        // 可用段 = 屏幕边 8pt 起，到竖胶囊内沿前 8pt 止
        let w = width ?? max(220, min(size.width - 2 * HGNavPlacement.reserve(left: capsuleLeft), 720))
        let narrow = w < 380
        let tabs: CGFloat = groups.count > 1 ? 48 : 0
        let rowsN = CGFloat((shownGroup.categories.count + (w > 420 ? 2 : 1)) / (w > 420 ? 3 : 2))
        let openH = min(size.height * 0.62, dockH + 26 + tabs + rowsN * 56)
        VStack(spacing: 0) {
            if dockOpen {
                VStack(spacing: 0) {
                    if groups.count > 1 { dockTabs.frame(height: tabs) }
                    dockGrid(w: w)
                }
                .frame(height: openH - dockH).transition(.opacity)
                Rectangle().fill(.white.opacity(0.12)).frame(height: 0.6).padding(.horizontal, 18)
            }
            dockStrip(narrow: narrow)
                .frame(height: dockH)
        }
        .frame(width: w)
        .background {
            ZStack {
                Color.clear.hgGlassPill(dockOpen ? 28 : dockH / 2)
                // 顶沿一道高光 + 底下压一点暗：玻璃有厚度
                RoundedRectangle(cornerRadius: dockOpen ? 28 : dockH / 2, style: .continuous)
                    .fill(LinearGradient(colors: [.white.opacity(0.10), .clear, .black.opacity(0.18)], startPoint: .top, endPoint: .bottom))
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: dockOpen ? 28 : dockH / 2, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.08), .white.opacity(0.2)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 0.8)
                .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: dockOpen ? 28 : dockH / 2, style: .continuous))
        .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: dockOpen)
    }

    /// 收起的那一条：左边 出声 / 自动播放 两颗圆钮，中间分类名（圆形小窗露头牌封面局部），右边第几个分类；
    /// 横拖跟手，过 70pt 或甩一下就换分类，点中间伸出全部分类
    /// narrow：窄屏（外屏竖着，两边让出胶囊列只剩 ~330pt）圆钮缩小、去掉提示小字，分类名不被挤
    private func dockStrip(narrow: Bool) -> some View {
        let c = category
        let first = head(c)
        let all = categories
        let btn: CGFloat = narrow ? 34 : 42
        return HStack(spacing: narrow ? 6 : 10) {
            dockButton(size: btn, sound ? "speaker.wave.2.fill" : "speaker.slash.fill", on: sound, id: "hg.shelf.sound",
                       label: sound ? "出声" : "静音") { sound.toggle() }
            dockButton(size: btn, autoplay ? "play.rectangle.fill" : "play.slash.fill", on: autoplay, id: "hg.shelf.autoplay",
                       label: autoplay ? "自动播放开" : "自动播放关") { autoplay.toggle() }
            Rectangle().fill(.white.opacity(0.14)).frame(width: 0.7, height: 28)
            HStack(spacing: narrow ? 8 : 10) {
                // 圆窗：头牌封面的上半截局部
                HGCachedImage(url: first?.series.coverURL) {
                    Circle().fill(.white.opacity(0.1))
                }
                .frame(width: 34, height: 46)
                .frame(width: 34, height: 34, alignment: .top)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(HGShelfFont.gold, lineWidth: 1.2))
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: c.icon).font(.system(size: 8, weight: .heavy)).foregroundStyle(.black.opacity(0.85))
                        .frame(width: 15, height: 15).background(HGShelfFont.gold, in: Circle())
                        .offset(x: 3, y: 3)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title).font(.system(size: narrow ? 15 : 17, weight: .bold)).foregroundStyle(.white)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    if !narrow {
                        Text(dockOpen ? "选择要看的分类" : "左右滑切换 · 点开全部")
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 3) {
                    Image(systemName: dockOpen ? "chevron.down" : "chevron.up")
                        .font(.system(size: 12, weight: .bold)).foregroundStyle(.white.opacity(0.7))
                    // 窄屏放不下，页码让位给分类名
                    if !narrow {
                        Text("\(categoryIndex + 1)/\(all.count)")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(.white.opacity(0.5))
                            .fixedSize()
                    }
                }
            }
            .offset(x: dockDrag * 0.5)
            .opacity(1 - min(0.6, abs(dockDrag) / 260))
            .id(c.id)
            .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.96)), removal: .opacity))
            .contentShape(Rectangle())
            .onTapGesture { setDock(!dockOpen) }
            .gesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { v in
                        guard !dockOpen, abs(v.translation.width) > abs(v.translation.height) else { return }
                        dockDrag = v.translation.width
                    }
                    .onEnded { v in
                        defer { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { dockDrag = 0 } }
                        let dy = v.translation.height
                        if abs(dy) > abs(v.translation.width) {      // 上拉展开，下拉收起
                            if dockOpen ? dy > 24 : dy < -24 { setDock(!dockOpen) }
                            return
                        }
                        guard !dockOpen else { return }
                        let dx = v.translation.width + (v.predictedEndTranslation.width - v.translation.width) * 0.4
                        guard abs(dx) > 70 else { return }
                        let n = all.count
                        let next = (categoryIndex + (dx < 0 ? 1 : n - 1)) % n
                        HGShelfHaptics.shared.tick()
                        withAnimation(.easeInOut(duration: 0.28)) { categoryID = all[next].id }
                    }
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(c.title), \(categoryIndex + 1)/\(all.count)")
            .accessibilityIdentifier("hg.shelf.category")
            // 专辑、片塔点封面都是播放，详情从这里进
            if let it = selectedItem {
                Button { preview.cancel(); setDock(false); openDetail(it) } label: {
                    Text("详情").font(.system(size: narrow ? 14 : 15, weight: .bold)).fixedSize().foregroundStyle(.black.opacity(busy ? 0 : 0.88))
                        .overlay { if busy { ProgressView().controlSize(.small).tint(.black) } }
                        .padding(.horizontal, narrow ? 11 : 17).frame(height: btn).background(Capsule().fill(HGShelfFont.gold)).contentShape(Capsule())
                }
                .buttonStyle(.plain).accessibilityIdentifier("hg.shelf.detail")
            }
        }
        .padding(.leading, narrow ? 8 : 10).padding(.trailing, selectedItem == nil ? (narrow ? 14 : 18) : narrow ? 8 : 12)
    }

    private func dockButton(size: CGFloat = 42, _ icon: String, on: Bool, id: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            HGShelfHaptics.shared.tick()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(on ? AnyShapeStyle(HGShelfFont.gold) : AnyShapeStyle(Color.white.opacity(0.55)))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size, height: size)
                .background(Circle().fill(.white.opacity(on ? 0.12 : 0.05)))
                .overlay(Circle().strokeBorder(.white.opacity(on ? 0.28 : 0.12), lineWidth: 0.6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    /// 有自己的片源时才出现：短剧 / NAS / 各影视接口
    private var dockTabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(groups) { g in
                    let on = g.id == shownGroup.id
                    Button { HGShelfHaptics.shared.tick(); withAnimation(.easeInOut(duration: 0.2)) { dockGroup = g.id } } label: {
                        Text(g.title).font(.system(size: 14, weight: on ? .bold : .medium)).lineLimit(1)
                            .foregroundStyle(on ? AnyShapeStyle(HGShelfFont.gold) : AnyShapeStyle(Color.white.opacity(0.6)))
                            .padding(.horizontal, 14).frame(height: 32)
                            .background(Capsule().fill(.white.opacity(on ? 0.14 : 0.05)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("hg.shelf.group")
                }
            }
            .padding(.horizontal, 14).padding(.top, 14)
        }
    }

    /// 伸出来的那块：纯文字分类列表，一眼看清有哪些分类；当前分类金色高亮
    private func dockGrid(w: CGFloat) -> some View {
        let cols = w > 420 ? 3 : 2
        return ScrollView(.vertical, showsIndicators: false) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: cols), spacing: 10) {
                ForEach(shownGroup.categories) { c in
                    let on = c.id == category.id
                    Button {
                        HGShelfHaptics.shared.tick()
                        withAnimation(.easeInOut(duration: 0.28)) { categoryID = c.id; wallTop += 1 }
                        setDock(false)
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: c.icon).font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(on ? AnyShapeStyle(Color.black.opacity(0.85)) : AnyShapeStyle(HGShelfFont.gold))
                                .frame(width: 20)
                            Text(c.title).font(.system(size: 15, weight: on ? .bold : .medium))
                                .foregroundStyle(on ? Color.black.opacity(0.88) : Color.white.opacity(0.9))
                                .lineLimit(1).minimumScaleFactor(0.8)
                            Spacer(minLength: 0)
                            if on, w >= 380 { Image(systemName: "checkmark").font(.system(size: 12, weight: .heavy)).foregroundStyle(.black.opacity(0.8)) }
                        }
                        .padding(.horizontal, 14).frame(height: 46)
                        .background {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(on ? AnyShapeStyle(HGShelfFont.gold) : AnyShapeStyle(Color.white.opacity(0.07)))
                        }
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(.white.opacity(on ? 0 : 0.12), lineWidth: 0.6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("hg.shelf.pick.\(c.id)")
                }
            }
            .padding(.horizontal, 14).padding(.top, 16).padding(.bottom, 10)
        }
    }

    private func setDock(_ open: Bool) {
        if open { dockGroup = nil; if group.id == groups[0].id { preloadHeads(all: true) } }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { dockOpen = open }
    }

    // MARK: 手势

    private func drag(_ g: HGShelfGeometry) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { v in
                guard abs(v.translation.width) > abs(v.translation.height) || dragOrigin != nil else { return }
                let n = CGFloat(max(1, items?.count ?? 1))
                if dragOrigin == nil { dragOrigin = position }
                var p = (dragOrigin ?? 0) - v.translation.width / g.pitch
                // 越过两头带阻尼
                if p < 0 { p *= 0.25 } else if p > n - 1 { p = n - 1 + (p - n + 1) * 0.25 }
                position = p
            }
            .onEnded { v in
                guard let origin = dragOrigin else { return }
                let n = max(1, items?.count ?? 1)
                // 预测落点只信一半，轻轻一甩不至于飞出去十几盒
                let dx = v.translation.width + (v.predictedEndTranslation.width - v.translation.width) * 0.5
                let target = min(CGFloat(n - 1), max(0, (origin - dx / g.pitch).rounded()))
                withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { position = target }
                dragOrigin = nil
            }
    }

    /// 点盒子 = 直接播这一部（两侧的也一样）
    private func tap(_ p: CGPoint, g: HGShelfGeometry) {
        guard !dockOpen, let items, !items.isEmpty else { return }
        guard abs(p.y - g.center.y) < g.h / 2 + 10 else { return }
        let base = CGFloat(selected)
        var best: (i: Int, dist: CGFloat)?
        for i in g.visible(base, count: items.count) {
            let cx = g.center.x + g.x(CGFloat(i) - base)
            let dist = abs(cx - p.x)
            if best == nil || dist < best!.dist { best = (i, dist) }
        }
        guard let b = best else { return }
        if b.i != selected {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { position = CGFloat(b.i) }
        }
        Task { await play(items[b.i]) }
    }

    // MARK: 数据

    private var continueItems: [HGCloudHistoryRow] {
        let local = library.history.map { p in
            HGCloudHistoryRow(series_id: p.series.id, series_title: p.series.series_title, cover: p.series.cover,
                              episode_id: "", vid_index: p.episodeIndex + 1, currentTime: p.position,
                              total: p.series.episode_count, updatedAt: p.updatedAt.timeIntervalSince1970 * 1000)
        }
        var best: [String: HGCloudHistoryRow] = [:]
        for r in library.visibleCloud(cloud) + local {
            if let old = best[r.series_id], (old.updatedAt ?? 0) >= (r.updatedAt ?? 0) {
                if (old.cover ?? "").isEmpty, let c = r.cover, !c.isEmpty { best[r.series_id] = old.with(cover: c) }
                continue
            }
            best[r.series_id] = r
        }
        return Array(best.values.sorted { ($0.updatedAt ?? 0, $0.series_id) > ($1.updatedAt ?? 0, $1.series_id) }.prefix(30))
    }

    private var watchedEpisodes: [String: Int] {
        var best: [String: (idx: Int, at: Double)] = [:]
        for r in library.visibleCloud(cloud) { best[r.series_id] = (max(1, r.vid_index), r.updatedAt ?? 0) }
        for p in library.history {
            let at = p.updatedAt.timeIntervalSince1970 * 1000
            if let old = best[p.series.id], old.at >= at { continue }
            best[p.series.id] = (p.episodeIndex + 1, at)
        }
        return best.mapValues(\.idx)
    }

    private func loadAccount() async {
        defer { accountLoaded = true }
        guard (try? await HGAPI.accountStatus())?.signedIn == true else { cloud = []; cloudFavorites = []; return }
        async let h = try? HGAPI.cloudHistoryAll()
        async let f = try? HGAPI.cloudFavorites()
        cloud = await h ?? []
        cloudFavorites = (await f ?? []).map(\.series)
    }

    private func loadCategory() async {
        if case let .rank(zone, board) = category.kind { await model.load(zone, board) }
        else if category.isSource { await sources.load(category) }
        preloadHeads(all: false)
    }

    /// 胶囊要露头牌封面：当前分类左右两个（横拖马上看到），拉开时全部
    private func preloadHeads(all: Bool) {
        let list = categories, n = list.count, i = categoryIndex
        let pick = all ? list : (wall ? (1...wallReach).flatMap { [$0, -$0] } : [1, -1]).map { list[((i + $0) % n + n) % n] }
        for c in pick {
            if case let .rank(zone, board) = c.kind, model.rows["\(zone)|\(board)"] == nil {
                Task { await model.load(zone, board) }
            } else if c.isSource, !all { Task { await sources.load(c) } }
        }
    }

    /// 翻到离架尾还剩 6 盒时接着拉下一页（榜单分类）
    private func loadMoreIfNeeded(at i: Int) {
        if category.isSource {
            let c = category
            if let n = items?.count, n > 0, i >= n - 6 { Task { await sources.more(c) } }
            return
        }
        guard case let .rank(zone, board) = category.kind, let n = items?.count, n > 0, i >= n - 6,
              model.hasMore(zone, board) else { return }
        Task { await model.loadMore(zone, board) }
    }

    private func loadTint() async {
        guard let cover = selectedItem?.series.coverURL else { return }
        let url = wall ? HGJellyfin.small(cover) : cover
        try? await Task.sleep(for: .milliseconds(120))   // 连翻时只取停下来那盒
        if let c = await HGHeroTint.color(url), !Task.isCancelled {
            withAnimation(.easeInOut(duration: 0.6)) { tint = c; HGShelfTint.shared.color = c }
        }
    }

    private static func fetchInfo(_ sid: String) async -> HGSeriesInfo? {
        do { return try await HGAPI.seriesInfo(sid) } catch {
            if !Task.isCancelled { HGTrace.log("shelf 详情补充失败 sid=\(sid.suffix(6)) \(error)") }
            return nil
        }
    }

    private func loadInfo() async {
        guard !offlineMode, let it = selectedItem, it.external == nil, settledID != nil, it.series.source == .hongguo else { return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let sid = it.series.series_id
        async let i: HGSeriesInfo? = infos[sid] == nil ? await Self.fetchInfo(sid) : nil
        async let s: [HGSeason]? = seasons[sid] == nil ? await HGDetailView.seasons(sid) : nil
        if let i = await i { infos[sid] = i }
        if let s = await s {
            // 同系列各季都记上，翻到别的季不用再查
            let sorted = s.sorted { $0.season < $1.season }
            seasons[sid] = sorted
            for x in sorted where seasons[x.series_id] == nil { seasons[x.series_id] = sorted }
        }
    }

    /// 停在一盒上就开始放（不再额外等：取详情、片源、缓冲本身就要时间）；续播的从断点放
    private func autoPreview() async {
        guard autoplay, let it = selectedItem, it.external == nil, settledID != nil, it.series.upcoming != true, !dockOpen else { preview.cancel(); return }
        // 从播放页退回来：盒面已经接回了那台播放器在放，别重来
        if preview.isPlaying(it.id) || preview.awaitingReturn { return }
        preview.cancel()
        guard !Task.isCancelled, playing == nil, HGRootRouter.shared.player == nil, autoplay else { return }
        await preview.start(it, muted: !sound)
    }

    /// 电影点了就放；有好几集的先进选集页
    private func playExternal(_ e: HGShelfExternal) async {
        preview.cancel()
        switch e {
        case .nas(let i):
            if i.isSeries { openNAS = i } else { HGExternalPlayback.nas(i) }
        case .vod(let v):
            guard let site = HGVodStore.shared.site(v.site) else { return }
            do {
                let full = try await HGVodAPI.detail(v, site: site)
                guard let l = full.lines.first else { return }
                if full.lines.contains(where: { $0.episodes.count > 1 }) { openVod = full } else { HGExternalPlayback.vod(full, line: l, episode: 0) }
            } catch { note = v.indirect ? HGVodError.indirect.localizedDescription : error.localizedDescription }
        }
    }

    private func play(_ it: HGShelfItem) async {
        guard !busy, it.series.upcoming != true else { return }
        busy = true; defer { busy = false }
        if let e = it.external { await playExternal(e); return }
        // 盒面正在放这部：记下放到哪一集哪一秒，点进去接着放，不从头来
        let handoff = preview.handoff(for: it.id)
        if handoff == nil { preview.cancel() }
        let local = offlineMode ? offline.detail(it.series.id) : nil
        var fetched = local
        if fetched == nil { fetched = try? await HGAPI.detail(it.series.id) }
        guard let d = fetched, !d.episodes.isEmpty else {
            if let h = handoff { h.0.player.pause(); h.0.player.replaceCurrentItem(with: nil) }
            openSeries = it.series; return
        }
        var s = it.series
        s.episode_count = d.episodes.count
        if (s.cover ?? "").isEmpty { s.cover = d.cover }
        if (s.description ?? "").isEmpty { s.description = d.description }
        var (idx, at) = HGShelfPreview.startPoint(it, detail: d)
        var shared: HGPlayerHandoff?
        if let h = handoff, let j = d.episodes.firstIndex(where: { $0.vid == h.0.vid }) {
            idx = j; at = h.time; shared = h.0
            at = max(at, h.0.player.currentTime().seconds.isFinite ? h.0.player.currentTime().seconds : at)
        } else if let h = handoff { h.0.player.pause(); h.0.player.replaceCurrentItem(with: nil) }
        // 离线：断点那集没下，就从它往后第一集下好的开始
        if local != nil, let j = HGOffline.firstDownloaded(d.episodes, from: idx), j != idx { idx = j; at = 0 }
        preview.cancel()   // 等详情期间盒面可能又起播了，进播放页前再停一次
        if shared != nil, local != nil, d.episodes[idx].vid != shared?.vid { shared = nil }
        // 从这里起到播放器交回来，盒面都别自己另起一段（否则退出时先从旧断点放一下，再跳到播放页停下的地方）
        preview.awaitingReturn = true
        if category.kind == .continueWatching {
            heldOrder = continueItems.map(\.series_id)
            Task { try? await Task.sleep(for: .seconds(1.2)); heldOrder = [] }
        }
        playing = HGPlayerRequest(series: s, episodes: d.episodes, index: idx, startAt: at, handoff: shared, fromShelf: true)
    }
}

// MARK: - 停稳后的盒面片段

@MainActor @Observable
final class HGShelfPreview {
    static let shared = HGShelfPreview()
    private(set) var player: AVPlayer?
    private(set) var id: String?
    @ObservationIgnored private var loader: HGStreamLoader?
    @ObservationIgnored private var loopObs: NSObjectProtocol?
    @ObservationIgnored private var gen = 0
    /// 盒面正在放的那一集
    @ObservationIgnored private var vid: String?
    @ObservationIgnored private var lifecycle: [NSObjectProtocol] = []

    /// 退出 App（上滑回桌面 / 切 App / 锁屏）那一下立刻静音停住，不等系统把后台音频掐掉；回来接着放
    private init() {
        let nc = NotificationCenter.default
        lifecycle = [
            nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    guard let p = HGShelfPreview.shared.player else { return }
                    HGShelfPreview.shared.wasMuted = p.isMuted
                    p.isMuted = true
                    p.pause()
                }
            },
            nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    guard let p = HGShelfPreview.shared.player, HGRootRouter.shared.player == nil else { return }
                    p.isMuted = HGShelfPreview.shared.wasMuted
                    if !HGRootRouter.shared.settings { p.play() }
                }
            },
        ]
    }
    @ObservationIgnored private var wasMuted = true

    /// 从哪集哪秒放：继续观看按云端 / 本机断点；其余按本机进度，没有就第 1 集开头
    static func startPoint(_ it: HGShelfItem, detail d: HGDetail) -> (Int, Double) {
        let p = HGLibrary.shared.progress(for: it.series.id)
        // 本机刚看过（比云端那条新）：按本机断点，播放页退回来再进不会退回旧位置
        let localNewer = p.map { lp in (lp.updatedAt.timeIntervalSince1970 * 1000) >= (it.resume?.updatedAt ?? 0) } ?? false
        if let r = it.resume, !localNewer {
            let byVid = r.episode_id.isEmpty ? nil : d.episodes.firstIndex { $0.vid == r.episode_id }
            let idx = byVid ?? min(d.episodes.count - 1, max(0, r.vid_index - 1))
            let exact = byVid != nil || (r.episode_id.isEmpty && idx == r.vid_index - 1)
            return (idx, exact ? r.currentTime : 0)
        }
        return (min(d.episodes.count - 1, p?.episodeIndex ?? 0), p?.position ?? 0)
    }

    @ObservationIgnored private var output: AVPlayerItemVideoOutput?
    /// 播放页刚关、播放器还在交回来的路上：盒面别自己另起一段（会从旧断点放，看着往回跳）
    var awaitingReturn = false
    /// 播放页关掉那一刻放到的位置（和当时的钟点）：接回后播放器若退回了关键帧，按它纠正
    @ObservationIgnored private var expected: (t: Double, wall: CFTimeInterval)?
    func expect(_ t: Double) { expected = t.isFinite ? (t, CACurrentMediaTime()) : nil }
    @ObservationIgnored private var fixTask: Task<Void, Never>?

    /// 接回后 2 秒内盯着：位置比该到的地方落后就精确跳回去（画面层重挂会让播放器从前一个关键帧重解）
    private func guardRewind(_ p: AVPlayer) {
        fixTask?.cancel()
        guard let e = expected else { return }
        expected = nil
        fixTask = Task { @MainActor [weak p] in
            var fixes = 0
            for _ in 0..<25 {
                try? await Task.sleep(for: .milliseconds(80))
                guard let p, !Task.isCancelled, p.rate > 0, fixes < 2 else { return }
                let should = e.t + (CACurrentMediaTime() - e.wall) * Double(p.rate)
                let now = p.currentTime().seconds
                if now.isFinite, now < should - 0.25 {
                    fixes += 1
                    HGTrace.log("shelf 接回纠正 \(String(format: "%.2f→%.2f", now, should))")
                    await p.seek(to: CMTime(seconds: should, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                }
            }
        }
    }

    /// 盒面正在放这部：把这台播放器整个交给播放页（不停、不换片源），盒面这边放手
    func handoff(for seriesID: String) -> (HGPlayerHandoff, time: Double)? {
        guard id == seriesID, let p = player, let v = vid, let item = p.currentItem, let out = output,
              let asset = item.asset as? AVURLAsset else { return nil }
        let t = p.currentTime().seconds
        let h = HGPlayerHandoff(vid: v, player: p, item: item, output: out, asset: asset, loader: loader)
        release()
        // 盒面这块画面先别拆：等播放页那块出了画面再撤（中间一直有一块挂着，播放器不会退回关键帧重解，不卡不往回跳）
        linger = p; lingerID = seriesID
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak p] in
            guard let self, let p else { return }
            self.dropLinger(p)
        }
        return (h, t.isFinite && t > 0 ? t : 0)
    }

    /// 播放页关了：把它那台播放器接回盒面，从播放页停下的地方接着放
    func adopt(seriesID: String, _ h: HGPlayerHandoff) {
        // 播放页里换了别的剧（播放页还开着）：不接回来，直接收掉
        awaitingReturn = false
        // 播放页里换了别的剧，或从播放页胶囊切到了别的页：不接回来，直接收掉（免得看不见的页里接着出声）
        guard HGRootRouter.shared.player == nil, HGRootRouter.shared.onShelfTab else {
            h.player.pause(); h.player.replaceCurrentItem(with: nil); return
        }
        cancel()
        let p = h.player
        p.isMuted = wasMuted
        p.preventsDisplaySleepDuringVideoPlayback = false
        loopObs = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: h.item, queue: .main) { [weak p] _ in
            p?.seek(to: .zero); p?.play()
        }
        loader = h.loader; output = h.output; vid = h.vid
        player = p; id = seriesID
        if UIApplication.shared.applicationState == .active, !HGRootRouter.shared.settings { p.play() }
        guardRewind(p)
    }

    /// 放手但不停（播放器已交给播放页）
    private func release() {
        gen += 1
        if let o = loopObs { NotificationCenter.default.removeObserver(o) }
        loopObs = nil
        player = nil; id = nil; vid = nil; loader = nil; output = nil
    }

    /// 交给播放页后还挂在盒面上的那块画面（同一台播放器）
    private(set) var linger: AVPlayer?
    private(set) var lingerID: String?
    func dropLinger(_ p: AVPlayer) {
        guard linger === p else { return }
        linger = nil; lingerID = nil
    }

    /// 盒面在放这部
    func isPlaying(_ seriesID: String) -> Bool { id == seriesID && player != nil }

    func cancel() {
        gen += 1
        fixTask?.cancel(); fixTask = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        if let o = loopObs { NotificationCenter.default.removeObserver(o) }
        loopObs = nil
        vid = nil; output = nil
        if player != nil || id != nil { withAnimation(.easeOut(duration: 0.25)) { player = nil; id = nil } }
        loader = nil
    }

    func pauseForSettings() {
        guard let p = player else { return }
        p.pause()
        HGTrace.log("shelf 打开设置，停在 \(String(format: "%.2f", p.currentTime().seconds))")
    }

    func resumeAfterSettings() {
        guard let p = player, HGRootRouter.shared.player == nil, HGRootRouter.shared.onShelfTab,
              UIApplication.shared.applicationState == .active else { return }
        HGTrace.log("shelf 关掉设置，接着放 \(String(format: "%.2f", p.currentTime().seconds)) rate=\(p.rate)")
        p.play()
    }

    func setMuted(_ m: Bool) {
        wasMuted = m
        player?.isMuted = m
        if !m { HGAudioSession.activate() }
    }

    func start(_ it: HGShelfItem, muted: Bool) async {
        cancel()
        let my = gen
        let local = UserDefaults.standard.bool(forKey: HGOffline.modeKey) ? HGOffline.shared.detail(it.series.id) : nil
        var fetched = local
        if fetched == nil { fetched = try? await HGAPI.detail(it.series.id) }
        guard let d = fetched, !d.episodes.isEmpty, my == gen, !Task.isCancelled else { return }
        var (idx, at) = Self.startPoint(it, detail: d)
        if local != nil, let j = HGOffline.firstDownloaded(d.episodes, from: idx), j != idx { idx = j; at = 0 }
        guard let playable = try? await HGMediaCache.shared.stream(for: d.episodes[idx].vid), my == gen, !Task.isCancelled else { return }
        let asset: AVURLAsset
        switch playable {
        case .file(let url): asset = AVURLAsset(url: url); loader = nil
        case .stream(let job): let l = HGStreamLoader(job); loader = l; asset = l.makeAsset()
        }
        let item = AVPlayerItem(asset: asset)
        // 和播放页同一套：挂好取帧输出，点进去时这台播放器原样交过去
        let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(out)
        item.audioTimePitchAlgorithm = .timeDomain
        let p = AVPlayer(playerItem: item)
        p.isMuted = muted
        wasMuted = muted
        if !muted { HGAudioSession.activate() }
        p.preventsDisplaySleepDuringVideoPlayback = false
        if at > 3 { await p.seek(to: CMTime(seconds: at, preferredTimescale: 600)) }
        guard my == gen, !Task.isCancelled else { return }
        // 加载途中已经退到后台：别在后台出声
        guard UIApplication.shared.applicationState == .active else { return }
        // 已经点进播放页了：盒面别再出声
        guard HGRootRouter.shared.player == nil else { return }
        // 放完从头再来（盒面上一直有画面）
        loopObs = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak p] _ in
            p?.seek(to: .zero); p?.play()
        }
        // 加载途中打开了设置：先备好不出声，关掉设置再放
        if !HGRootRouter.shared.settings { p.play() }
        player = p; id = it.id; vid = d.episodes[idx].vid; output = out
    }
}

/// 盒面上的视频：首帧出来才淡入，没出来前露的还是封面
struct HGShelfVideo: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> PlayerView { let v = PlayerView(); v.isUserInteractionEnabled = false; v.attach(player); return v }
    func updateUIView(_ v: PlayerView, context: Context) { v.attach(player) }

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        private var ready: NSKeyValueObservation?
        func attach(_ p: AVPlayer) {
            guard playerLayer.player !== p else { return }
            playerLayer.videoGravity = .resizeAspectFill
            playerLayer.player = p
            alpha = 0
            ready = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] l, _ in
                guard l.isReadyForDisplay else { return }
                // 从播放页接回来正在放的：直接显示，不慢慢淡入
                DispatchQueue.main.async {
                    guard let self else { return }
                    let quick = l.player?.timeControlStatus == .playing
                    UIView.animate(withDuration: quick ? 0.1 : 0.6) { self.alpha = 1 }
                }
            }
        }
    }
}

/// 片名字体 / 金色（跟音多歌词同一套：马善政毛笔 + 暖金）
enum HGShelfFont {
    private static let registered: Bool = {
        guard let url = Bundle.main.url(forResource: "MaShanZheng-Regular", withExtension: "ttf") else { return false }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        return true
    }()
    static func brush(_ size: CGFloat) -> Font {
        _ = registered
        return .custom("MaShanZheng-Regular", size: size)
    }
    static let gold = LinearGradient(colors: [Color(red: 1, green: 0.92, blue: 0.72), Color(red: 1, green: 0.86, blue: 0.6),
                                              Color(red: 0.9, green: 0.72, blue: 0.42)],
                                     startPoint: .top, endPoint: .bottom)
    static func count(_ n: Int) -> String {
        let d = Double(n)
        if d >= 1e8 { return String(format: d >= 1e9 ? "%.0f亿" : "%.1f亿", d / 1e8).replacingOccurrences(of: ".0亿", with: "亿") }
        if d >= 1e4 { return String(format: d >= 1e6 ? "%.0f万" : "%.1f万", d / 1e4).replacingOccurrences(of: ".0万", with: "万") }
        return "\(n)"
    }
}

// MARK: - 台面上那排盒子（position 可动画：松手后整排平滑滑到位）

struct HGShelfStage: View, Animatable {
    var position: CGFloat
    let items: [HGShelfItem]
    let geo: HGShelfGeometry
    /// 停稳后中间那盒上自动放的片段（只给这一盒）
    var video: AVPlayer? = nil
    var videoID: String? = nil

    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        let g = geo
        let _ = HGShelfHaptics.shared.pass(Int(position.rounded()))
        ZStack(alignment: .topLeading) {
            ForEach(Array(g.visible(position, count: items.count)), id: \.self) { i in
                let d = CGFloat(i) - position
                let it = items[i]
                let clip = it.id == videoID ? video : nil
                ZStack(alignment: .topLeading) {
                    HGShelfCover(url: it.series.coverURL, w: g.w, h: g.h, dim: g.dimming(d), video: clip)
                        .projectionEffect(ProjectionTransform(g.transform(d)))
                    if g.spineFacing(d) > 0.035 {
                        HGShelfSpine(url: it.series.coverURL, title: it.series.series_title, t: g.thickness, h: g.h)
                            .overlay(Color.black.opacity(0.32 * Double(1 - g.spineFacing(d))))
                            .projectionEffect(ProjectionTransform(g.spineTransform(d)))
                    }
                }
                .frame(width: g.w, height: g.h, alignment: .topLeading)
                // 黑玻璃台面上的倒影：同样的变形上下翻过来贴在下沿，越往下越淡
                .background(alignment: .bottom) {
                    HGShelfCover(url: it.series.coverURL, w: g.w, h: g.h, dim: g.dimming(d), video: clip)
                        .projectionEffect(ProjectionTransform(g.transform(d)))
                        .frame(width: g.w, height: g.h, alignment: .topLeading)
                        .scaleEffect(x: 1, y: -1)
                        .mask(alignment: .top) {
                            LinearGradient(stops: [.init(color: .black.opacity(0.5), location: 0),
                                                   .init(color: .black.opacity(0.22), location: 0.12),
                                                   .init(color: .black.opacity(0.06), location: 0.22),
                                                   .init(color: .clear, location: HGShelfGeometry.reflection)],
                                           startPoint: .top, endPoint: .bottom)
                                .frame(width: g.w * 8, height: g.h)
                        }
                        .offset(y: g.h + 1)
                }
                .offset(x: g.center.x - g.w / 2 + g.x(d), y: g.center.y - g.h / 2)
                .zIndex(-Double(abs(d)) + Double(d) * 1e-4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(it.series.series_title)
                .accessibilityIdentifier("hg.shelf.box")
            }
        }
    }
}

/// 盒子正面：封面铺满 + 影碟盒的塑料感（左侧铰链条、斜向覆膜反光、细边）
struct HGShelfCover: View {
    let url: URL?
    let w: CGFloat
    let h: CGFloat
    var dim: Double = 0
    var video: AVPlayer? = nil

    var body: some View {
        ZStack(alignment: .leading) {
            HGCachedImage(url: url) {
                Rectangle().fill(Color(white: 0.16)).overlay(Image(systemName: "film").foregroundStyle(.white.opacity(0.3)))
            }
            .frame(width: w, height: h)
            .clipped()
            // 片段：首帧出来才淡入，盖在封面上；盒子的铰链 / 覆膜反光照样压在视频上面
            if let video {
                HGShelfVideo(player: video).frame(width: w, height: h).clipped().allowsHitTesting(false)
            }
            // 铰链条：盒子左边一道压暗 + 一条高光
            LinearGradient(colors: [.black.opacity(0.45), .white.opacity(0.10), .black.opacity(0.12), .clear],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: w * 0.075)
            // 覆膜反光：左上一道斜光
            LinearGradient(stops: [.init(color: .white.opacity(0.20), location: 0),
                                   .init(color: .white.opacity(0.04), location: 0.35),
                                   .init(color: .clear, location: 0.5),
                                   .init(color: .black.opacity(0.12), location: 1)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Color.black.opacity(dim)
        }
        .frame(width: w, height: h)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 0.7))
        .shadow(color: .black.opacity(0.45), radius: 10, y: 6)
    }
}

/// 书脊：封面拉伸压暗当底色，竖排剧名，两条棱一亮一暗
struct HGShelfSpine: View {
    let url: URL?
    let title: String
    let t: CGFloat
    let h: CGFloat

    var body: some View {
        ZStack {
            HGCachedImage(url: url) { Color(white: 0.3) }
                .frame(width: t, height: h)
                .blur(radius: 2)
                .clipped()
            Color.black.opacity(0.45)
            Text(title)
                .font(.system(size: max(6, t * 0.5), weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
                .fixedSize()
                .frame(width: h - t * 2, alignment: .leading)
                .rotationEffect(.degrees(90))
                .frame(width: t, height: h - t * 2)
            HStack(spacing: 0) {
                Color.white.opacity(0.18).frame(width: 0.7)
                Spacer(minLength: 0)
                Color.black.opacity(0.4).frame(width: 0.7)
            }
        }
        .frame(width: t, height: h)
        .clipped()
    }
}

/// 翻盒子的震动：每过一盒一下短促的 rigid
@MainActor
final class HGShelfHaptics {
    static let shared = HGShelfHaptics()
    private let gen = UIImpactFeedbackGenerator(style: .rigid)
    /// 换分类时的一下
    func tick() { gen.impactOccurred(intensity: 0.7) }
    private var last: Int?
    private var lastAt: CFTimeInterval = 0

    func pass(_ index: Int) {
        guard let prev = last else { last = index; gen.prepare(); return }
        guard index != prev else { return }
        last = index
        let now = CACurrentMediaTime()
        guard now - lastAt > 0.033 else { return }
        lastAt = now
        gen.impactOccurred(intensity: 0.9)
        gen.prepare()
    }
}
