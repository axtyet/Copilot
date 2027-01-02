import SwiftUI
import UniformTypeIdentifiers

struct PluginListView: View {
    @Environment(PluginsController.self) private var plugins
    @Environment(AppRouter.self) private var router
    @Environment(\.settingsDetailPush) private var settingsDetailPush
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var isShowingImportSheet = false
    @State private var loginRule: Plugin?
    @State private var pendingDeletion: Plugin?
    @State private var pendingBatchDeletion = false
    @State private var isEditingSelection = false
    @State private var selection: Set<String> = []
    @State private var isUpdating = false
    @State private var updatingRuleIDs: Set<String> = []
    @State private var updateSummary: String?
    @State private var errorMessage: String?
    @State private var ruleFilter: RuleFilter = .all

    private var statusFilteredPlugins: [Plugin] {
        switch ruleFilter {
        case .all:
            plugins.pluginList
        case .updatable:
            plugins.pluginList.filter { plugins.pluginUpdateStatus($0) == .updatable }
        }
    }

    private var deletionDialogTitle: String {
        if pendingBatchDeletion {
            return String(localized: "删除选中的 \(selection.count) 条规则？")
        }
        if let pendingDeletion {
            return String(localized: "删除规则「\(pendingDeletion.name)」？")
        }
        return String(localized: "删除规则？")
    }

    private var deletionDialogPresented: Binding<Bool> {
        Binding(
            get: { pendingBatchDeletion || pendingDeletion != nil },
            set: { isPresented in
                if !isPresented {
                    pendingBatchDeletion = false
                    pendingDeletion = nil
                }
            }
        )
    }

    private var deletionAnchorID: String? {
        if let pendingDeletion { return pendingDeletion.id }
        if pendingBatchDeletion {
            return visiblePlugins.first { selection.contains($0.name) }?.id
        }
        return nil
    }

    private func performPendingDeletion() {
        let single = pendingDeletion
        let isBatch = pendingBatchDeletion
        pendingDeletion = nil
        pendingBatchDeletion = false
        if isBatch {
            let targets = plugins.pluginList.filter { selection.contains($0.name) }
            Task { await remove(targets) }
        } else if let single {
            Task { await remove([single]) }
        }
    }

    private func cancelPendingDeletion() {
        pendingDeletion = nil
        pendingBatchDeletion = false
    }

    private var visiblePlugins: [Plugin] { statusFilteredPlugins }

    private var moveAction: ((IndexSet, Int) -> Void)? {
        guard ruleFilter == .all else { return nil }
        return { source, destination in
            move(from: source, to: destination)
        }
    }

    private var editModeBinding: Binding<EditMode> {
        isEditingSelection ? .constant(.active) : .constant(.inactive)
    }

    var body: some View {
        listContent
            .toolbar { toolbarContent }
            .background(KazumiPalette.groupedBackground(for: colorScheme).ignoresSafeArea())
            .task {
                _ = try? await plugins.ensurePluginCatalog()
            }
            .sheet(item: $loginRule) { plugin in
                RuleLoginScreen(plugin: plugin)
            }
            .sheet(isPresented: $isShowingImportSheet) {
                PluginImportSheet { summary in
                    await applyImport(summary)
                }
            }
            .alert("提示", isPresented: Binding(
                get: { updateSummary != nil },
                set: { if !$0 { updateSummary = nil } }
            )) {
                Button("好", role: .cancel) { updateSummary = nil }
            } message: {
                Text(updateSummary ?? "")
            }
            .alert("操作失败", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("好", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
            .onAppear {
                if plugins.pluginList.isEmpty { plugins.load() }
            }
    }

    private var listContent: some View {
        List {
            Section {
                Group {
                    Button {
                        openShop()
                    } label: {
                        HStack(spacing: 0) {
                            Label("规则仓库", systemImage: "shippingbox")
                                .foregroundStyle(Color.primary)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .frame(minHeight: 48)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))

                    Menu {
                        addRuleMenuItems
                    } label: {
                        Label("添加规则", systemImage: "plus")
                            .foregroundStyle(Color.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .frame(minHeight: 48)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                }
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            }

            Section {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(RuleFilter.allCases) { filter in
                            filterCapsule(filter)
                        }
                        if !dynamicTypeSize.isAccessibilitySize {
                            Spacer(minLength: 8)
                            updateAllCapsule(fullWidth: false)
                        }
                    }
                    if dynamicTypeSize.isAccessibilitySize {
                        updateAllCapsule(fullWidth: true)
                    }
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 4, trailing: 16))
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
                .listRowSeparator(.hidden)
            }

            if plugins.pluginList.isEmpty {
                Section {
                    ContentUnavailableView(
                        "还没有安装规则",
                        systemImage: "puzzlepiece.extension"
                    )
                    .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
                    .listRowSeparator(.hidden)
                }
            } else if visiblePlugins.isEmpty {
                Section {
                    ContentUnavailableView(
                        "没有可更新的规则",
                        systemImage: "checkmark.circle"
                    )
                    .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
                }
            } else {
                Section {
                    ForEach(visiblePlugins) { plugin in
                        row(plugin)
                            .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
                    }
                    .onMove(perform: moveAction)
                } footer: {
                    Text(footerText)
                }
            }
        }
        .listSectionSpacing(.custom(12))
        .environment(\.defaultMinListRowHeight, 48)
        .environment(\.editMode, editModeBinding)
        .scrollContentBackground(.hidden)
        .settingsDetailNavigationTitle("规则管理", .large)
        .scrollEdgeEffectStyle(.soft, for: .top)
    }

    private var allSelected: Bool {
        !plugins.pluginList.isEmpty && selection.count == plugins.pluginList.count
    }

    private func toggleAllSelected() {
        if allSelected {
            selection.removeAll()
        } else {
            selection = Set(plugins.pluginList.map(\.name))
        }
    }

    // MARK: - 行

    @ViewBuilder
    private func row(_ plugin: Plugin) -> some View {
        HStack(spacing: 8) {
            Button {
                if isEditingSelection {
                    toggle(plugin)
                } else {
                    openEditor(plugin)
                }
            } label: {
                PluginRowView(
                    plugin: plugin,
                    status: plugins.pluginUpdateStatus(plugin),
                    isSearchValid: plugins.validityTracker.isSearchValid(plugin.name),
                    isSelecting: isEditingSelection,
                    isSelected: selection.contains(plugin.name),
                    sourceName: plugins.catalogSourceName(for: plugin.name)
                )
            }
            .buttonStyle(.plain)

            if !isEditingSelection {
                if plugins.pluginUpdateStatus(plugin) == .updatable {
                    ruleUpdateButton(plugin)
                }
                rowMenu(plugin)
            }
        }
        .swipeActions(edge: .trailing) {
            Button {
                pendingDeletion = plugin
            } label: {
                Label("删除", systemImage: "trash")
            }
            .tint(.red)
        }
        .modifier(DeletionDialogAnchor(
            isAnchor: plugin.id == deletionAnchorID,
            title: deletionDialogTitle,
            isPresented: deletionDialogPresented,
            onDelete: performPendingDeletion,
            onCancel: cancelPendingDeletion
        ))
    }

    private func ruleUpdateButton(_ plugin: Plugin) -> some View {
        let isThisUpdating = updatingRuleIDs.contains(plugin.id)
        let isDisabled = isUpdating || isThisUpdating
        let tint = KazumiPalette.accent(for: colorScheme)
        return Button {
            Task { await checkUpdate(plugin) }
        } label: {
            Group {
                if isThisUpdating {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(tint)
                } else {
                    Text("更新")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tint)
                }
            }
            .frame(minWidth: 44, minHeight: 32)
            .background(tint.opacity(0.14), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isUpdating && !isThisUpdating ? 0.55 : 1)
        .hitTarget44()
        .accessibilityLabel(String(localized: "更新规则「\(plugin.name)」"))
    }

    private func openRuleTest(_ plugin: Plugin) {
        navigate(.pluginTest(ruleID: plugin.name))
    }

    private func openEditor(_ plugin: Plugin) {
        navigate(.pluginEditor(ruleID: plugin.name))
    }

    private func openNewRule() {
        navigate(.pluginEditor(ruleID: nil))
    }

    private func openShop() {
        navigate(.pluginShop)
    }

    private func navigate(_ route: AppRoute) {
        if let settingsDetailPush {
            settingsDetailPush.push(route)
        } else {
            router.push(route)
        }
    }

    private func rowMenu(_ plugin: Plugin) -> some View {
        let isUpdatable = plugins.pluginUpdateStatus(plugin) == .updatable
        let isBusy = isUpdating || updatingRuleIDs.contains(plugin.id)
        return Menu {
            Button {
                openEditor(plugin)
            } label: {
                Label("编辑规则", systemImage: "square.and.pencil")
            }
            Button {
                openRuleTest(plugin)
            } label: {
                Label("测试规则", systemImage: "testtube.2")
            }
            Button {
                Task { await checkUpdate(plugin) }
            } label: {
                Label(isUpdatable ? "更新规则" : "检查更新", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(isBusy)
            Button {
                UIPasteboard.general.string = PluginImportExport.ruleLink(for: plugin)
                updateSummary = String(localized: "已复制「\(plugin.name)」的分享链接")
            } label: {
                Label("分享规则", systemImage: "square.and.arrow.up")
            }
            Divider()
            if !plugin.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    loginRule = plugin
                } label: {
                    Label("登录", systemImage: "person.crop.circle")
                }
                Divider()
            }
            Button(role: .destructive) {
                pendingDeletion = plugin
            } label: {
                Label("删除规则", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 34, height: 34)
                .hitTarget44()
        }
        .accessibilityLabel(String(localized: "\(plugin.name) 的更多操作"))
    }

    private var footerText: String {
        let updatable = plugins.updatablePluginCount
        if updatable > 0 {
            return String(localized: "共 \(String(describing: plugins.pluginList.count)) 条规则，\(String(describing: updatable)) 条可更新。")
        }
        return String(localized: "共 \(String(describing: plugins.pluginList.count)) 条规则。")
    }

    private func checkUpdate(_ plugin: Plugin) async {
        guard !isUpdating, !updatingRuleIDs.contains(plugin.id) else { return }
        updatingRuleIDs.insert(plugin.id)
        defer { updatingRuleIDs.remove(plugin.id) }
        let result = await plugins.tryUpdatePlugin(named: plugin.name)
        switch result {
        case .updated:
            updateSummary = String(localized: "已更新「\(plugin.name)」")
        case .notNewer:
            updateSummary = String(localized: "「\(plugin.name)」已是最新版本")
        case .requiresNewerClient:
            updateSummary = String(localized: "「\(plugin.name)」需要更高版本的客户端")
        case .failed:
            errorMessage = String(localized: "检查「\(plugin.name)」更新失败，请稍后重试")
        }
    }

    // MARK: - 工具栏

    @ViewBuilder
    private var addRuleMenuItems: some View {
        Button {
            isShowingImportSheet = true
        } label: {
            Label("从剪贴板导入", systemImage: "doc.on.clipboard")
        }
        Button {
            pickRuleFileFromDisk()
        } label: {
            Label("从文件导入", systemImage: "folder.badge.plus")
        }
        Divider()
        Button {
            openNewRule()
        } label: {
            Label("新建规则", systemImage: "square.and.pencil")
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if isEditingSelection {
                Button {
                    toggleAllSelected()
                } label: {
                    Text(allSelected ? String(localized: "取消全选") : String(localized: "全选"))
                        .foregroundStyle(Color.primary)
                }
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if isEditingSelection {
                let count = selection.count
                Button(count == 0 ? "删除" : String(localized: "删除 \(count)"), role: .destructive) {
                    pendingBatchDeletion = true
                }
                .disabled(selection.isEmpty)
                Button {
                    isEditingSelection = false
                    selection.removeAll()
                } label: {
                    Text("完成")
                        .foregroundStyle(Color.primary)
                }
            } else {
                Button {
                    isEditingSelection = true
                } label: {
                    Image(systemName: "checkmark.circle")
                        .foregroundStyle(
                            plugins.pluginList.isEmpty
                                ? KazumiPalette.tertiaryText(for: colorScheme)
                                : Color.primary
                        )
                }
                .disabled(plugins.pluginList.isEmpty)
                .accessibilityLabel("批量编辑")
            }
        }
    }

    // MARK: - 胶囊

    private enum RuleFilter: String, CaseIterable, Identifiable {
        case all
        case updatable

        var id: String { rawValue }
        var title: String { self == .all ? "全部" : "可更新" }
    }

    private func filterCapsule(_ filter: RuleFilter) -> some View {
        let isOn = ruleFilter == filter
        return Button {
            withAnimation(.snappy) { ruleFilter = filter }
        } label: {
            Text(filter.title)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .foregroundStyle(isOn ? KazumiPalette.onAccent(for: colorScheme) : KazumiPalette.secondaryText(for: colorScheme))
                .background(
                    isOn ? KazumiPalette.accent(for: colorScheme) : Color.primary.opacity(0.06),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var hasUpdatableRules: Bool { plugins.updatablePluginCount > 0 }

    private func updateAllCapsule(fullWidth: Bool) -> some View {
        let isDisabled = isUpdating || !updatingRuleIDs.isEmpty || !hasUpdatableRules
        let tint = isDisabled
            ? KazumiPalette.secondaryText(for: colorScheme)
            : KazumiPalette.accent(for: colorScheme)
        return Button {
            Task { await checkForUpdates() }
        } label: {
            Text(isUpdating ? "正在更新…" : "更新全部")
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .foregroundStyle(isDisabled ? tint.opacity(0.55) : tint)
                .background {
                    Capsule()
                        .fill(tint.opacity(isDisabled ? 0.06 : 0.12))
                        .overlay {
                            if fullWidth {
                                Capsule().stroke(
                                    tint.opacity(isDisabled ? 0.25 : 0.5),
                                    lineWidth: 1
                                )
                            }
                        }
                }
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityHint(isDisabled ? "没有可更新的规则" : "")
    }

    // MARK: - 操作

    private func toggle(_ plugin: Plugin) {
        if selection.contains(plugin.name) {
            selection.remove(plugin.name)
        } else {
            selection.insert(plugin.name)
        }
    }

    private func move(from source: IndexSet, to destination: Int) {
        Task {
            do {
                try await plugins.move(fromOffsets: source, toOffset: destination)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func remove(_ targets: [Plugin]) async {
        do {
            try await plugins.removePlugins(named: Set(targets.map(\.name)))
            selection.subtract(targets.map(\.name))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func checkForUpdates() async {
        guard !isUpdating, updatingRuleIDs.isEmpty else { return }
        isUpdating = true
        defer { isUpdating = false }
        do {
            let result = try await plugins.tryUpdateAllPlugins()
            if result.hasNoCandidates {
                updateSummary = String(localized: "所有规则都是最新版本。")
            } else {
                var parts = [String(localized: "可更新 \(result.candidates) 条")]
                if result.updated > 0 { parts.append(String(localized: "已更新 \(result.updated) 条")) }
                if result.notNewer > 0 { parts.append(String(localized: "已是最新 \(result.notNewer) 条")) }
                if result.requiresNewerClient > 0 { parts.append(String(localized: "\(result.requiresNewerClient) 条需要更高版本客户端")) }
                if result.failed > 0 { parts.append(String(localized: "失败 \(result.failed) 条")) }
                updateSummary = parts.joined(separator: "，") + "。"
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func applyImport(_ summary: PluginImportSummary) async {
        guard !summary.isEmpty else {
            if !summary.failures.isEmpty { errorMessage = summary.failures.prefix(3).joined(separator: "\n") }
            return
        }
        do {
            try await plugins.updatePlugins(summary.plugins)
            isShowingImportSheet = false
            var message = String(localized: "已导入 \(summary.plugins.count) 条规则")
            if summary.duplicateCount > 0 { message += String(localized: "（合并重复 \(summary.duplicateCount) 条）") }
            if !summary.replacedNames.isEmpty { message += String(localized: "，覆盖了 \(summary.replacedNames.count) 条同名规则") }
            if !summary.failures.isEmpty { message += String(localized: "；\(summary.failures.count) 条失败") }
            updateSummary = message
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func pickRuleFileFromDisk() {
        DocumentPickerBridge.open(types: [.json, .plainText, .data]) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    handleFileImport(.success(url))
                }
            case .failure(let error):
                guard !Self.isCancelled(error) else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private static func isCancelled(_ error: Error) -> Bool {
        if let picker = error as? DocumentPickerBridge.PickerError {
            if case .cancelled = picker { return true }
        }
        return (error as NSError).code == NSUserCancelledError
    }

    private func handleFileImport(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let needsScope = url.startAccessingSecurityScopedResource()
            defer { if needsScope { url.stopAccessingSecurityScopedResource() } }
            let data = try Foundation.Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) else {
                errorMessage = String(localized: "文件不是 UTF-8 文本")
                return
            }
            let summary = PluginImportExport.importResult(for: text, existing: plugins.pluginList)
            Task { await applyImport(summary) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - 行视图

private struct PluginRowView: View {
    let plugin: Plugin
    let status: PluginUpdateAvailability
    let isSearchValid: Bool
    let isSelecting: Bool
    let isSelected: Bool
    var sourceName: String? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 12) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? KazumiPalette.accent(for: colorScheme) : KazumiPalette.tertiaryText(for: colorScheme))
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(plugin.name.isEmpty ? "未命名规则" : plugin.name)
                        .font(.headline)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    badge
                }
                let metaLayout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                    : AnyLayout(HStackLayout(spacing: 12))
                metaLayout {
                    RuleMetadataLabel(
                        text: plugin.version.isEmpty ? "-" : plugin.version,
                        systemImage: "tag"
                    )
                    .layoutPriority(1)
                    RuleMetadataLabel(
                        text: plugin.searchMode == .api ? "API" : "XPath",
                        systemImage: plugin.searchMode == .api ? "curlybraces" : "chevron.left.forwardslash.chevron.right"
                    )
                    .layoutPriority(1)
                    if plugin.antiCrawlerConfig.enabled {
                        RuleMetadataLabel(
                            text: String(localized: "验证"),
                            systemImage: "checkmark.shield"
                        )
                        .layoutPriority(1)
                    }
                    if let sourceName, !sourceName.isEmpty {
                        RuleMetadataLabel(
                            text: sourceName,
                            systemImage: "shippingbox"
                        )
                        .lineLimit(1)
                    }
                }
                .font(.caption)
                .foregroundStyle(KazumiPalette.secondaryText(for: colorScheme))
                Text(plugin.baseUrl)
                    .font(.caption2)
                    .foregroundStyle(KazumiPalette.tertiaryText(for: colorScheme))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var badge: some View {
        switch status {
        case .updatable:
            Text("可更新")
                .font(.caption2.bold())
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(KazumiPalette.accent(for: colorScheme).opacity(0.16), in: Capsule())
                .foregroundStyle(KazumiPalette.accent(for: colorScheme))
        case .latest:
            if isSearchValid {
                Image(systemName: "checkmark.seal.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        case .notInCatalog, .unknown:
            EmptyView()
        }
    }
}

private struct DeletionDialogAnchor: ViewModifier {
    let isAnchor: Bool
    let title: String
    let isPresented: Binding<Bool>
    let onDelete: () -> Void
    let onCancel: () -> Void

    func body(content: Content) -> some View {
        if isAnchor {
            content.confirmationDialog(title, isPresented: isPresented, titleVisibility: .visible) {
                Button("删除", role: .destructive, action: onDelete)
                Button("取消", role: .cancel, action: onCancel)
            }
        } else {
            content
        }
    }
}
