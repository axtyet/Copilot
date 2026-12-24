import SwiftUI
import UniformTypeIdentifiers

/// 阅读器的「背景」面板：纸张 / 纯色 / 我的图片三栏，每格是一张 3:4 小纸样，
/// 中间一个「文」字用这张纸配套的正文颜色写，选中的描一圈陶土色。
/// 「我的图片」支持直接点「添加」导入（相册 / 文件 / XMS 主题）及长按缩略图导出或删除。
struct ReaderBackgroundGrid: View {
    let selected: ReaderThemeOption
    let papers: [ReaderThemeOption]
    let plain: [ReaderThemeOption]
    let imported: [ReaderThemeOption]
    let onSelect: (ReaderThemeOption) -> Void
    var scopeNotice: String? = nil
    var onError: ((String) -> Void)? = nil

    enum Tab: String, CaseIterable, Identifiable {
        case paper = "纸张", plain = "纯色", mine = "我的图片"
        var id: String { rawValue }
    }

    @ObservedObject private var library = ReaderAppearanceLibrary.shared
    @State private var tab: Tab?
    @State private var showsImportChoices = false
    @State private var importTarget: ReaderAppearanceImportTarget = .image
    @State private var importingFile = false
    @State private var importingPhoto = false
    @State private var pickedPhoto: Result<Data, Error>?
    @State private var exportDocument: ReaderThemeDocument?
    @State private var exportName = "阅读主题"
    @State private var exporting = false
    @State private var paywallFeature: PremiumFeature?
    @State private var importTask: Task<Void, Never>?
    @State private var busy = false
    @State private var pendingDeleteTheme: ReaderImportedTheme?
    @State private var pendingDeleteReport: ReaderThemeReferenceReport?

    private var currentTab: Tab {
        if let tab { return tab }
        if imported.contains(where: { $0.id == selected.id }) { return .mine }
        if plain.contains(where: { $0.id == selected.id }) { return .plain }
        return .paper
    }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 4)

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 0) {
                ForEach(Tab.allCases) { item in
                    let on = item == currentTab
                    Button { tab = item } label: {
                        Text(item.rawValue)
                            .appChromeFont(size: 13, weight: on ? .medium : .regular)
                            .foregroundStyle(ReadingChromeStyle.onChrome(on ? 1 : 0.55))
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(on ? ReadingChromeStyle.onChrome(0.1) : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ReadingChromeStyle.onChrome(0.05)))

            if let scopeNotice, !scopeNotice.isEmpty {
                Text(scopeNotice)
                    .appChromeFont(size: 11.5)
                    .foregroundStyle(ReadingChromeStyle.onChrome(0.62))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("reader.backgroundGrid.scopeNotice")
            }

            ScrollView(showsIndicators: false) {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(options) { option in
                        swatch(option)
                    }
                    if currentTab == .mine {
                        addTile
                    }
                }
                .padding(.vertical, 4)
            }
            .fileExporter(
                isPresented: $exporting,
                document: exportDocument,
                contentType: .readerTheme,
                defaultFilename: exportName
            ) { result in
                if case .failure(let error) = result {
                    onError?(error.localizedDescription)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .disabled(busy)
        .accessibilityIdentifier("reader.backgroundGrid")
        .confirmationDialog("添加自定义背景或主题", isPresented: $showsImportChoices, titleVisibility: .visible) {
            Button("从相册选择图片") { beginPhotoImport() }
            Button("从文件选择图片") { beginFileImport(.image) }
            Button("导入 XMS 主题") { beginFileImport(.theme) }
            Button("取消", role: .cancel) {}
        }
        .fileImporter(isPresented: $importingFile, allowedContentTypes: importTarget.contentTypes) { result in
            let target = importTarget
            receiveFile(result) { url in
                switch target {
                case .theme:
                    let theme = try await library.importTheme(url)
                    onSelect(theme.option)
                case .image:
                    let data = try await Task.detached { try ReaderAppearanceLibrary.readFile(url) }.value
                    let title = url.deletingPathExtension().lastPathComponent
                    let theme = try await library.addTheme(
                        title: title.isEmpty ? String(localized: "导入的背景") : String(title.prefix(40)),
                        imageData: data
                    )
                    onSelect(theme.option)
                case .font:
                    break
                }
            }
        }
        .sheet(isPresented: $importingPhoto, onDismiss: preparePickedPhoto) {
            ReaderBackgroundPhotoPicker { result in
                pickedPhoto = result
                importingPhoto = false
            }
        }
        .premiumPaywallSheet(feature: $paywallFeature)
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

    private var options: [ReaderThemeOption] {
        switch currentTab {
        case .paper: return papers
        case .plain: return plain
        case .mine: return imported
        }
    }

    @ViewBuilder
    private func swatch(_ option: ReaderThemeOption) -> some View {
        let on = option.id == selected.id
        let customTheme = option.isCustom ? library.themes.first(where: { $0.storageIndex == option.storageIndex }) : nil
        Button { onSelect(option) } label: {
            VStack(spacing: 6) {
                ZStack {
                    option.fallbackBackgroundColor
                    ReaderThemeTextureView(theme: option, isThumbnail: true)
                        .opacity(option.effectiveImageOpacity)
                    Text("文")
                        .dengxiaChromeTitle(size: 20, bold: true)
                        .foregroundStyle(option.textColor)
                }
                .aspectRatio(3 / 4, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.1), lineWidth: 0.5))
                .padding(2.5)
                .overlay(alignment: .topLeading) {
                    ReaderWallpaperBadge(isRequired: option.requiresProWallpaper)
                }
                .overlay(RoundedRectangle(cornerRadius: 12.5, style: .continuous)
                    .strokeBorder(on ? ReaderSettingsStyle.accent : .clear, lineWidth: 2))
                .overlay(alignment: .topTrailing) {
                    if on {
                        Image(systemName: "checkmark")
                            .appChromeFont(size: 9, weight: .heavy)
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(ReaderSettingsStyle.accent))
                            .offset(x: -6, y: 6)
                    }
                }
                Text(option.title)
                    .appChromeFont(size: 12, weight: on ? .semibold : .regular)
                    .foregroundStyle(ReadingChromeStyle.onChrome(on ? 1 : 0.66))
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("reader.wallpaper.option.\(option.storageIndex)")
        .accessibilityLabel("\(option.title)背景")
        .accessibilityAddTraits(on ? .isSelected : [])
        .contextMenu {
            if let customTheme {
                Button("导出 XMS 主题") {
                    do {
                        exportDocument = ReaderThemeDocument(data: try library.exportTheme(customTheme))
                        exportName = customTheme.title
                        exporting = true
                    } catch {
                        onError?(error.localizedDescription)
                    }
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
                    .strokeBorder(ReadingChromeStyle.onChrome(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .aspectRatio(3 / 4, contentMode: .fit)
                    .overlay(Image(systemName: "plus").font(.system(size: 18, weight: .light))
                        .foregroundStyle(ReadingChromeStyle.onChrome(0.6)))
                    .padding(2.5)
                    .overlay(alignment: .topLeading) { ReaderWallpaperBadge() }
                Text("添加").appChromeFont(size: 12).foregroundStyle(ReadingChromeStyle.onChrome(0.66))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("添加背景图片")
    }

    private func requestDeleteTheme(_ theme: ReaderImportedTheme) {
        let report = library.themeReferences(for: theme, selectedIndex: selected.storageIndex)
        if report.isReferenced {
            pendingDeleteTheme = theme
            pendingDeleteReport = report
        } else {
            do {
                try library.deleteTheme(theme, selectedIndex: selected.storageIndex)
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

    private func beginPhotoImport() {
        guard !importingPhoto, !importingFile else { return }
        performImportAction {
            try await library.requireWallpaperAccess()
            importingPhoto = true
        }
    }

    private func beginFileImport(_ target: ReaderAppearanceImportTarget) {
        guard !importingFile, !importingPhoto else { return }
        performImportAction {
            if target == .image {
                try await library.requireWallpaperAccess()
            }
            importTarget = target
            importingFile = true
        }
    }

    private func preparePickedPhoto() {
        guard let result = pickedPhoto else { return }
        pickedPhoto = nil
        performImportAction {
            let data = try result.get()
            let theme = try await library.addTheme(title: String(localized: "导入的背景"), imageData: data)
            onSelect(theme.option)
        }
    }

    private func receiveFile(_ result: Result<URL, Error>, action: @escaping @MainActor (URL) async throws -> Void) {
        switch result {
        case .success(let url):
            performImportAction { try await action(url) }
        case .failure(let error):
            onError?(error.localizedDescription)
        }
    }
}
