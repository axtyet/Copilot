import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 一次导入：要么读出了可安装的候选，要么是读取 / 校验失败。
struct ThemeImportRequest: Identifiable, @unchecked Sendable {
    let id = UUID()
    let fileName: String
    let result: Result<ThemePackage.Candidate, ThemePackage.ReadError>

    /// 同步读取并校验；可以在后台线程调用（`AppSkinStore.readImport` 就是这样用的）。
    static func read(_ url: URL) -> ThemeImportRequest {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        let result: Result<ThemePackage.Candidate, ThemePackage.ReadError>
        do {
            result = .success(try ThemePackage.read(from: url))
        } catch let error as ThemePackage.ReadError {
            result = .failure(error)
        } catch {
            result = .failure(.unreadable)
        }
        return ThemeImportRequest(fileName: url.lastPathComponent, result: result)
    }
}

// MARK: - 主题色卡

extension AppTheme {
    /// 色卡用的几种颜色。都是动态色：放在 `.environment(\.colorScheme, …)` 里就得到对应模式的样子。
    var swatchCanvas: Color { palette[.pageCanvas] }
    var swatchSurface: Color { layout.shelfList.isInk ? palette[.cardSurface] : palette[.pageCanvas] }
    var swatchText: Color { palette[.primaryText] }
    var swatchSecondaryText: Color { palette[.secondaryText] }
    /// 主按钮的颜色：纸墨按钮用 `inkAccent`，经典按钮用 token 里的阅读器强调色。
    var swatchAccent: Color { layout.button.isInk ? palette[.inkAccent] : tokens.readerAccent.color }
    var swatchSeparator: Color { palette[.separator] }
}

/// 列表行里的小色卡：画布 + 一张卡片（两行字）+ 强调色圆点。
struct ThemeSwatchView: View {
    let theme: AppTheme
    var size = CGSize(width: 46, height: 34)

    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(theme.swatchCanvas)
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    Capsule().fill(theme.swatchText).frame(width: size.width * 0.42, height: 3)
                    Capsule().fill(theme.swatchSecondaryText).frame(width: size.width * 0.3, height: 3)
                }
                .padding(6)
                .frame(width: size.width - 8, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(theme.swatchSurface))
                .padding(4)
            }
            .overlay(alignment: .bottomTrailing) {
                Circle().fill(theme.swatchAccent).frame(width: 9, height: 9).padding(5)
            }
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            .frame(width: size.width, height: size.height)
            .accessibilityHidden(true)
    }
}

/// 确认页顶部的大预览：同一个主题的浅色 / 深色两张小屏。
struct ThemePreviewPair: View {
    let theme: AppTheme
    let radius: CGFloat

    var body: some View {
        HStack(spacing: 12) {
            screen(.light, caption: "浅色")
            screen(.dark, caption: "深色")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("主题预览，浅色和深色")
    }

    private func screen(_ scheme: ColorScheme, caption: String) -> some View {
        VStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Capsule().fill(theme.swatchText.opacity(0.85)).frame(width: 22, height: 4)
                    Spacer()
                    Capsule().fill(theme.swatchSecondaryText.opacity(0.5)).frame(width: 34, height: 12)
                }
                ForEach(0..<3, id: \.self) { index in
                    HStack(spacing: 7) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(LinearGradient(colors: [Color(red: 0.48, green: 0.36, blue: 0.42),
                                                          Color(red: 0.29, green: 0.2, blue: 0.25)],
                                                 startPoint: .top, endPoint: .bottom))
                            .frame(width: 17, height: 24)
                        VStack(alignment: .leading, spacing: 4) {
                            Capsule().fill(theme.swatchText).frame(width: index == 1 ? 46 : 58, height: 4)
                            Capsule().fill(theme.swatchSecondaryText).frame(width: 40, height: 3)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: min(radius, 12), style: .continuous)
                        .fill(theme.swatchSurface))
                }
                Capsule().fill(theme.swatchAccent).frame(height: 16)
                    .overlay(Capsule().fill(Color.white.opacity(0.85)).frame(width: 26, height: 3))
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(theme.swatchCanvas))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            .environment(\.colorScheme, scheme)
            Text(caption).font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - 导入确认页

/// 导入前的确认页：上方是浅色 / 深色预览，底部固定主按钮；校验失败时列出全部问题，可一键复制给 AI 修改。
struct ThemeImportPreviewView: View {
    @ObservedObject var store: AppSkinStore
    let request: ThemeImportRequest
    @Environment(\.dismiss) private var dismiss
    @State private var installError: String?
    @State private var didCopy = false
    @State private var didInstall = false
    @State private var isInstalling = false
    @State private var installTask: Task<Void, Never>?
    @State private var paywallFeature: PremiumFeature?
    /// 被付费拦下的「安装并启用」：解锁后直接再装一次。
    @State private var blockedInstall: (candidate: ThemePackage.Candidate, activate: Bool)?

    var body: some View {
        CompatibleNavigationRoot {
            Group {
                switch request.result {
                case let .success(candidate):
                    candidateView(candidate)
                case let .failure(error):
                    failureView(error)
                }
            }
            .disabled(isInstalling)
            .navigationTitle("导入主题")
            .navigationBarTitleDisplayMode(.inline)
            .appErrorAlert("安装失败", message: $installError)
            .premiumPaywallSheet(feature: $paywallFeature) { _ in
                guard let blocked = blockedInstall else { return }
                blockedInstall = nil
                install(blocked.candidate, activate: blocked.activate)
            }
        }
        .accessibilityIdentifier("theme.import.preview")
        .onDisappear {
            installTask?.cancel()
            if !didInstall { store.noteImportDismissedWithoutInstall(request) }
        }
    }

    // MARK: 成功

    private func candidateView(_ candidate: ThemePackage.Candidate) -> some View {
        let summary = candidate.summary
        let replacing = store.isInstalled(id: summary.id)
        return List {
            Section {
                ThemePreviewPair(theme: candidate.theme, radius: candidate.theme.tokens.largeRadius)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                VStack(spacing: 6) {
                    Text(summary.name).font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                    if let text = summary.summary, !text.isEmpty {
                        Text(text).font(.footnote).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center).padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            Section {
                infoRow("基于", summary.base.title)
                if let version = summary.version { infoRow("版本", version) }
                if let author = summary.author { infoRow("作者", author) }
                infoRow("ID", summary.id, monospaced: true)
            } footer: {
                if replacing {
                    Label(store.theme.id == summary.id ? "正在使用此 ID 的主题，替换后会立即应用。" : "已安装同 ID 的主题，安装会替换它。", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            .inkListRowSurface()

            if !candidate.ignoredFiles.isEmpty {
                Section {
                    ForEach(candidate.ignoredFiles, id: \.self) {
                        Text($0).font(.footnote.monospaced()).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("不会使用的文件")
                } footer: {
                    Text("当前版本的主题只读取 theme.json，其余文件不会被安装。")
                }
                .inkListRowSurface()
            }
        }
        .listStyle(.insetGrouped)
        .appSettingsSurface()
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                Button {
                    install(candidate, activate: true)
                } label: {
                    Text(replacing ? "替换并使用" : "安装并使用")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("theme.import.installAndApply")

                if store.theme.id != summary.id {
                    Button(replacing ? "仅替换，暂不使用" : "仅安装，暂不使用") {
                        install(candidate, activate: false)
                    }
                    .font(.subheadline)
                    .accessibilityIdentifier("theme.import.install")
                }
                if replacing {
                    Button("保留原件，安装为副本") {
                        do {
                            let copy = try ThemeDraft(data: candidate.manifestData, copy: true)
                            install(try copy.candidate(), activate: false)
                        } catch { installError = error.localizedDescription }
                    }
                    .font(.subheadline)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .background(.bar)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
            }
        }
    }

    private func infoRow(_ title: String, _ value: String, monospaced: Bool = false) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 12)
            Text(value)
                .font(monospaced ? .body.monospaced() : .body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .textSelection(.enabled)
        }
    }

    // MARK: 失败

    private func failureView(_ error: ThemePackage.ReadError) -> some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 40, weight: .regular))
                        .symbolRenderingMode(.multicolor)
                        .accessibilityHidden(true)
                    Text("无法导入").font(.title3.weight(.semibold))
                    Text(error.issues.isEmpty
                         ? (error.errorDescription ?? "这个文件不是可用的主题。")
                         : "「\(request.fileName)」的 theme.json 有 \(error.issues.count) 处问题，主题没有安装。")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            if !error.issues.isEmpty {
                Section {
                    ForEach(Array(error.issues.enumerated()), id: \.offset) { _, issue in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(issue.path).font(.subheadline.monospaced())
                            Text(issue.message).font(.footnote).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                        .textSelection(.enabled)
                    }
                } header: {
                    Text("问题")
                } footer: {
                    Text("主题是用 AI 生成的？复制问题清单发回给 AI，让它逐条修改 theme.json 后再导入。")
                }
                .inkListRowSurface()
            }
        }
        .listStyle(.insetGrouped)
        .appSettingsSurface()
        .safeAreaInset(edge: .bottom) {
            if !error.issues.isEmpty {
                Button {
                    UIPasteboard.general.string = "导入主题时 theme.json 校验失败，请逐条修改：\n"
                        + error.issues.map { "- \($0.description)" }.joined(separator: "\n")
                    AppHaptics.success()
                    withAnimation(AppMotion.fast) { didCopy = true }
                } label: {
                    Label(didCopy ? "已复制" : "复制问题清单", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.bar)
                .accessibilityIdentifier("theme.import.copyIssues")
            }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") { dismiss() }
            }
        }
        .onAppear { AppHaptics.warning() }
    }

    private func install(_ candidate: ThemePackage.Candidate, activate: Bool) {
        guard !isInstalling else { return }
        // 权益已有结论（含启动时读到的本机快照）：同步安装，不显示等待提示。
        do {
            if try store.installIfResolved(candidate, activate: activate) {
                didInstall = true
                AppHaptics.success()
                dismiss()
                return
            }
        } catch {
            handleInstallFailure(error, candidate: candidate, activate: activate)
            return
        }
        // 仅首次安装且没有本机快照、StoreKit 尚未返回时才会走到这里；静默等待。
        isInstalling = true
        installTask = Task {
            defer { isInstalling = false }
            do {
                try await store.installResolved(candidate, activate: activate)
                didInstall = true
                AppHaptics.success()
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                handleInstallFailure(error, candidate: candidate, activate: activate)
            }
        }
    }

    private func handleInstallFailure(_ error: Error, candidate: ThemePackage.Candidate, activate: Bool) {
        if let feature = error.premiumRequiredFeature {
            blockedInstall = (candidate, activate)
            paywallFeature = feature
        } else {
            installError = error.localizedDescription
        }
    }
}

// MARK: - 主题管理

/// 「界面主题」页：内置和导入的主题都在这里，带色卡；点一下切换，左滑删除导入的，右上角 ＋ 导入。
struct ThemeManagerView: View {
    @ObservedObject var store: AppSkinStore
    @State private var isSwitching = false
    @State private var switchTask: Task<Void, Never>?
    @State private var pendingDeletion: ThemeLibrary.Entry?
    @State private var brokenDetail: ThemeLibrary.Entry?
    @State private var errorMessage: String?
    @State private var showsImporter = false
    @State private var paywallFeature: PremiumFeature?
    /// 被付费拦下的主题：在付费页解锁后直接切过去。
    @State private var blockedThemeID: String?
    @State private var draft: ThemeDraft?
    @State private var search = ""
    @State private var favoritesOnly = false
    @AppStorage("app.theme.favorites") private var favoriteIDs = ""
    @StateObject private var sharePresenter = SystemSharePresenter()

    private var favorites: Set<String> {
        Set(favoriteIDs.split(separator: "\n").map(String.init))
    }

    private func matches(_ id: String, _ text: String) -> Bool {
        (!favoritesOnly || favorites.contains(id)) &&
            (search.isEmpty || text.localizedCaseInsensitiveContains(search))
    }

    private func switchTheme(to themeID: String) {
        guard !isSwitching else { return }
        // 权益已有结论（含启动时读到的本机快照）：同步切换，点击即生效。
        do {
            if try store.applyIfResolved(themeID: themeID) { return }
        } catch {
            handleSwitchFailure(error, themeID: themeID)
            return
        }
        // 仅首次安装且没有本机快照、StoreKit 尚未返回时才会走到这里；静默等待，不显示提示。
        isSwitching = true
        switchTask = Task {
            defer { isSwitching = false }
            do {
                try await store.applyResolved(themeID: themeID)
            } catch is CancellationError {
                return
            } catch {
                handleSwitchFailure(error, themeID: themeID)
            }
        }
    }

    private func handleSwitchFailure(_ error: Error, themeID: String) {
        if let feature = error.premiumRequiredFeature {
            blockedThemeID = themeID
            paywallFeature = feature
        } else {
            errorMessage = error.localizedDescription
        }
    }

    var body: some View {
        List {
            Section {
                Button { edit(store.theme, copy: true) } label: {
                    Label("以当前主题创作", systemImage: "paintpalette")
                }
                .accessibilityIdentifier("theme.gallery.create")
                Toggle(isOn: $favoritesOnly) {
                    Label("只看收藏", systemImage: "heart")
                }
            } footer: {
                Text("作品保存在本机。点主题切换，左滑我的主题可编辑、收藏或删除，点右侧菜单可复制或导出。电脑上可用 AI 修改 JSON，再从右上角导入。")
            }
            .inkListRowSurface()
            gallerySections
        }
        .listStyle(.insetGrouped)
        .appSettingsSurface()
        .disabled(isSwitching || sharePresenter.isBusy)
        .navigationTitle("主题广场")
        .searchable(text: $search, prompt: "搜索主题或作者")
        .background(SystemShareAnchor(presenter: sharePresenter).frame(width: 0, height: 0))
        .sheet(item: $draft) { item in
            ThemeWorkshopView(store: store, draft: item)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if store.isReadingImport {
                    ProgressView()
                } else {
                    Button { showsImporter = true } label: { Label("导入", systemImage: "square.and.arrow.down") }
                        .accessibilityLabel("导入主题")
                        .accessibilityIdentifier("theme.manager.import")
                }
            }
        }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.mtskTheme, .zip, .json]) { result in
            guard case let .success(url) = result else { return }
            store.beginImport(from: url)
        }
        .task { await store.reloadInstalledInBackground() }
        .onDisappear { switchTask?.cancel() }
        .premiumPaywallSheet(feature: $paywallFeature) { _ in
            guard let themeID = blockedThemeID else { return }
            blockedThemeID = nil
            switchTheme(to: themeID)
        }
        .confirmationDialog(
            "删除主题「\(pendingDeletion?.title ?? "")」？",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                guard let entry = pendingDeletion else { return }
                pendingDeletion = nil
                do {
                    try store.remove(id: entry.id)
                    favoriteIDs = favorites.subtracting([entry.id]).sorted().joined(separator: "\n")
                } catch { errorMessage = error.localizedDescription }
            }
        } message: {
            if pendingDeletion?.id == store.theme.id {
                Text("这是正在使用的主题，删除后会切回\(store.theme.base.title)。")
            }
        }
        .alert("「\(brokenDetail?.title ?? "")」无法使用", isPresented: Binding(
            get: { brokenDetail != nil }, set: { if !$0 { brokenDetail = nil } }
        )) {
            Button("好", role: .cancel) { brokenDetail = nil }
        } message: {
            Text((brokenDetail?.issues ?? []).prefix(6).map(\.description).joined(separator: "\n"))
        }
        .appErrorAlert("操作失败", message: $errorMessage)
    }

    @ViewBuilder
    private var gallerySections: some View {
        let installed = store.installed.filter { matches($0.id, $0.title + " " + ($0.summary?.author ?? "")) }
        let builtins = AppTheme.builtins.filter { matches($0.id, $0.title + Self.builtinSubtitle($0)) }
        let samples = ThemeGallerySample.allCases.filter { !favoritesOnly && matches($0.rawValue, $0.title) }
        if installed.isEmpty && builtins.isEmpty && samples.isEmpty {
            Text(favoritesOnly ? "没有符合条件的收藏" : "没有找到主题").foregroundStyle(.secondary)
        }
        if !installed.isEmpty {
            Section("我的主题") {
                ForEach(installed) { entry in
                    if entry.isUsable, let theme = store.installedTheme(id: entry.id) {
                        let favorite = favorites.contains(theme.id)
                        let swipeSet = Set(ThemeGalleryRowActionPartition.trailingSwipeActions(isCustomTheme: true))
                        galleryRow(theme, subtitle: subtitle(entry), entry: entry)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if swipeSet.contains(.delete) {
                                    deleteButton(entry)
                                }
                                if swipeSet.contains(.edit) {
                                    Button { edit(theme, copy: false) } label: {
                                        Label("编辑", systemImage: "pencil")
                                    }
                                    .tint(Color(uiColor: AppRowActionColor.share))
                                }
                                if swipeSet.contains(.toggleFavorite) {
                                    Button { toggleFavorite(for: theme.id) } label: {
                                        Label(favorite ? "取消收藏" : "收藏", systemImage: favorite ? "heart.slash" : "heart")
                                    }
                                    .tint(Color(uiColor: AppRowActionColor.pin))
                                }
                            }
                    } else {
                        brokenRow(entry)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) { deleteButton(entry) }
                            .contextMenu { deleteButton(entry) }
                    }
                }
            }
            .inkListRowSurface()
        }
        if !samples.isEmpty {
            Section("精选配色 · 点开试改") {
                ForEach(samples, id: \.rawValue) { sample in
                    Button {
                        do { draft = try sample.makeDraft() }
                        catch { errorMessage = error.localizedDescription }
                    } label: {
                        ThemeGallerySampleRow(sample: sample)
                    }
                    .buttonStyle(.plain)
                }
            }
            .inkListRowSurface()
        }
        if !builtins.isEmpty {
            Section("内置模板") {
                ForEach(builtins, id: \.id) { theme in
                    galleryRow(theme, subtitle: Self.builtinSubtitle(theme))
                }
            }
            .inkListRowSurface()
        }
    }

    private func galleryRow(_ theme: AppTheme, subtitle: String, entry: ThemeLibrary.Entry? = nil) -> some View {
        let isCustomTheme = entry != nil
        let favorite = favorites.contains(theme.id)
        let menuSet = Set(ThemeGalleryRowActionPartition.menuActions(isCustomTheme: isCustomTheme))
        return HStack(spacing: 8) {
            themeRow(theme: theme, subtitle: subtitle)
            Menu {
                if menuSet.contains(.edit) {
                    Button { edit(theme, copy: false) } label: { Label("编辑主题", systemImage: "pencil") }
                }
                if menuSet.contains(.duplicateAndEdit) {
                    Button { edit(theme, copy: true) } label: { Label("复制并编辑", systemImage: "doc.on.doc") }
                }
                if menuSet.contains(.toggleFavorite) {
                    Button { toggleFavorite(for: theme.id) } label: {
                        Label(favorite ? "取消收藏" : "收藏", systemImage: favorite ? "heart.slash" : "heart")
                    }
                }
                if menuSet.contains(.sharePackage) || menuSet.contains(.exportJSON) {
                    Divider()
                }
                if menuSet.contains(.sharePackage) {
                    Button { share(theme, archive: true) } label: { Label("分享主题包", systemImage: "square.and.arrow.up") }
                }
                if menuSet.contains(.exportJSON) {
                    Button { share(theme, archive: false) } label: { Label("导出 JSON · 电脑编辑", systemImage: "doc.text") }
                }
                if menuSet.contains(.delete), let entry {
                    deleteButton(entry)
                }
            } label: {
                Image(systemName: favorite ? "heart.circle.fill" : "ellipsis.circle")
                    .font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("\(theme.title)的主题操作")
            .accessibilityIdentifier("theme.actions.\(theme.id)")
        }
    }

    private func toggleFavorite(for themeID: String) {
        var ids = favorites
        if ids.contains(themeID) { ids.remove(themeID) } else { ids.insert(themeID) }
        favoriteIDs = ids.sorted().joined(separator: "\n")
    }

    private func edit(_ theme: AppTheme, copy: Bool) {
        do { draft = try ThemeDraft(data: store.sourceManifest(for: theme), copy: copy) }
        catch { errorMessage = error.localizedDescription }
    }

    private func share(_ theme: AppTheme, archive: Bool) {
        guard !sharePresenter.isBusy else { return }
        do {
            let url = try ThemePackage.exportFile(manifest: store.sourceManifest(for: theme), archive: archive)
            sharePresenter.present(items: [url]) { result in
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                if case .unavailable = result { errorMessage = "无法打开系统分享，请重试。" }
            }
        } catch { errorMessage = error.localizedDescription }
    }

    private func themeRow(theme: AppTheme, subtitle: String) -> some View {
        let isCurrent = theme.id == store.theme.id
        return Button {
            guard !isCurrent else { return }
            AppHaptics.selection()
            switchTheme(to: theme.id)
        } label: {
            HStack(spacing: 12) {
                ThemeSwatchView(theme: theme)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(theme.title).foregroundStyle(.primary)
                        if let feature = theme.requiredFeature {
                            PremiumLockedBadge(feature)
                        }
                    }
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if isCurrent {
                    Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(AppPalette.interactiveAccent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("theme.row.\(theme.id)")
    }

    static func builtinSubtitle(_ theme: AppTheme) -> String {
        switch theme.id {
        case AppTheme.classic.id: return "香色风格"
        case AppTheme.dengxiaID: return "书房 · 山水底色"
        case AppTheme.yelanID: return "水墨 · 展开式书封"
        default: return "纸墨"
        }
    }

    private func brokenRow(_ entry: ThemeLibrary.Entry) -> some View {
        Button {
            brokenDetail = entry
        } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemFill))
                    .frame(width: 46, height: 34)
                    .overlay(Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange))
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title).foregroundStyle(.secondary)
                    Text("无法使用，点按查看原因").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "info.circle").foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func deleteButton(_ entry: ThemeLibrary.Entry) -> some View {
        Button(role: .destructive) { pendingDeletion = entry } label: { Label("删除", systemImage: "trash") }
    }

    private func subtitle(_ entry: ThemeLibrary.Entry) -> String {
        guard let summary = entry.summary else { return "" }
        return [summary.author, summary.version.map { "v\($0)" }, "基于\(summary.base.title)"]
            .compactMap { $0 }.joined(separator: " · ")
    }

}

enum ThemeGalleryRowAction: Hashable, CaseIterable {
    case edit
    case duplicateAndEdit
    case toggleFavorite
    case sharePackage
    case exportJSON
    case delete
}

enum ThemeGalleryRowActionPartition {
    static func trailingSwipeActions(isCustomTheme: Bool) -> [ThemeGalleryRowAction] {
        isCustomTheme ? [.delete, .edit, .toggleFavorite] : []
    }

    static func menuActions(isCustomTheme: Bool) -> [ThemeGalleryRowAction] {
        isCustomTheme
            ? [.duplicateAndEdit, .sharePackage, .exportJSON]
            : [.duplicateAndEdit, .toggleFavorite, .sharePackage, .exportJSON]
    }
}
