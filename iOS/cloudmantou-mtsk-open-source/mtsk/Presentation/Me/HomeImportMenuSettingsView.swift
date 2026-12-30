import SwiftUI

/// 「书架加号菜单」管理：实时预览、开关（至少保留 1 项）、拖动排序与恢复默认。
/// 书架顶栏「+」与底部导航栏「添加书籍」共用 `HomeImportMenuConfiguration`。
struct HomeImportMenuSettingsView: View {
    @AppStorage(HomeImportMenuConfiguration.storageKey) private var storedJSON = ""
    @State private var allowsLANReading = PremiumGate.current?.allows(.lanReading) ?? true

    private var configuration: HomeImportMenuConfiguration {
        HomeImportMenuConfiguration.decoded(from: storedJSON)
    }

    var body: some View {
        let current = configuration
        List {
            Section {
                previewRow(current)
                    .environment(\.editMode, .constant(.inactive))
                    .moveDisabled(true)
                    .deleteDisabled(true)
            } header: {
                Text("预览")
            }
            .inkListRowSurface()

            Section {
                ForEach(current.entries) { entry in
                    row(entry, in: current)
                }
                .onMove { source, destination in
                    var next = current
                    guard next.move(fromOffsets: source, toOffset: destination) else { return }
                    save(next)
                }
                .deleteDisabled(true)
            } header: {
                Text("功能开关与排序")
            } footer: {
                Text("书架顶栏「+」与底部导航栏「添加书籍」共用此菜单配置；至少保留 1 项。「局域网阅读」关闭后仍可从侧滑菜单进入。")
            }
            .inkListRowSurface()

            Section {
                Button("恢复默认", role: .destructive) {
                    AppHaptics.light()
                    save(.standard)
                }
                .disabled(current == .standard)
                .moveDisabled(true)
                .deleteDisabled(true)
                .accessibilityIdentifier("settings.homeImportMenu.reset")
            }
            .inkListRowSurface()
        }
        .environment(\.editMode, .constant(.active))
        .listStyle(.insetGrouped)
        .appSettingsSurface()
        .navigationTitle("书架加号菜单")
        .navigationBarTitleDisplayMode(.inline)
        .immersiveNavigationBarCompat()
        .onReceive(PremiumGate.observedAccess(for: .lanReading)) { allowsLANReading = $0 }
    }

    private func previewRow(_ current: HomeImportMenuConfiguration) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("当前已启用 \(current.visibleItems.count) 项")
                    .font(.subheadline.weight(.medium))
                Text(current.visibleItems.map(\.title).joined(separator: "、"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Menu {
                HomeImportMenuItems(
                    actions: .preview(showsLANProBadge: !allowsLANReading),
                    configuration: current
                )
            } label: {
                HomeDockHeaderCircleIcon(systemImage: "plus")
            }
            .accessibilityLabel("预览书架加号菜单")
            .accessibilityIdentifier("settings.homeImportMenu.preview")
        }
        .padding(.vertical, 4)
    }

    private func row(_ entry: HomeImportMenuConfiguration.Entry, in current: HomeImportMenuConfiguration) -> some View {
        let isLastEnabled = entry.isEnabled && !current.canDisable(entry.id)
        let iconColor = entry.isEnabled ? ShelfCustomizationTheme.accent : ShelfCustomizationTheme.secondaryText
        return HStack(spacing: 12) {
            Image(systemName: entry.id.symbolName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(iconColor.opacity(0.12))
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.id.title)
                        .foregroundStyle(entry.isEnabled ? .primary : .secondary)
                    if entry.id == .lanReading && !allowsLANReading {
                        PremiumFeatureBadge()
                    }
                }
                if isLastEnabled {
                    Text("至少保留 1 项")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Toggle(entry.id.title, isOn: Binding(
                get: { current.isEnabled(entry.id) },
                set: { newValue in
                    var next = current
                    guard next.setEnabled(newValue, for: entry.id) else { return }
                    save(next)
                }
            ))
            .labelsHidden()
            .disabled(isLastEnabled)
            .accessibilityIdentifier("settings.homeImportMenu.toggle.\(entry.id.rawValue)")
        }
        .accessibilityIdentifier("settings.homeImportMenu.row.\(entry.id.rawValue)")
    }

    private func save(_ next: HomeImportMenuConfiguration) {
        storedJSON = next.encodedJSONString() ?? ""
    }
}
