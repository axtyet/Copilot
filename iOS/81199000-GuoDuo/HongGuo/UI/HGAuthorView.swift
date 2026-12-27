import SwiftUI

/// 作者（出品方）/ 演员主页：头像、粉丝、关注，下面是全部作品（滚到底自动翻页）
struct HGAuthorScreen: View {
    let author: HGAuthor
    /// 从播放页一路点进来的：点播放交回播放页换剧，不再叠一个播放页
    var onPlay: ((HGPlayerRequest) -> Void)? = nil
    @State private var profile: HGAuthorProfile?
    @State private var items: [HGSeries] = []
    @State private var cursor = ""
    @State private var hasMore = true
    @State private var loading = false
    @State private var error: String?
    @State private var openSeries: HGSeries?
    private let grid = [GridItem(.adaptive(minimum: 104), spacing: 10, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                Text(!hasMore && !items.isEmpty ? "作品 \(items.count)" : "作品").font(.headline).foregroundStyle(HGTheme.textPrimary)
                LazyVGrid(columns: grid, spacing: 14) {
                    ForEach(items) { s in
                        Button { openSeries = s } label: { HGSeriesCard(series: s) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("hg.author.work")
                            .onAppear { if s.id == items.last?.id { Task { await load() } } }
                    }
                }
                if loading { ProgressView().frame(maxWidth: .infinity).padding() }
                if let error { HGErrorView(message: error) { Task { await load() } } }
                if items.isEmpty, !hasMore, error == nil {
                    Text("暂时没有作品").font(.footnote).foregroundStyle(HGTheme.textTertiary).frame(maxWidth: .infinity).padding(.top, 30)
                }
            }
            .padding()
        }
        .background(HGTheme.background)
        .navigationTitle(author.name).navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.visible, for: .navigationBar)
        .task { if profile == nil { await refresh() } }
        .task { if items.isEmpty { await load() } }
        .navigationDestination(item: $openSeries) { HGDetailView(series: $0, onPlay: onPlay, fromAuthor: author.id) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                HGCachedImage(url: avatarURL) { Circle().fill(HGTheme.surfaceHigh) }
                    .frame(width: 68, height: 68).clipShape(Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(author.name).font(.title3.weight(.semibold)).foregroundStyle(HGTheme.textPrimary).lineLimit(2)
                    if let p = profile {
                        Text("\(Self.count(p.fans)) 粉丝 · \(Self.count(p.likes)) 获赞").font(.footnote).foregroundStyle(HGTheme.textSecondary)
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                }
                Spacer(minLength: 8)
                HGFollowButton(id: author.id, name: author.name, size: .large) { Task { await refresh() } }
            }
            if let t = profile?.intro, !t.isEmpty {
                Text(t).font(.footnote).foregroundStyle(HGTheme.textSecondary).lineSpacing(3)
            }
        }
    }

    private var avatarURL: URL? {
        let s = (author.avatar ?? "").isEmpty ? (profile?.avatar ?? "") : (author.avatar ?? "")
        return s.isEmpty ? nil : URL(string: s)
    }

    private static func count(_ n: Int) -> String {
        n >= 100_000_000 ? String(format: "%.1f亿", Double(n) / 1e8) : n >= 10_000 ? String(format: "%.1f万", Double(n) / 1e4) : "\(n)"
    }

    private func refresh() async {
        do {
            let p = try await HGAPI.authorProfile(author.id)
            profile = p
            if let on = p.followed { HGFollowStore.shared.set(author.id, on) }
        } catch { HGTrace.log("author 资料：\(error.localizedDescription)") }
    }

    private func load() async {
        guard !loading, hasMore else { return }
        loading = true; error = nil
        defer { loading = false }
        do {
            // 整页都是重复的就接着翻，最多 3 页
            for n in 0..<3 {
                let r = try await HGAPI.authorWorks(author.id, cursor: cursor)
                cursor = r.cursor; hasMore = r.hasMore
                let seen = Set(items.map(\.id))
                let fresh = r.results.filter { !seen.contains($0.id) }
                items += fresh
                if !fresh.isEmpty || !hasMore { break }
                if n == 2 { hasMore = false }
            }
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }
}
