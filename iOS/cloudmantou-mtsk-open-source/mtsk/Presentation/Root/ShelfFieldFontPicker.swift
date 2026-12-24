import SwiftUI
import UIKit

private enum ShelfFontPickerSheet: String, Identifiable {
    case system
    case importer

    var id: String { rawValue }
}

private enum ShelfFontPickerPendingAction {
    case applyFont(String)
    case importFile(Result<[URL], Error>)
}

/// 字段字体统一读取 App 字体库；本机字体用系统字体选择器，导入字体复用 Reader 的导入与权限流程。
struct ShelfFieldFontPicker: View {
    @Binding var selectedFontName: String
    @ObservedObject private var library = ReaderAppearanceLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var activeSheet: ShelfFontPickerSheet?
    @State private var pendingSheetAction: ShelfFontPickerPendingAction?
    @State private var busy = false
    @State private var errorMessage: String?

    private var availableOptions: [ReaderFontOption] {
        library.allFontOptions.filter { !$0.fontName.isEmpty && $0.isAvailable }
    }

    private var unavailableOptions: [ReaderFontOption] {
        library.allFontOptions.filter { !$0.fontName.isEmpty && !$0.isAvailable }
    }

    var body: some View {
        NavigationView {
            List {
                Section {
                    selectableRow(
                        title: String(localized: "跟随主题"),
                        fontName: "",
                        previewFont: .body,
                        available: true
                    )
                    Button {
                        chooseSystemFont()
                    } label: {
                        Label(String(localized: "本机已有字体…"), systemImage: "textformat")
                            .foregroundStyle(ShelfCustomizationTheme.text)
                    }
                    .listRowBackground(ShelfCustomizationTheme.card)
                    .disabled(busy)
                    .accessibilityIdentifier("bookshelf.customization.font.system")

                    Button {
                        beginImportFont()
                    } label: {
                        HStack {
                            Label(String(localized: "从文件导入字体"), systemImage: "square.and.arrow.down")
                            Spacer()
                            if PremiumGate.current?.isEnforced == true { PremiumFeatureBadge() }
                        }
                        .foregroundStyle(ShelfCustomizationTheme.text)
                    }
                    .listRowBackground(ShelfCustomizationTheme.card)
                    .disabled(busy)
                    .accessibilityIdentifier("bookshelf.customization.font.import")
                } footer: {
                    Text("支持 TTF、OTF、TTC。导入的字体保存在 App 字体库中，供阅读器和书架字段共同使用。")
                        .foregroundStyle(ShelfCustomizationTheme.secondaryText)
                }

                Section {
                    ForEach(availableOptions) { option in
                        selectableRow(
                            title: option.title,
                            fontName: option.fontName,
                            previewFont: previewFont(named: option.fontName),
                            available: true
                        )
                    }
                } header: {
                    Text("应用字体")
                        .foregroundStyle(ShelfCustomizationTheme.secondaryText)
                }

                if !unavailableOptions.isEmpty {
                    Section {
                        ForEach(unavailableOptions) { option in
                            selectableRow(
                                title: option.title,
                                fontName: option.fontName,
                                previewFont: .body,
                                available: false
                            )
                        }
                    } header: {
                        Text("需重新导入")
                            .foregroundStyle(ShelfCustomizationTheme.secondaryText)
                    } footer: {
                        Text("这些已导入的字体当前无法加载，可回到阅读字体管理删除后重新导入。")
                            .foregroundStyle(ShelfCustomizationTheme.secondaryText)
                    }
                }
            }
            .modifier(ShelfThemedListBackground())
            .navigationTitle("选择字体")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
            .overlay {
                if busy {
                    ProgressView()
                        .padding(16)
                        .background(ShelfCustomizationTheme.card, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .navigationViewStyle(.stack)
        .tint(ShelfCustomizationTheme.accent)
        .sheet(item: $activeSheet, onDismiss: {
            guard let action = pendingSheetAction else { return }
            pendingSheetAction = nil
            switch action {
            case .applyFont(let name):
                // 等系统字体选择器真正关闭后再回填并关闭字体列表，避免同时 dismiss 两层 sheet 的竞争。
                applySelection(name)
            case .importFile(let result):
                importPickedFile(result)
            }
        }) { sheet in
            switch sheet {
            case .system:
                SystemShelfFontPicker(
                    onPick: { name in
                        pendingSheetAction = .applyFont(name)
                        activeSheet = nil
                    },
                    onCancel: { activeSheet = nil }
                )
            case .importer:
                LocalDocumentImportPicker(
                    allowedContentTypes: ReaderAppearanceImportTarget.font.contentTypes,
                    allowsMultipleSelection: false,
                    onPick: { result in
                        pendingSheetAction = .importFile(result)
                        activeSheet = nil
                    },
                    onCancel: { activeSheet = nil }
                )
            }
        }
        .alert("无法使用字体", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("知道了", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func previewFont(named fontName: String) -> Font {
        UIFont(name: fontName, size: 17) == nil ? .body : .custom(fontName, size: 17)
    }

    @ViewBuilder
    private func selectableRow(
        title: String, fontName: String, previewFont: Font, available: Bool
    ) -> some View {
        Button {
            chooseOption(fontName: fontName, available: available)
        } label: {
            HStack {
                Text(title)
                    .font(previewFont)
                    .foregroundStyle(available ? ShelfCustomizationTheme.text : ShelfCustomizationTheme.secondaryText)
                    .lineLimit(1)
                Spacer()
                if selectedFontName == fontName {
                    Image(systemName: "checkmark")
                        .foregroundStyle(ShelfCustomizationTheme.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .listRowBackground(ShelfCustomizationTheme.card)
        .disabled(!available || busy)
        .accessibilityValue(selectedFontName == fontName ? "已选择" : "未选择")
    }

    private func chooseOption(fontName: String, available: Bool) {
        guard available, fontName != selectedFontName else { return }
        let isImported = library.fonts.contains { $0.postScriptName == fontName }
        guard isImported else {
            applySelection(fontName)
            return
        }
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await PremiumGate.current?.requireResolved(.customFonts)
                applySelection(fontName)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func applySelection(_ fontName: String) {
        // 替换字体不触发震动反馈；保留 Sheet 原生转场。
        selectedFontName = fontName
        dismiss()
    }

    private func chooseSystemFont() {
        guard !busy else { return }
        errorMessage = nil
        activeSheet = .system
    }

    private func beginImportFont() {
        guard !busy else { return }
        errorMessage = nil
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await PremiumGate.current?.requireResolved(.customFonts)
                activeSheet = .importer
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func importPickedFile(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else {
            if case .failure(let error) = result { errorMessage = error.localizedDescription }
            return
        }
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer {
                busy = false
                let temporaryPath = FileManager.default.temporaryDirectory.standardizedFileURL.path
                if url.standardizedFileURL.path.hasPrefix(temporaryPath) {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            do {
                let imported = try await library.importFont(url)
                applySelection(imported.postScriptName)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct SystemShelfFontPicker: UIViewControllerRepresentable {
    let onPick: (String) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIFontPickerViewController {
        let configuration = UIFontPickerViewController.Configuration()
        configuration.includeFaces = true
        let picker = UIFontPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIFontPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UIFontPickerViewControllerDelegate {
        let parent: SystemShelfFontPicker

        init(parent: SystemShelfFontPicker) { self.parent = parent }

        func fontPickerViewControllerDidPickFont(_ viewController: UIFontPickerViewController) {
            guard let name = viewController.selectedFontDescriptor?.postscriptName else { return }
            parent.onPick(name)
        }

        func fontPickerViewControllerDidCancel(_ viewController: UIFontPickerViewController) {
            parent.onCancel()
        }
    }
}
