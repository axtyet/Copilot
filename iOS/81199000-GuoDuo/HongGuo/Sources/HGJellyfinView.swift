import SwiftUI

/// 连接 Jellyfin：快速连接（不用在手机上输密码）/ 用户名密码
struct HGJellyfinLogin: View {
    enum Mode: String, CaseIterable { case quick = "快速连接", password = "密码登录" }
    @Environment(\.dismiss) private var dismiss
    @State private var nas = HGJellyfin.shared
    @State private var mode: Mode = .quick
    @AppStorage("hg.jellyfin.address") private var address = ""
    @State private var user = ""
    @State private var password = ""
    @State private var busy = false
    @State private var code: String?
    @State private var message: String?
    @State private var polling: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    TextField("NAS 地址，例如 192.168.1.10:8096", text: $address).keyboardType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .padding(.horizontal, 14).frame(height: 46)
                        .background(HGTheme.surfaceHigh, in: RoundedRectangle(cornerRadius: HGTheme.radius, style: .continuous))
                        .accessibilityIdentifier("hg.nas.address")
                    Picker("登录方式", selection: $mode) { ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                    if mode == .password {
                        Group {
                            TextField("用户名", text: $user).textContentType(.username)
                            SecureField("密码", text: $password).textContentType(.password)
                        }
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .padding(.horizontal, 14).frame(height: 46)
                        .background(HGTheme.surfaceHigh, in: RoundedRectangle(cornerRadius: HGTheme.radius, style: .continuous))
                    } else if let code {
                        VStack(spacing: 8) {
                            Text(code).font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit()).foregroundStyle(HGTheme.textPrimary)
                                .accessibilityIdentifier("hg.nas.code")
                            Text("在已登录的 Jellyfin 网页或 App 里，点右上角头像 → 快速连接，输入这个数字。批准后这里自动登录。")
                                .font(.footnote).foregroundStyle(HGTheme.textSecondary).multilineTextAlignment(.center)
                        }
                        .padding(.vertical, 12)
                    }
                    Button { Task { await start() } } label: {
                        Group { if busy { ProgressView() } else { Text(mode == .password ? "登录" : code == nil ? "获取连接码" : "换一个连接码") } }
                            .font(.headline).frame(maxWidth: .infinity).frame(height: 46)
                    }
                    .buttonStyle(.borderedProminent).tint(HGTheme.accent)
                    .disabled(busy || address.isEmpty || (mode == .password && user.isEmpty))
                    .accessibilityIdentifier("hg.nas.submit")
                    if let message { Text(message).font(.footnote).foregroundStyle(HGTheme.textSecondary).multilineTextAlignment(.center) }
                    Text("密码不会保存，只在本机留下 Jellyfin 发的登录凭证。").font(.caption2).foregroundStyle(HGTheme.textTertiary)
                }
                .padding(20)
            }
            .navigationTitle("连接 NAS").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .onChange(of: mode) { polling?.cancel(); code = nil; message = nil }
            .onDisappear { polling?.cancel() }
        }
    }

    private func start() async {
        polling?.cancel(); busy = true; message = nil; code = nil
        defer { busy = false }
        do {
            if mode == .password { try await nas.signIn(address, user: user, password: password); dismiss(); return }
            let s = try await nas.quickStart(address)
            code = s.quick.Code
            polling = Task {
                for _ in 0..<150 {
                    try? await Task.sleep(for: .seconds(2))
                    if Task.isCancelled { return }
                    do { if try await nas.quickPoll(s) { dismiss(); return } }
                    catch HGJellyfinError.http { break }
                    catch { continue }
                }
                if !Task.isCancelled { code = nil; message = "连接码已过期，请重新获取" }
            }
        } catch { message = error.localizedDescription }
    }
}

private let posterColumns = [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 12, alignment: .top)]

struct HGJellyfinHome: View {
    @State private var nas = HGJellyfin.shared
    @State private var libraries: [HGJellyfinItem] = []
    @State private var resume: [HGJellyfinItem] = []
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let error { HGErrorView(message: error) { Task { await load() } } }
                if !resume.isEmpty {
                    Text("继续观看").font(.headline).foregroundStyle(HGTheme.textPrimary).padding(.horizontal, 16)
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) { ForEach(resume) { i in HGPosterCell(item: i) { Task { await load() } }.frame(width: 110) } }
                            .padding(.horizontal, 16)
                    }
                    .scrollIndicators(.hidden)
                }
                if !libraries.isEmpty {
                    Text("影库").font(.headline).foregroundStyle(HGTheme.textPrimary).padding(.horizontal, 16)
                    VStack(spacing: 0) {
                        NavigationLink { HGJellyfinGrid(library: nil, title: "全部影片") } label: { libraryRow("全部影片", "square.grid.2x2") }
                            .accessibilityIdentifier("hg.nas.all")
                        ForEach(libraries) { l in
                            Divider().padding(.leading, 52)
                            NavigationLink { HGJellyfinGrid(library: l.Id, title: l.title) } label: { libraryRow(l.title, l.CollectionType == "tvshows" ? "tv" : "film") }
                                .accessibilityIdentifier("hg.nas.library")
                        }
                    }
                    .background(HGTheme.surface, in: RoundedRectangle(cornerRadius: HGTheme.radius + 4, style: .continuous))
                    .padding(.horizontal, 16)
                } else if !loaded { ProgressView().frame(maxWidth: .infinity).padding(.top, 80) }
            }
            .padding(.vertical, 16)
        }
        .background(HGTheme.background)
        .navigationTitle(nas.account?.server ?? "NAS").navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func libraryRow(_ t: String, _ icon: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).frame(width: 24).foregroundStyle(HGTheme.textSecondary)
            Text(t).foregroundStyle(HGTheme.textPrimary)
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(HGTheme.textTertiary)
        }
        .padding(.horizontal, 14).frame(height: 50).contentShape(Rectangle())
    }

    private func load() async {
        error = nil
        do { libraries = try await nas.libraries(); resume = (try? await nas.resume()) ?? [] }
        catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        loaded = true
    }
}

struct HGJellyfinGrid: View {
    let library: String?
    let title: String
    @State private var items: [HGJellyfinItem] = []
    @State private var total = Int.max
    @State private var search = ""
    @AppStorage("hg.jellyfin.byName") private var byName = false
    @State private var error: String?
    @State private var loading = false
    @State private var generation = 0

    var body: some View {
        ScrollView {
            LazyVGrid(columns: posterColumns, spacing: 18) {
                ForEach(items) { i in
                    HGPosterCell(item: i) {}
                        .onAppear { if i.id == items.last?.id { Task { await more() } } }
                }
            }
            .padding(16)
            if let error { HGErrorView(message: error) { Task { await more() } } }
            else if loading { ProgressView().padding() }
            else if items.isEmpty { Text("没有找到影片").font(.footnote).foregroundStyle(HGTheme.textTertiary).padding(.top, 60) }
        }
        .background(HGTheme.background)
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "搜片名")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("排序", systemImage: "arrow.up.arrow.down") {
                    Picker("排序", selection: $byName) { Text("最近加入").tag(false); Text("按名称").tag(true) }
                }
            }
        }
        .task(id: "\(search)|\(byName)") {
            if !search.isEmpty { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            generation += 1; items = []; total = .max; loading = false
            await more()
        }
    }

    private func more() async {
        guard !loading, items.count < total else { return }
        let g = generation
        loading = true; error = nil
        do {
            let p = try await HGJellyfin.shared.items(in: library, search: search, byName: byName, start: items.count)
            guard g == generation else { return }
            let have = Set(items.map(\.id))
            items += p.Items.filter { !have.contains($0.id) }
            total = p.Items.isEmpty ? items.count : (p.TotalRecordCount ?? items.count)
        } catch { if g == generation, !Task.isCancelled { self.error = error.localizedDescription } }
        if g == generation { loading = false }
    }
}

/// 一格海报：电影点了就放，剧集进分集页
struct HGPosterCell: View {
    let item: HGJellyfinItem
    let closed: () -> Void

    var body: some View {
        if item.isSeries {
            NavigationLink { HGJellyfinEpisodes(series: item) } label: { card }.buttonStyle(.plain)
        } else {
            Button { play() } label: { card }.buttonStyle(.plain).accessibilityIdentifier("hg.nas.item")
        }
    }

    private func play() {
        HGExternalPlayback.nas(item, onClose: closed)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 横图铺满时会超出格子，不关掉的话点击范围会盖到隔壁那部
            HGCover(url: HGJellyfin.shared.poster(item)).allowsHitTesting(false)
                .overlay(alignment: .bottom) {
                    if item.position > 0, item.duration > 0 {
                        ProgressView(value: min(1, item.position / item.duration)).tint(HGTheme.accent).padding(6)
                    }
                }
            Text(item.title).font(.footnote).foregroundStyle(HGTheme.textPrimary).lineLimit(2)
            if let s = item.subtitle { Text(s).font(.caption2).foregroundStyle(HGTheme.textTertiary).lineLimit(1) }
        }
        .contentShape(Rectangle())
    }
}

struct HGJellyfinEpisodes: View {
    let series: HGJellyfinItem
    @State private var episodes: [HGJellyfinItem] = []
    @State private var error: String?
    private var seasons: [Int] { Array(Set(episodes.map { $0.ParentIndexNumber ?? 1 })).sorted() }

    var body: some View {
        List {
            if let error { HGErrorView(message: error) { Task { await load() } }.listRowBackground(Color.clear) }
            ForEach(seasons, id: \.self) { n in
                Section(n == 0 ? "特别篇" : "第 \(n) 季") {
                    ForEach(episodes.filter { ($0.ParentIndexNumber ?? 1) == n }) { e in
                        Button { HGExternalPlayback.nas(e, in: episodes, title: series.title, onClose: { Task { await load() } }) } label: {
                            HStack {
                                Text("\(e.IndexNumber.map { "\($0). " } ?? "")\(e.title)").foregroundStyle(e.UserData?.Played == true ? HGTheme.watchedText : HGTheme.textPrimary)
                                Spacer()
                                if e.position > 0, e.duration > 0 { Text("看到 \(Int(e.position / e.duration * 100))%").font(.caption).foregroundStyle(HGTheme.textTertiary) }
                            }
                        }
                    }
                }
                .listRowBackground(HGTheme.groupedRow)
            }
        }
        .scrollContentBackground(.hidden).background(HGTheme.groupedBackground)
        .overlay { if episodes.isEmpty && error == nil { ProgressView() } }
        .navigationTitle(series.title).navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }
    private func load() async {
        error = nil
        do { episodes = try await HGJellyfin.shared.episodes(series.Id) } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}
