import SwiftUI

/// 给浮在上面的导航胶囊让位：横屏让出一侧，竖屏在底部留空
struct HGVodNavInset: ViewModifier {
    @AppStorage(HGNavMetrics.leftKey) private var left = false
    @State private var wide = false
    func body(content: Content) -> some View {
        let window = left ? HGNavPlacement.windowInsets.left : HGNavPlacement.windowInsets.right
        content
            .contentMargins(left ? .leading : .trailing, wide ? max(0, HGNavPlacement.reserve(left: left) - window) : 0, for: .scrollContent)
            .contentMargins(.bottom, wide ? 0 : 90, for: .scrollContent)
            .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height } action: { wide = $0 }
    }
}

/// 影视接口的全部影片：分类 + 搜索
struct HGVodBrowser: View {
    let site: HGVodSite
    @State private var kind = ""
    @State private var search = ""
    @State private var items: [HGVodItem] = []
    @State private var page = 0
    @State private var pages = 1
    @State private var loading = false
    @State private var error: String?
    @State private var generation = 0
    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 12, alignment: .top)]

    var body: some View {
        ScrollView {
            if search.isEmpty, !site.kinds.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) { chip(site.firstKind, ""); ForEach(site.kinds) { chip($0.name, $0.id) } }.padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden).padding(.top, 8)
            }
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(items) { i in
                    NavigationLink { HGVodDetail(item: i) } label: { card(i) }.buttonStyle(.plain)
                        .accessibilityIdentifier("hg.vod.item")
                        .onAppear { if i.id == items.last?.id { Task { await more() } } }
                }
            }
            .padding(16)
            if let error { HGErrorView(message: error) { Task { await more() } } }
            else if loading { ProgressView().padding() }
            else if items.isEmpty { Text("没有找到影片").font(.footnote).foregroundStyle(HGTheme.textTertiary).padding(.top, 60) }
        }
        .modifier(HGVodNavInset())
        .background(HGTheme.background)
        .navigationTitle(site.name).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "搜片名")
        .task(id: "\(kind)|\(search)") {
            if !search.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
            guard !Task.isCancelled else { return }
            generation += 1; items = []; page = 0; pages = 1; loading = false
            await more()
        }
    }

    private func chip(_ t: String, _ v: String) -> some View {
        let on = kind == v
        return Button { kind = v } label: {
            Text(t).font(.caption).padding(.horizontal, 12).frame(height: 30)
                .background(on ? HGTheme.accent.opacity(0.2) : HGTheme.surfaceHigh, in: Capsule())
                .foregroundStyle(on ? HGTheme.accent : HGTheme.textSecondary)
        }
        .buttonStyle(.plain)
    }
    private func card(_ i: HGVodItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HGCover(url: i.cover).allowsHitTesting(false)
            Text(i.title).font(.footnote).foregroundStyle(HGTheme.textPrimary).lineLimit(2)
            if !i.subtitle.isEmpty { Text(i.subtitle).font(.caption2).foregroundStyle(HGTheme.textTertiary).lineLimit(1) }
        }
        .contentShape(Rectangle())
    }
    private func more() async {
        guard !loading, page < pages else { return }
        let g = generation
        loading = true; error = nil
        do {
            let p = try await HGVodAPI.list(site, kind: search.isEmpty ? kind : nil, page: page + 1, search: search)
            guard g == generation else { return }
            let have = Set(items.map(\.id))
            items += p.items.filter { !have.contains($0.id) }
            page += 1; pages = p.items.isEmpty ? page : p.pages
        } catch { if g == generation, !Task.isCancelled { self.error = error.localizedDescription } }
        if g == generation { loading = false }
    }
}

/// 一部片：线路 + 选集
struct HGVodDetail: View {
    @State var item: HGVodItem
    @State private var store = HGVodStore.shared
    @State private var line = ""
    @State private var error: String?
    @State private var note: String?

    private var current: HGVodLine? { item.lines.first { $0.name == line } ?? item.lines.first }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 14) {
                    HGCover(url: item.cover).frame(width: 112)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.title).font(.title3.bold()).foregroundStyle(HGTheme.textPrimary)
                        Text([item.kind, item.subtitle].filter { !$0.isEmpty }.joined(separator: " · ")).font(.footnote).foregroundStyle(HGTheme.textSecondary)
                    }
                }
                if let l = current {
                    let seen = store.seen[item.id]
                    let ep = min(seen?.episode ?? 0, l.episodes.count - 1)
                    Button { play(l, ep) } label: {
                        Label(seen == nil ? "播放" : l.episodes.count > 1 ? "继续看 \(l.episodes[ep].name)" : "继续播放", systemImage: "play.fill")
                            .font(.headline).frame(maxWidth: .infinity).frame(height: 46)
                    }
                    .buttonStyle(.borderedProminent).tint(HGTheme.accent).accessibilityIdentifier("hg.vod.play")
                    if item.lines.count > 1 {
                        Picker("线路", selection: Binding(get: { l.name }, set: { line = $0 })) { ForEach(item.lines, id: \.name) { Text($0.name).tag($0.name) } }
                            .pickerStyle(.menu).tint(HGTheme.textSecondary)
                    }
                    if l.episodes.count > 1 {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                            ForEach(Array(l.episodes.enumerated()), id: \.offset) { i, e in
                                Button { play(l, i) } label: {
                                    Text(e.name).font(.footnote).lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 6)
                                        .frame(maxWidth: .infinity).frame(height: 40)
                                        .foregroundStyle(seen?.episode == i ? HGTheme.accent : HGTheme.textPrimary)
                                        .background(HGTheme.surfaceHigh, in: RoundedRectangle(cornerRadius: HGTheme.radiusSmall, style: .continuous))
                                }
                                .buttonStyle(.plain).accessibilityIdentifier("hg.vod.episode")
                            }
                        }
                    }
                } else if let error { HGErrorView(message: error) { Task { await load() } } }
                else { ProgressView().frame(maxWidth: .infinity) }
                if !item.blurb.isEmpty { Text(item.blurb).font(.footnote).foregroundStyle(HGTheme.textSecondary) }
            }
            .padding(16)
        }
        .modifier(HGVodNavInset())
        .background(HGTheme.background)
        .navigationTitle(item.title).navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.visible, for: .navigationBar)
        .task { await load() }
        .alert("放不了", isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) { Button("好") {} } message: { Text(note ?? "") }
    }
    private func play(_ l: HGVodLine, _ i: Int) { HGExternalPlayback.vod(item, line: l, episode: i) }
    private func load() async {
        error = nil
        if item.lines.isEmpty {
            guard let s = store.site(item.site) else { error = "这个片源已经删除"; return }
            do { item = try await HGVodAPI.detail(item, site: s) } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        if line.isEmpty { line = store.seen[item.id]?.line ?? "" }
    }
}
