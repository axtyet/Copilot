import SwiftUI

/// 专辑架上来自「我的片源」的一盒
enum HGShelfExternal: Hashable { case vod(HGVodItem), nas(HGJellyfinItem) }

/// 底部胶囊里的一组分类：果多自己的、NAS、每个影视接口各一组
struct HGShelfGroup: Identifiable, Hashable {
    let id: String
    let title: String
    let categories: [HGShelfCategory]
}

/// 「我的片源」在首页专辑架上的分类和片单
@MainActor @Observable final class HGShelfSources {
    static let shared = HGShelfSources()
    /// 放到首页的 NAS 影库，每个影库一组；题材一起存下来，开 App 时不用等 NAS 回应
    struct Library: Codable, Hashable, Identifiable { var id: String; var name: String; var genres: [String] = [] }
    private static let key = "hg.shelf.nas.libraries.v2", oldKey = "hg.shelf.nas.library"
    private(set) var libraries: [Library] = []
    /// 连上 NAS 后还没挑过影库
    private(set) var needsChoice = true

    private struct Shelf { var items: [HGShelfItem] = []; var next = 0; var more = true }
    private var shelves: [String: Shelf] = [:]
    private var errors: [String: String] = [:]
    @ObservationIgnored private var loading = Set<String>()
    @ObservationIgnored private var refreshed = Set<String>()

    private init() {
        let d = UserDefaults.standard
        if let x = d.data(forKey: Self.key), let l = try? JSONDecoder().decode([Library].self, from: x) { libraries = l; needsChoice = false }
        else if let old = d.string(forKey: Self.oldKey), !old.isEmpty { libraries = [Library(id: old, name: "NAS")] }
    }

    func choose(_ l: [Library]) {
        libraries = l.map { n in Library(id: n.id, name: n.name, genres: libraries.first { $0.id == n.id }?.genres ?? []) }
        needsChoice = false; refreshed = []; save()
    }
    /// 断开 NAS：影库和片单都清掉，下次连上重新挑
    func forgetNAS() {
        libraries = []; needsChoice = true; refreshed = []
        for k in Set(shelves.keys).union(errors.keys) where k.hasPrefix("nas|") { shelves[k] = nil; errors[k] = nil }
        UserDefaults.standard.removeObject(forKey: Self.key); UserDefaults.standard.removeObject(forKey: Self.oldKey)
    }
    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(libraries), forKey: Self.key) }

    func groups() -> [HGShelfGroup] {
        var out: [HGShelfGroup] = []
        if HGJellyfin.shared.account != nil {
            for l in libraries {
                out.append(HGShelfGroup(id: "nas|\(l.id)", title: l.name, categories: [HGShelfCategory(id: "nas|\(l.id)|", title: "最近加入", icon: "externaldrive", kind: .nas(library: l.id, genre: ""))]
                    + l.genres.map { HGShelfCategory(id: "nas|\(l.id)|\($0)", title: $0, icon: "film", kind: .nas(library: l.id, genre: $0)) }))
            }
        }
        for s in HGVodStore.shared.sites where s.problem == nil {
            // 电影类排前面，其余保持片源原来的顺序
            let movie = s.kinds.filter { $0.name.hasSuffix("片") || $0.name.contains("电影") }
            let rest = s.kinds.filter { !movie.contains($0) }
            out.append(HGShelfGroup(id: s.id, title: s.name, categories: [HGShelfCategory(id: "vod|\(s.id)|", title: s.firstKind, icon: "sparkles", kind: .vod(site: s.id, type: ""))]
                + (movie + rest).map { HGShelfCategory(id: "vod|\(s.id)|\($0.id)", title: $0.name, icon: movie.contains($0) ? "film" : "tv", kind: .vod(site: s.id, type: $0.id)) }))
        }
        return out
    }

    func items(_ c: HGShelfCategory) -> [HGShelfItem]? { shelves[c.id]?.items ?? (errors[c.id] == nil ? nil : []) }
    func error(_ c: HGShelfCategory) -> String? { errors[c.id] }

    /// 每次打开 App 更新一遍各影库的题材
    func loadGenres() async {
        guard HGJellyfin.shared.account != nil else { return }
        for id in libraries.map(\.id) where !refreshed.contains(id) {
            guard let g = try? await HGJellyfin.shared.genres(in: id), let i = libraries.firstIndex(where: { $0.id == id }) else { continue }
            refreshed.insert(id)
            if libraries[i].genres != g { libraries[i].genres = g; if !needsChoice { save() } }
        }
    }

    func load(_ c: HGShelfCategory) async {
        if shelves[c.id] == nil { await more(c) }
    }
    func retry(_ c: HGShelfCategory) async { errors[c.id] = nil; shelves[c.id] = nil; await more(c) }

    func more(_ c: HGShelfCategory) async {
        var s = shelves[c.id] ?? Shelf()
        guard s.more, loading.insert(c.id).inserted else { return }
        defer { loading.remove(c.id) }
        do {
            var fresh: [HGShelfItem] = []
            switch c.kind {
            case let .vod(site, type):
                guard let v = HGVodStore.shared.site(site) else { return }
                let p = try await HGVodAPI.list(v, kind: type, page: s.next + 1)
                fresh = p.items.map(Self.box)
                s.next += 1; s.more = !p.items.isEmpty && s.next < p.pages
            case let .nas(library, genre):
                let p = try await HGJellyfin.shared.items(in: library, start: s.next, genre: genre)
                guard libraries.contains(where: { $0.id == library }) else { return }
                fresh = p.Items.map(Self.box)
                s.next += p.Items.count; s.more = !p.Items.isEmpty && s.next < (p.TotalRecordCount ?? 0)
            default: return
            }
            let have = Set(s.items.map(\.id))
            s.items += fresh.filter { !have.contains($0.id) }
            shelves[c.id] = s; errors[c.id] = nil
        } catch is CancellationError {} catch let e as URLError where e.code == .cancelled {} catch {
            // 已经有片了，翻页失败就留着原来的
            if s.items.isEmpty { errors[c.id] = error.localizedDescription }
        }
    }

    private static func box(_ v: HGVodItem) -> HGShelfItem {
        let s = HGSeries(series_id: v.id, series_title: v.title, cover: v.cover?.absoluteString, description: v.blurb)
        return HGShelfItem(series: s, subtitle: v.subtitle.isEmpty ? v.kind : v.subtitle, external: .vod(v))
    }
    private static func box(_ i: HGJellyfinItem) -> HGShelfItem {
        let s = HGSeries(series_id: "nas:\(i.Id)", series_title: i.title, cover: HGJellyfin.shared.poster(i)?.absoluteString, description: i.Overview)
        let rate = i.CommunityRating.map { String(format: "%.1f 分", $0) }
        return HGShelfItem(series: s, subtitle: [i.subtitle, rate].compactMap { $0 }.joined(separator: " · "), external: .nas(i))
    }
}
