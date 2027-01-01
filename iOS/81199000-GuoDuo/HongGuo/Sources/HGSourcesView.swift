import SwiftUI

/// 我的 → 我的片源：自己添加的直播源 + 家里 NAS 的影库。果多不自带、不推荐任何源。
struct HGSourcesScreen: View {
    @State private var live = HGLiveStore.shared
    @State private var nas = HGJellyfin.shared
    @State private var adding = false
    @State private var connecting = false
    @State private var confirmOut = false
    @State private var vod = HGVodStore.shared
    @State private var shelf = HGShelfSources.shared
    @State private var choosing = false

    var body: some View {
        List {
            Section {
                Button { adding = true } label: {
                    Label("添加片源", systemImage: "plus").foregroundStyle(HGTheme.accent)
                }
                .accessibilityIdentifier("hg.sources.add")
            } footer: { Text("贴地址自动识别：影视接口（苹果CMS）、TVBox 配置、m3u 直播源、Jellyfin。") }
            .listRowBackground(HGTheme.groupedRow)

            if !vod.sites.isEmpty {
                Section {
                    ForEach(vod.sites) { s in
                        NavigationLink { HGVodBrowser(site: s) } label: {
                            HGSettingRow(icon: "film.stack", tint: s.problem == nil ? HGTheme.settingBlue : .red, title: s.name,
                                         subtitle: s.problem ?? "\(s.kinds.count) 个分类") { EmptyView() }
                        }
                        .swipeActions { Button("删除", role: .destructive) { vod.remove(s) } }
                        .contextMenu {
                            Button("复制链接", systemImage: "doc.on.doc") { UIPasteboard.general.string = s.api }
                            Button("删除", systemImage: "trash", role: .destructive) { vod.remove(s) }
                        }
                        .accessibilityIdentifier("hg.sources.vod")
                    }
                } header: { Text("影视") } footer: { Text("在首页「专辑」样式里点开底部分类，就能切到这些片源。左滑可以删除。") }
                .listRowBackground(HGTheme.groupedRow)
            }

            if !live.sources.isEmpty {
            Section {
                ForEach(live.sources) { s in
                    NavigationLink { HGChannelScreen(source: s) } label: {
                        HGSettingRow(icon: "dot.radiowaves.left.and.right", tint: HGTheme.settingOrange, title: s.name, subtitle: URL(string: s.url)?.host()) { EmptyView() }
                    }
                    .swipeActions { Button("删除", role: .destructive) { live.remove(s) } }
                    .contextMenu {
                        Button("复制链接", systemImage: "doc.on.doc") { UIPasteboard.general.string = s.url }
                        Button("删除", systemImage: "trash", role: .destructive) { live.remove(s) }
                    }
                    .accessibilityIdentifier("hg.sources.live")
                }
            } header: { Text("直播源") } footer: { Text("左滑可以删除。") }
            .listRowBackground(HGTheme.groupedRow)
            }

            Section {
                if let a = nas.account {
                    NavigationLink { HGJellyfinHome() } label: {
                        HGSettingRow(icon: "externaldrive.connected.to.line.below.fill", tint: HGTheme.settingBlue, title: a.server, subtitle: a.userName) { EmptyView() }
                    }
                    .accessibilityIdentifier("hg.sources.nas")
                    Button { choosing = true } label: {
                        LabeledContent("放到首页的影库", value: shelf.libraries.isEmpty ? "不放" : shelf.libraries.map(\.name).joined(separator: "、"))
                            .foregroundStyle(HGTheme.textPrimary).lineLimit(1)
                    }
                    .accessibilityIdentifier("hg.sources.nas.library")
                    Button("断开连接", role: .destructive) { confirmOut = true }
                } else {
                    Button { connecting = true } label: {
                        Label("连接 NAS（Jellyfin）", systemImage: "plus").foregroundStyle(HGTheme.accent)
                    }
                    .accessibilityIdentifier("hg.sources.connect")
                }
            } header: { Text("NAS 影库") } footer: { Text("NAS 上要先装好 Jellyfin。手机和 NAS 在同一个 Wi-Fi 下就能看。放到首页的影库，在「专辑」样式的底部分类里选。") }
            .listRowBackground(HGTheme.groupedRow)

            Section {} footer: { Text("果多不提供任何直播源和影片。请只添加你有权观看的内容，链接和登录信息只存在这台设备上。") }
        }
        .listStyle(.insetGrouped)
        .modifier(HGVodNavInset())
        .scrollContentBackground(.hidden)
        .background(HGTheme.groupedBackground)
        .tint(HGTheme.textSecondary)
        .navigationTitle("我的片源")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.visible, for: .navigationBar)
        .sheet(isPresented: $adding) { HGAddSourceSheet { connecting = true }.presentationDetents([.medium, .large]) }
        .sheet(isPresented: $connecting, onDismiss: askLibraries) { HGJellyfinLogin().presentationDetents([.large]) }
        .confirmationDialog("断开后要重新登录才能看 NAS 上的片", isPresented: $confirmOut, titleVisibility: .visible) {
            Button("断开连接", role: .destructive) { nas.signOut(); shelf.forgetNAS() }
        }
        .sheet(isPresented: $choosing) { HGLibraryPicker().presentationDetents([.medium, .large]) }
        .onAppear { askLibraries() }
    }

    /// 刚连上、还没挑过影库：直接弹出来挑
    private func askLibraries() { if nas.account != nil, shelf.needsChoice { choosing = true } }
}

/// 挑哪些 NAS 影库放到首页专辑架；第一次默认全勾上
struct HGLibraryPicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var shelf = HGShelfSources.shared
    @State private var rows: [(library: HGShelfSources.Library, count: Int)]?
    @State private var on = Set<String>()
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if let rows {
                    List {
                        Section {
                            ForEach(rows, id: \.library.id) { r in
                                Toggle(isOn: Binding(get: { on.contains(r.library.id) }, set: { if $0 { on.insert(r.library.id) } else { on.remove(r.library.id) } })) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(r.library.name).foregroundStyle(HGTheme.textPrimary)
                                        Text("\(r.count) 部").font(.caption).foregroundStyle(HGTheme.textTertiary)
                                    }
                                }
                                .tint(HGTheme.accent)
                                .accessibilityIdentifier("hg.nas.pick")
                            }
                        } footer: { Text(rows.isEmpty ? "NAS 上还没有能看的影片" : "打开的影库会出现在首页专辑架，按题材分类。不想让别人看到的，关掉就行。") }
                        .listRowBackground(HGTheme.groupedRow)
                    }
                    .listStyle(.insetGrouped).scrollContentBackground(.hidden)
                } else if let error {
                    HGErrorView(message: error) { Task { await load() } }
                } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .background(HGTheme.groupedBackground)
            .navigationTitle("放到首页的影库").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { shelf.choose((rows ?? []).map(\.library).filter { on.contains($0.id) }); dismiss() }
                        .disabled(rows == nil).accessibilityIdentifier("hg.nas.pick.done")
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        error = nil
        do {
            var out: [(library: HGShelfSources.Library, count: Int)] = []
            for l in try await HGJellyfin.shared.libraries() {
                let n = try await HGJellyfin.shared.items(in: l.Id).TotalRecordCount ?? 0
                if n > 0 { out.append((HGShelfSources.Library(id: l.Id, name: l.title), n)) }
            }
            on = shelf.needsChoice && shelf.libraries.isEmpty ? Set(out.map(\.library.id)) : Set(shelf.libraries.map(\.id))
            rows = out
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

private struct HGFieldBox: ViewModifier {
    func body(content: Content) -> some View {
        content.textInputAutocapitalization(.never).autocorrectionDisabled()
            .padding(.horizontal, 14).frame(minHeight: 46)
            .background(HGTheme.surfaceHigh, in: RoundedRectangle(cornerRadius: HGTheme.radius, style: .continuous))
    }
}

private struct HGMainButton: View {
    let title: String, busy: Bool, id: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Group { if busy { ProgressView() } else { Text(title) } }.font(.headline).frame(maxWidth: .infinity).frame(height: 46)
        }
        .buttonStyle(.borderedProminent).tint(HGTheme.accent).disabled(busy)
        .accessibilityIdentifier(id)
    }
}

/// 贴一个地址，自动认出是哪种源，试过能放才加
struct HGAddSourceSheet: View {
    let connect: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var name = ""
    @State private var busy = false
    @State private var message: String?
    @State private var done = false
    @State private var job: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    HStack(spacing: 8) {
                        TextField("粘贴片源地址", text: $url).keyboardType(.URL).accessibilityIdentifier("hg.live.url")
                        PasteButton(payloadType: String.self) { s in if let t = s.first { Task { @MainActor in url = t.trimmingCharacters(in: .whitespacesAndNewlines) } } }
                            .labelStyle(.iconOnly).buttonBorderShape(.capsule).tint(HGTheme.settingGray)
                    }
                    .modifier(HGFieldBox())
                    TextField("名称（可不填）", text: $name).modifier(HGFieldBox()).accessibilityIdentifier("hg.live.name")
                    HGMainButton(title: done ? "完成" : "识别并添加", busy: busy, id: "hg.live.save") { if done { dismiss() } else { job = Task { await save() } } }
                        .disabled(url.isEmpty)
                    if let message { Text(message).font(.footnote).foregroundStyle(HGTheme.textSecondary).multilineTextAlignment(.center).accessibilityIdentifier("hg.source.message") }
                }
                .padding(20)
            }
            .navigationTitle("添加片源").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(done ? "关闭" : "取消") { dismiss() } } }
            .onDisappear { job?.cancel() }
        }
    }

    private func save() async {
        busy = true; message = nil; defer { busy = false }
        let title = name.trimmingCharacters(in: .whitespaces)
        do {
            let hit = try await HGSourceDetector.detect(url, name: title) { message = $0 }
            try Task.checkCancellation()
            switch hit {
            case .live(let list):
                _ = try await HGLiveStore.shared.add(name: name, url: HGSourceDetector.address(url)?.absoluteString ?? url)
                message = "直播源，\(list.channels.count) 个频道，已添加"
            case .vod(let sites, let note):
                HGVodStore.shared.add(sites)
                if let p = sites.first?.problem, sites.count == 1 { message = "是影视接口，但现在用不了：\(p)。已记到列表里，不会出现在首页" }
                else { message = "影视片源，已添加 \(sites.count) 个站、\(sites.reduce(0) { $0 + $1.kinds.count }) 个分类" + (note.isEmpty ? "" : "。\(note)") }
            case .jellyfin(let base, _):
                UserDefaults.standard.set(base, forKey: "hg.jellyfin.address")
                dismiss(); try? await Task.sleep(for: .milliseconds(600)); connect()
                return
            }
            done = true
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }
}

/// 一个直播源里的频道：分组 + 搜索
struct HGChannelScreen: View {
    let source: HGLiveSource
    @State private var store = HGLiveStore.shared
    @State private var list: HGLivePlaylist?
    @State private var error: String?
    @State private var group = ""
    @State private var search = ""
    @State private var note: String?

    private var shown: [HGLiveChannel] {
        (list?.channels ?? []).filter { (group.isEmpty || $0.group == group) && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) }
    }

    var body: some View {
        Group {
            if let list {
                List {
                    if list.groups.count > 1 {
                        ScrollView(.horizontal) {
                            HStack(spacing: 8) {
                                chip("全部", "")
                                ForEach(list.groups, id: \.self) { chip($0, $0) }
                            }
                            .padding(.horizontal, 16)
                        }
                        .scrollIndicators(.hidden)
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
                    }
                    ForEach(shown) { c in row(c) }
                    Text(shown.isEmpty ? "没有符合的频道" : "\(shown.count) 个频道" + (list.skipped > 0 ? "，另有 \(list.skipped) 个格式不支持" : ""))
                        .font(.caption).foregroundStyle(HGTheme.textTertiary).frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .searchable(text: $search, prompt: "搜频道")
                .refreshable { await load(refresh: true) }
            } else if let error {
                HGErrorView(message: error) { Task { await load(refresh: true) } }
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .background(HGTheme.background)
        .navigationTitle(source.name).navigationBarTitleDisplayMode(.inline)
        .task { if list == nil { await load(refresh: false) } }
        .alert("这个台放不了", isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) { Button("好") {} } message: { Text(note ?? "") }
    }

    private func chip(_ t: String, _ value: String) -> some View {
        let on = group == value
        return Button { group = value } label: {
            Text(t).font(.caption).padding(.horizontal, 12).frame(height: 30)
                .background(on ? HGTheme.accent.opacity(0.2) : HGTheme.surfaceHigh, in: Capsule())
                .foregroundStyle(on ? HGTheme.accent : HGTheme.textSecondary)
        }
        .buttonStyle(.plain)
    }

    private func row(_ c: HGLiveChannel) -> some View {
        let dead = store.dead.contains(c.url)
        return Button {
            HGSourcePlayer.shared.live(c) { reason in store.dead.insert(c.url); note = reason }
        } label: {
            HStack(spacing: 12) {
                HGCachedImage(url: c.logo, fit: true) { Image(systemName: "tv").foregroundStyle(HGTheme.textTertiary) }
                    .frame(width: 56, height: 36).padding(4)
                    .background(HGTheme.surfaceHigh, in: RoundedRectangle(cornerRadius: HGTheme.radiusSmall, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(c.name).foregroundStyle(dead ? HGTheme.textTertiary : HGTheme.textPrimary).lineLimit(1)
                    if dead || !c.group.isEmpty { Text(dead ? "刚才没放出来" : c.group).font(.caption).foregroundStyle(HGTheme.textTertiary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
        .accessibilityIdentifier("hg.channel")
    }

    private func load(refresh: Bool) async {
        error = nil
        do { list = try await store.playlist(source, refresh: refresh) }
        catch { if list == nil { self.error = error.localizedDescription } else { note = error.localizedDescription } }
    }
}
