import SwiftUI

/// Independent page for customizing the bookshelf side menu.
///
/// Uses a native `List` with edit mode active and system reorder controls. Section
/// captions are fixed rows inside one ForEach so entries can be dragged across
/// sections through the native reorder gesture.
struct DrawerMenuEditorView: View {
    let customGroups: [BookshelfCustomGroup]

    @AppStorage(DrawerMenuConfiguration.storageKey) private var storedJSON = ""
    @State private var configuration: DrawerMenuConfiguration = .standard
    @State private var allowsLANReading = PremiumGate.current?.allows(.lanReading) ?? true

    private var defaultValue: DrawerMenuConfiguration {
        DrawerMenuConfiguration.standard(customGroups: customGroups)
    }

    var body: some View {
        List {
            Section {
                ForEach(configuration.flatRows, id: \.self) { row in
                    rowView(row)
                }
                .onMove { source, destination in
                    var next = configuration
                    guard next.applyFlattenedMove(fromOffsets: source, toOffset: destination) else { return }
                    apply(next)
                }
                .deleteDisabled(true)
            } header: {
                Text("功能开关与排序")
                    .foregroundStyle(ShelfCustomizationTheme.secondaryText)
            }

            Section {
                Button("恢复默认", role: .destructive) {
                    AppHaptics.light()
                    apply(defaultValue)
                }
                .disabled(configuration == defaultValue)
                .listRowBackground(ShelfCustomizationTheme.card)
                .accessibilityIdentifier("drawer.menu.editor.reset")
            }
        }
        .environment(\.editMode, .constant(.active))
        .listStyle(.insetGrouped)
        .appSettingsSurface()
        .tint(ShelfCustomizationTheme.accent)
        .navigationTitle("编辑侧滑菜单")
        .navigationBarTitleDisplayMode(.inline)
        .immersiveNavigationBarCompat()
        .onAppear {
            configuration = DrawerMenuConfiguration.current(customGroups: customGroups)
        }
        .onChangeCompat(of: storedJSON) { newValue in
            let decoded = DrawerMenuConfiguration.decoded(from: newValue, customGroups: customGroups)
            if decoded != configuration {
                configuration = decoded
            }
        }
        .onReceive(PremiumGate.observedAccess(for: .lanReading)) { allowsLANReading = $0 }
    }

    @ViewBuilder
    private func rowView(_ row: DrawerMenuConfiguration.FlatRow) -> some View {
        switch row {
        case .section(let section):
            Text(section.title)
                .font(.system(size: 11, weight: .medium))
                .kerning(1.2)
                .foregroundStyle(ShelfCustomizationTheme.tertiaryText)
                .padding(.top, 6)
                .listRowBackground(ShelfCustomizationTheme.card)
                .listRowSeparator(.hidden)
                .moveDisabled(true)
                .deleteDisabled(true)
                .accessibilityAddTraits(.isHeader)
        case .entry(let entry):
            entryRow(entry)
        }
    }

    private func entryRow(_ entry: DrawerMenuEntry) -> some View {
        let item = DrawerMenuItem(menuEntryID: entry.id, customGroups: customGroups)
        let title = item?.title ?? entry.id
        let isRequired = entry.id == DrawerMenuEntryID.settings
        return HStack(spacing: 12) {
            Image(systemName: item?.symbolName ?? "circle")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(entry.isEnabled ? ShelfCustomizationTheme.accent : ShelfCustomizationTheme.tertiaryText)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .foregroundStyle(entry.isEnabled ? ShelfCustomizationTheme.text : ShelfCustomizationTheme.secondaryText)
                    if entry.id == DrawerMenuEntryID.lanReading && !allowsLANReading {
                        PremiumFeatureBadge()
                    }
                }
                if isRequired {
                    Text("始终保留")
                        .font(.caption2)
                        .foregroundStyle(ShelfCustomizationTheme.secondaryText)
                }
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: Binding(
                get: { configuration.isEnabled(entry.id) },
                set: { newValue in
                    var next = configuration
                    guard next.setEnabled(newValue, forEntryID: entry.id) else { return }
                    apply(next)
                }
            ))
            .labelsHidden()
            .tint(ShelfCustomizationTheme.accent)
            .disabled(isRequired)
            .accessibilityIdentifier("drawer.menu.editor.toggle.\(entry.id)")
        }
        .listRowBackground(ShelfCustomizationTheme.card)
    }

    private func apply(_ next: DrawerMenuConfiguration) {
        configuration = next
        storedJSON = next.encodedJSONString() ?? ""
    }
}
