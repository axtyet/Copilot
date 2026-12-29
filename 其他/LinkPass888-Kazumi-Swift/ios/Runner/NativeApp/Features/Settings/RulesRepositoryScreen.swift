import SwiftUI
import UIKit

struct RulesRepositoryScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(PluginsController.self) private var plugins

    @State private var repositories = RulesRepositoryStore()
    @State private var addressText = ""
    @State private var customNameText = ""
    @State private var preview: PreviewState = .empty
    @State private var httpsError: String?
    @State private var pendingRemoval: RulesRepository?
    @State private var renamingRepository: RulesRepository?
    @State private var renameText = ""
    @State private var banner: KazumiBannerState?
    @State private var previewTask: Task<Void, Never>?
    @FocusState private var addressFocused: Bool

    private enum PreviewState: Equatable {
        case empty
        case loading
        case ready(ruleCount: Int)
        case failed
    }

    private var trimmedAddress: String {
        addressText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedCustomName: String {
        customNameText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isHTTPS: Bool {
        trimmedAddress.lowercased().hasPrefix("https://")
    }

    private var canAdd: Bool {
        guard !trimmedAddress.isEmpty, isHTTPS else { return false }
        if case .ready = preview { return true }
        return false
    }

    private var contentMaxWidth: CGFloat {
        horizontalSizeClass == .compact ? .infinity : 720
    }

    private var previewDisplayName: String {
        if !trimmedCustomName.isEmpty { return trimmedCustomName }
        return repositories.defaultName(for: trimmedAddress)
    }

    var body: some View {
        List {
            addSection
            builtInSection
            customSection
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(KazumiPalette.groupedBackground(for: colorScheme).ignoresSafeArea())
        .frame(maxWidth: contentMaxWidth)
        .frame(maxWidth: .infinity)
        .navigationTitle("自定义规则仓库")
        .navigationBarTitleDisplayMode(.large)
        .scrollDismissesKeyboard(.interactively)
        .overlay(alignment: .top) {
            if let banner {
                KazumiBanner(
                    token: banner.id,
                    title: banner.title,
                    detail: banner.detail,
                    variant: banner.variant,
                    onDismiss: { withAnimation(.snappy) { self.banner = nil } }
                )
            }
        }
        .alert("重命名仓库", isPresented: Binding(
            get: { renamingRepository != nil },
            set: { if !$0 { renamingRepository = nil } }
        )) {
            TextField("仓库名称", text: $renameText)
            Button("保存") { commitRename() }
            Button("取消", role: .cancel) { renamingRepository = nil }
        } message: {
            Text("名称留空会恢复自动命名")
        }
        .onAppear {
            repositories.activate()
        }
        .onChange(of: addressText) { _, _ in
            httpsError = nil
            preview = .empty
            previewTask?.cancel()
            guard isHTTPS, trimmedAddress.count > 8 else { return }
            previewTask = Task {
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                startPreview()
            }
        }
    }

    // MARK: ① 添加区

    private var addSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                TextField("输入仓库地址（https://…）", text: $addressText)
                    .font(.body)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.URL)
                    .submitLabel(.done)
                    .focused($addressFocused)
                    .padding(.horizontal, 10)
                    .frame(height: 40)
                    .background {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(uiColor: .quaternaryLabel).opacity(0.12))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                KazumiPalette.accent(for: colorScheme),
                                lineWidth: addressFocused ? 1.5 : 0
                            )
                    }

                TextField("自定义仓库名（可选）", text: $customNameText)
                    .font(.body)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .padding(.horizontal, 10)
                    .frame(height: 40)
                    .background {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(uiColor: .quaternaryLabel).opacity(0.12))
                    }

                if let httpsError {
                    footnoteRow(httpsError, symbol: "exclamationmark.triangle")
                } else {
                    footnoteRow("只支持 HTTPS；添加前会先预览仓库内容", symbol: nil)
                }

                previewCard

                Button {
                    addRepository()
                } label: {
                    Text("添加")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(
                            canAdd
                                ? KazumiPalette.onAccent(for: colorScheme)
                                : KazumiPalette.secondaryText(for: colorScheme)
                        )
                        .background {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(
                                    canAdd
                                        ? KazumiPalette.accent(for: colorScheme)
                                        : KazumiPalette.secondaryText(for: colorScheme).opacity(0.16)
                                )
                        }
                }
                .buttonStyle(.plain)
                .disabled(!canAdd)
            }
            .padding(.vertical, 4)
            .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
        } header: {
            sectionHeader("添加仓库")
        }
    }

    private var previewCard: some View {
        ZStack {
            previewContent(for: .empty)
            previewContent(for: .loading)
            previewContent(for: .ready(ruleCount: 0))
            previewContent(for: .failed)
        }
        .frame(maxWidth: .infinity, minHeight: 120)
        .hidden()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .overlay {
            previewContent(for: preview)
        }
        .background(previewBackground)
    }

    @ViewBuilder
    private func previewContent(for state: PreviewState) -> some View {
        let accent = KazumiPalette.accent(for: colorScheme)
        let secondary = KazumiPalette.secondaryText(for: colorScheme)

        switch state {
        case .empty:
            HStack(spacing: 8) {
                Image(systemName: "square.dashed")
                    .font(.system(size: 18))
                    .foregroundStyle(KazumiPalette.tertiaryText(for: colorScheme))
                Text("粘贴地址后就可以预览")
                    .font(.footnote)
                    .foregroundStyle(secondary)
            }

        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在预览仓库…")
                    .font(.footnote)
                    .foregroundStyle(secondary)
            }

        case .ready(let ruleCount):
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("仓库可添加")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.primary)
                    Text("\(previewDisplayName) · \(ruleCount) 条规则")
                        .font(.caption)
                        .foregroundStyle(secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)

        case .failed:
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 24))
                    .foregroundStyle(accent)
                Text("预览失败：连不上这个地址，或返回的不是规则仓库")
                    .font(.footnote)
                    .foregroundStyle(secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                Button("重试") { startPreview() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .overlay { Capsule().strokeBorder(accent, lineWidth: 1) }
                    .buttonStyle(.plain)
            }
        }
    }

    // MARK: ② 内置仓库

    private var builtInSection: some View {
        Section {
            Button {
                repositories.toggleBuiltIn()
                refreshCatalog()
            } label: {
                repositoryRow(
                    symbol: "shippingbox",
                    title: RulesRepositoryStore.builtInName,
                    isEnabled: repositories.builtInEnabled,
                    subtitle: "随 Kazumi 提供",
                    url: nil
                )
            }
            .buttonStyle(.plain)
            .accessibilityHint("点按切换启用或停用，内置仓库不能删除")
            .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
        } header: {
            sectionHeader("内置仓库")
        }
    }

    // MARK: ③ 自定义仓库

    private var customSection: some View {
        Section {
            if repositories.custom.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "square.dashed")
                        .font(.system(size: 44))
                        .foregroundStyle(KazumiPalette.tertiaryText(for: colorScheme))
                    Text("还没有添加自定义规则仓库")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.primary)
                    Text("把上面的仓库地址粘贴进来就能添加")
                        .font(.footnote)
                        .foregroundStyle(KazumiPalette.secondaryText(for: colorScheme))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, minHeight: 140)
                .padding(16)
                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
            } else {
                ForEach(repositories.custom) { repository in
                    customRow(repository)
                        .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
                }
            }
        } header: {
            sectionHeader("自定义仓库")
        }
    }

    private func customRow(_ repository: RulesRepository) -> some View {
        HStack(spacing: 0) {
            Button {
                repositories.toggle(repository)
                refreshCatalog()
            } label: {
                repositoryRow(
                    symbol: "shippingbox",
                    title: repository.displayName,
                    isEnabled: repository.isEnabled,
                    subtitle: nil,
                    url: repository.url
                )
            }
            .buttonStyle(.plain)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                pendingRemoval = repository
            } label: {
                Label("删除", systemImage: "trash")
            }
            .tint(.red)
            Button {
                beginRename(repository)
            } label: {
                Label("重命名", systemImage: "pencil")
            }
            .tint(.indigo)
            Button {
                copyLink(repository)
            } label: {
                Label("复制", systemImage: "doc.on.doc")
            }
            .tint(.blue)
        }
        .modifier(RepositoryRemovalDialogAnchor(
            isAnchor: repository.id == pendingRemoval?.id,
            isPresented: Binding(
                get: { pendingRemoval?.id == repository.id },
                set: { isPresented in
                    if !isPresented, pendingRemoval?.id == repository.id {
                        pendingRemoval = nil
                    }
                }
            ),
            onRemove: {
                if let target = pendingRemoval { remove(target) }
                pendingRemoval = nil
            },
            onCancel: { pendingRemoval = nil }
        ))
    }

    private func repositoryRow(
        symbol: String,
        title: String,
        isEnabled: Bool,
        subtitle: String?,
        url: String?
    ) -> some View {
        HStack(spacing: 12) {
            iconTile(symbol)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 6) {
                    statusPill(isEnabled: isEnabled)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(KazumiPalette.secondaryText(for: colorScheme))
                            .lineLimit(1)
                    }
                    if let url {
                        Text(url)
                            .font(.caption)
                            .foregroundStyle(KazumiPalette.secondaryText(for: colorScheme))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            Spacer(minLength: 8)
            Image(systemName: isEnabled ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 18))
                .foregroundStyle(
                    isEnabled
                        ? accent
                        : KazumiPalette.tertiaryText(for: colorScheme)
                )
                .frame(width: 24)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 52)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func statusPill(isEnabled: Bool) -> some View {
        let tint = isEnabled ? accent : KazumiPalette.secondaryText(for: colorScheme)
        return Text(isEnabled ? "已启用" : "已停用")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(tint.opacity(0.14), in: Capsule())
            .fixedSize()
    }

    // MARK: 零件

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(KazumiPalette.secondaryText(for: colorScheme))
    }

    private func footnoteRow(_ text: String, symbol: String?) -> some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 14))
                    .foregroundStyle(KazumiPalette.accent(for: colorScheme))
            }
            Text(text)
                .font(.footnote)
                .foregroundStyle(KazumiPalette.secondaryText(for: colorScheme))
        }
    }

    private func iconTile(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 18))
            .foregroundStyle(KazumiPalette.accent(for: colorScheme))
            .frame(width: 26, height: 26)
    }

    private var accent: Color {
        KazumiPalette.accent(for: colorScheme)
    }

    private var previewBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(KazumiPalette.groupedBackground(for: colorScheme))
    }

    // MARK: 动作

    private func refreshCatalog() {
        Task { _ = try? await plugins.refreshPluginCatalog() }
    }

    private func startPreview() {
        guard isHTTPS else {
            httpsError = "请输入以 https:// 开头的地址"
            preview = .empty
            return
        }
        preview = .loading
        let target = trimmedAddress
        Task {
            do {
                let result = try await RulesRepositoryPreview.fetch(url: target)
                preview = .ready(ruleCount: result.ruleCount)
            } catch {
                preview = .failed
            }
        }
    }

    private func addRepository() {
        guard case .ready(let ruleCount) = preview else { return }
        let target = trimmedAddress
        let customName = trimmedCustomName
        repositories.add(
            RulesRepository(
                id: target,
                url: target,
                name: customName.isEmpty ? nil : customName,
                ruleCount: ruleCount,
                isEnabled: true,
                isNameCustom: !customName.isEmpty
            )
        )
        refreshCatalog()
        banner = KazumiBannerState(title: "已添加自定义规则仓库", variant: .success)
        addressText = ""
        customNameText = ""
        preview = .empty
    }

    private func remove(_ repository: RulesRepository) {
        repositories.remove(repository)
        refreshCatalog()
        banner = KazumiBannerState(title: "已移除自定义规则仓库", variant: .success)
    }

    private func beginRename(_ repository: RulesRepository) {
        renameText = repository.displayName
        renamingRepository = repository
    }

    private func commitRename() {
        guard let target = renamingRepository else { return }
        let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        repositories.rename(target, to: trimmed)
        renamingRepository = nil
        refreshCatalog()
        banner = KazumiBannerState(
            title: trimmed.isEmpty ? "已恢复自动命名" : "已重命名仓库",
            variant: .success
        )
    }

    private func copyLink(_ repository: RulesRepository) {
        UIPasteboard.general.string = repository.url
        banner = KazumiBannerState(
            title: "已复制仓库链接",
            detail: repository.displayName,
            variant: .success
        )
    }
}

private struct RepositoryRemovalDialogAnchor: ViewModifier {
    let isAnchor: Bool
    let isPresented: Binding<Bool>
    let onRemove: () -> Void
    let onCancel: () -> Void

    func body(content: Content) -> some View {
        if isAnchor {
            content.confirmationDialog(
                "移除这个自定义规则仓库？",
                isPresented: isPresented,
                titleVisibility: .visible
            ) {
                Button("移除", role: .destructive, action: onRemove)
                Button("取消", role: .cancel, action: onCancel)
            } message: {
                Text("只移除这个仓库地址，不会删除已缓存的规则")
            }
        } else {
            content
        }
    }
}
