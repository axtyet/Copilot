import SwiftUI

/// 阅读器的「主题与背景」面板内容：纯色 / 纸张 / 我的图片三栏，每格是一张 3:4 小纸样，
/// 中间一个「文」字用当前生效配色主题的正文颜色写，选中的描一圈陶土色。
/// - 纯色页列出全部配色主题（当前生效明暗在前，另一明暗随后）；
///   同色调主题写入当前模式主题槽并清空壁纸，另一明暗主题作为日夜共用的纯色壁纸写入壁纸槽并按当前模式浓度适配。
/// - 纸张 / 我的图片是独立于明暗的壁纸：任何明暗都列出，预览按当前模式浓度叠图；选择只改壁纸。
/// - 「我的图片」支持直接点「添加」导入（相册 / 文件）及长按缩略图删除。
struct ReaderBackgroundGrid: View {
    struct Item: Identifiable {
        enum Kind {
            case colorTheme(ReaderColorTheme)
            case wallpaper(ReaderWallpaper)
        }

        let id: String
        let storageIndex: Int
        /// 用于绘制预览的组合外观（配色 + 当前模式适配后的壁纸浓度）。
        let option: ReaderThemeOption
        let title: String
        let requiresPro: Bool
        let kind: Kind
        let importedTheme: ReaderImportedTheme?
    }

    let selectedColorThemeIndex: Int?
    let selectedWallpaperIndex: Int?
    let colorThemes: [Item]
    let papers: [Item]
    let imported: [Item]
    let onSelectColorTheme: (ReaderColorTheme) -> Void
    let onSelectWallpaper: (ReaderWallpaper) -> Void
    var scopeNotice: String? = nil
    var onError: ((String) -> Void)? = nil
    /// 在系统设置表单/弹窗内呈现时传 true，改用系统前景色与 `.surface` 分段样式。
    var usesFormSurface: Bool = false

    enum Tab: String, CaseIterable, Identifiable {
        case plain = "纯色", paper = "纸张", mine = "我的图片"
        var id: String { rawValue }
    }

    private enum ActiveSheet: Identifiable {
        case photoPicker
        case filePicker
        case nameImport(id: UUID, data: Data, defaultTitle: String)
        case renameTheme(ReaderImportedTheme)

        var id: String {
            switch self {
            case .photoPicker: return "photoPicker"
            case .filePicker: return "filePicker"
            case .nameImport(let id, _, _): return "nameImport.\(id.uuidString)"
            case .renameTheme(let theme): return "renameTheme.\(theme.id.uuidString)"
            }
        }
    }

    @ObservedObject private var library = ReaderAppearanceLibrary.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var tab: Tab?
    @State private var showsImportChoices = false
    @State private var activeSheet: ActiveSheet?
    @State private var pendingSheet: ActiveSheet?
    @State private var isDismissingSheet = false
    @State private var pickedPhoto: Result<Data, Error>?
    @State private var paywallFeature: PremiumFeature?
    @State private var importTask: Task<Void, Never>?
    @State private var busy = false
    @State private var pendingDeleteTheme: ReaderImportedTheme?
    @State private var pendingDeleteReport: ReaderThemeReferenceReport?

    private var accentColor: Color { usesFormSurface ? AppPalette.interactiveAccent : ReaderSettingsStyle.accent }
    private var primaryTextColor: Color { usesFormSurface ? .primary : ReadingChromeStyle.onChrome(1) }
    private var secondaryTextColor: Color { usesFormSurface ? .secondary : ReadingChromeStyle.onChrome(0.66) }
    private var noticeTextColor: Color { usesFormSurface ? .secondary : ReadingChromeStyle.onChrome(0.62) }
    private var swatchBorderColor: Color { usesFormSurface ? Color.primary.opacity(0.14) : Color.black.opacity(0.1) }
    private var addStrokeColor: Color { usesFormSurface ? Color.secondary.opacity(0.45) : ReadingChromeStyle.onChrome(0.25) }
    private var addIconColor: Color { usesFormSurface ? .secondary : ReadingChromeStyle.onChrome(0.6) }

    private var currentTab: Tab {
        if let tab { return tab }
        if let index = selectedWallpaperIndex {
            return index < 0 ? .mine : .paper
        }
        return .plain
    }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 4)

    var body: some View {
        VStack(spacing: 12) {
            AppSegmentedControl(
                options: Tab.allCases.map { ($0, $0.rawValue) },
                selection: Binding(get: { currentTab }, set: { tab = $0 }),
                style: usesFormSurface ? .surface : .readerChrome,
                height: 34,
                accessibilityIdentifier: "reader.backgroundGrid.tabs"
            )

            if let scopeNotice, !scopeNotice.isEmpty {
                Text(scopeNotice)
                    .appChromeFont(size: 11.5)
                    .foregroundStyle(noticeTextColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("reader.backgroundGrid.scopeNotice")
            }

            ScrollView(showsIndicators: false) {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(options) { item in
                        swatch(item)
                    }
                    if currentTab == .mine {
                        addTile
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .disabled(busy)
        .accessibilityIdentifier("reader.backgroundGrid")
        .confirmationDialog("添加自定义背景", isPresented: $showsImportChoices, titleVisibility: .visible) {
            Button("从相册选择图片") { beginPhotoImport() }
            Button("从文件选择图片") { beginFileImport() }
            Button("取消", role: .cancel) {}
        }
        // 统一使用单一 sheet 承载相册、文件选择、命名与重命名，在 onDismiss 后衔接下一弹窗，避免 iOS 退场竞态与多 sheet 冲突。
        .sheet(item: $activeSheet, onDismiss: handleSheetDismiss) { sheet in
            switch sheet {
            case .photoPicker:
                ReaderBackgroundPhotoPicker { result in
                    pickedPhoto = result
                    isDismissingSheet = true
                    activeSheet = nil
                }
            case .filePicker:
                LocalDocumentImportPicker(
                    allowedContentTypes: ReaderAppearanceImportTarget.image.contentTypes,
                    allowsMultipleSelection: false,
                    onPick: { result in
                        isDismissingSheet = true
                        activeSheet = nil
                        switch result {
                        case .success(let urls):
                            guard let url = urls.first else { return }
                            importPickedImageFile(url)
                        case .failure(let error):
                            onError?(error.localizedDescription)
                        }
                    },
                    onCancel: {
                        isDismissingSheet = true
                        activeSheet = nil
                    }
                )
            case .nameImport(_, let data, let defaultTitle):
                ReaderBackgroundNameSheet(
                    title: String(localized: "命名导入的背景"),
                    initialName: defaultTitle,
                    saveTitle: String(localized: "导入")
                ) { chosenTitle in
                    let theme = try await library.addTheme(title: chosenTitle, imageData: data)
                    selectImportedTheme(theme)
                }
                .preferredColorScheme(colorScheme)
            case .renameTheme(let theme):
                ReaderBackgroundNameSheet(
                    title: String(localized: "重命名背景"),
                    initialName: theme.title
                ) { chosenTitle in
                    try library.renameTheme(theme, to: chosenTitle)
                }
                .preferredColorScheme(colorScheme)
            }
        }
        // 隔离付费页到独立背景节点，避免与外层 .sheet(item: $activeSheet) 同级冲突。
        .background(Color.clear.premiumPaywallSheet(feature: $paywallFeature))
        .alert(
            "删除自定义背景",
            isPresented: Binding(
                get: { pendingDeleteTheme != nil },
                set: {
                    if !$0 {
                        pendingDeleteTheme = nil
                        pendingDeleteReport = nil
                    }
                }
            )
        ) {
            Button("取消", role: .cancel) {
                pendingDeleteTheme = nil
                pendingDeleteReport = nil
            }
            Button("确认删除", role: .destructive) {
                guard let themeToDelete = pendingDeleteTheme else { return }
                pendingDeleteTheme = nil
                pendingDeleteReport = nil
                do {
                    try library.deleteThemeClearingReferences(themeToDelete)
                } catch {
                    onError?(error.localizedDescription)
                }
            }
        } message: {
            Text(pendingDeleteReport?.confirmationMessage(themeTitle: pendingDeleteTheme?.title ?? "") ?? "")
        }
        .onDisappear { importTask?.cancel() }
    }

    private var options: [Item] {
        switch currentTab {
        case .paper: return papers
        case .plain: return colorThemes
        case .mine: return imported
        }
    }

    private func isSelected(_ item: Item) -> Bool {
        switch item.kind {
        case .colorTheme(let theme):
            // 同色调走当前模式主题槽（无壁纸时按配色主题比对）；另一明暗走日夜共用壁纸槽（与壁纸索引比对）。
            if selectedWallpaperIndex == theme.storageIndex { return true }
            return selectedWallpaperIndex == nil && selectedColorThemeIndex == theme.storageIndex
        case .wallpaper(let wallpaper):
            return selectedWallpaperIndex == wallpaper.storageIndex
        }
    }

    private func select(_ item: Item) {
        switch item.kind {
        case .colorTheme(let theme): onSelectColorTheme(theme)
        case .wallpaper(let wallpaper): onSelectWallpaper(wallpaper)
        }
    }

    @ViewBuilder
    private func swatch(_ item: Item) -> some View {
        let on = isSelected(item)
        let customTheme = item.importedTheme
        Button { select(item) } label: {
            VStack(spacing: 6) {
                ZStack {
                    item.option.fallbackBackgroundColor
                    ReaderThemeTextureView(theme: item.option, isThumbnail: true)
                        .opacity(item.option.effectiveImageOpacity)
                    Text("文")
                        .dengxiaChromeTitle(size: 20, bold: true)
                        .foregroundStyle(item.option.textColor)
                }
                .aspectRatio(3 / 4, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(swatchBorderColor, lineWidth: 0.5))
                .padding(2.5)
                .overlay(alignment: .topLeading) {
                    PremiumLockedBadge(.readerWallpaper, isRequired: item.requiresPro)
                }
                .overlay(RoundedRectangle(cornerRadius: 12.5, style: .continuous)
                    .strokeBorder(on ? accentColor : .clear, lineWidth: 2))
                .overlay(alignment: .topTrailing) {
                    if on {
                        Image(systemName: "checkmark")
                            .appChromeFont(size: 9, weight: .heavy)
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(accentColor))
                            .offset(x: -6, y: 6)
                    }
                }
                Text(item.title)
                    .appChromeFont(size: 12, weight: on ? .semibold : .regular)
                    .foregroundStyle(on ? primaryTextColor : secondaryTextColor)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("reader.wallpaper.option.\(item.storageIndex)")
        .accessibilityLabel("\(item.title)背景")
        .accessibilityAddTraits(on ? .isSelected : [])
        .contextMenu {
            if let customTheme {
                Button {
                    presentSheet(.renameTheme(customTheme))
                } label: {
                    Label("重命名", systemImage: "pencil")
                }
                Button("删除", role: .destructive) {
                    requestDeleteTheme(customTheme)
                }
            }
        }
    }

    private var addTile: some View {
        Button {
            showsImportChoices = true
        } label: {
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(addStrokeColor, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .aspectRatio(3 / 4, contentMode: .fit)
                    .overlay(Image(systemName: "plus").font(.system(size: 18, weight: .light))
                        .foregroundStyle(addIconColor))
                    .padding(2.5)
                    .overlay(alignment: .topLeading) { PremiumLockedBadge(.readerWallpaper) }
                Text("添加").appChromeFont(size: 12).foregroundStyle(secondaryTextColor)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("添加背景图片")
    }

    private func selectImportedTheme(_ theme: ReaderImportedTheme) {
        switch library.customThemeTarget(for: theme) {
        case .wallpaper(let wallpaper):
            onSelectWallpaper(wallpaper)
        case .colorTheme(let palette):
            onSelectColorTheme(palette)
        case .none:
            break
        }
    }

    private func requestDeleteTheme(_ theme: ReaderImportedTheme) {
        let selectedIndex = selectedColorThemeIndex ?? selectedWallpaperIndex
        let report = library.themeReferences(for: theme, selectedIndex: selectedIndex)
        if report.isReferenced {
            pendingDeleteTheme = theme
            pendingDeleteReport = report
        } else {
            do {
                try library.deleteTheme(theme, selectedIndex: selectedIndex ?? 0)
            } catch {
                onError?(error.localizedDescription)
            }
        }
    }

    private func performImportAction(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        importTask = Task {
            defer { busy = false }
            do {
                try Task.checkCancellation()
                try await action()
            } catch is CancellationError {
            } catch let required as PremiumRequiredError {
                paywallFeature = required.feature
            } catch {
                onError?(error.localizedDescription)
            }
        }
    }

    private func presentSheet(_ sheet: ActiveSheet) {
        if isDismissingSheet || activeSheet != nil {
            pendingSheet = sheet
        } else {
            activeSheet = sheet
        }
    }

    private func beginPhotoImport() {
        guard activeSheet == nil else { return }
        performImportAction {
            try await library.requireWallpaperAccess()
            presentSheet(.photoPicker)
        }
    }

    private func beginFileImport() {
        guard activeSheet == nil else { return }
        performImportAction {
            try await library.requireWallpaperAccess()
            presentSheet(.filePicker)
        }
    }

    private func handleSheetDismiss() {
        isDismissingSheet = false
        if let next = pendingSheet {
            pendingSheet = nil
            activeSheet = next
            return
        }
        guard let result = pickedPhoto else { return }
        pickedPhoto = nil
        do {
            let data = try result.get()
            presentSheet(.nameImport(id: UUID(), data: data, defaultTitle: library.nextImportedBackgroundTitle()))
        } catch {
            onError?(error.localizedDescription)
        }
    }

    private func importPickedImageFile(_ url: URL) {
        performImportAction {
            defer {
                let tmpPath = FileManager.default.temporaryDirectory.standardizedFileURL.path
                if url.standardizedFileURL.path.hasPrefix(tmpPath) {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            let data = try await Task.detached { try ReaderAppearanceLibrary.readFile(url) }.value
            let rawTitle = url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            let defaultTitle = rawTitle.isEmpty ? library.nextImportedBackgroundTitle() : String(rawTitle.prefix(40))
            presentSheet(.nameImport(id: UUID(), data: data, defaultTitle: defaultTitle))
        }
    }
}
