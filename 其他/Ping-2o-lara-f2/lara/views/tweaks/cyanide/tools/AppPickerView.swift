//
//  AppPickerView.swift
//  lara
//
//  Multi-select installed app picker (ported from Cyanide
//  AppPickerViewController, adapted to lara SwiftUI, AGPL-3.0).
//

import SwiftUI

struct CyanideAppPickerView: View {
    let title: String
    let footer: String?
    let allowsMultipleSelection: Bool
    let onChange: ([String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var apps: [CyanideAppInfo] = []
    @State private var selection: Set<String>
    @State private var query = ""
    @State private var loading = true

    init(title: String, footer: String? = nil, selected: [String],
         allowsMultipleSelection: Bool = true, onChange: @escaping ([String]) -> Void) {
        self.title = title
        self.footer = footer
        self.allowsMultipleSelection = allowsMultipleSelection
        self.onChange = onChange
        _selection = State(initialValue: Set(selected))
    }

    private var filtered: [CyanideAppInfo] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return apps }
        let q = trimmed.lowercased()
        return apps.filter {
            $0.name.lowercased().contains(q) ||
            $0.bundleID.lowercased().contains(q)
        }
    }

    var body: some View {
        List {
            if let footer, !footer.isEmpty {
                Section {
                    Text(L(footer))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            if loading {
                Section {
                    HStack {
                        Text("Loading apps...")
                        Spacer()
                        ProgressView()
                    }
                }
            } else if filtered.isEmpty {
                Section {
                    Text(L(query.isEmpty ? "No apps found." : "No matches."))
                        .foregroundColor(.secondary)
                }
            } else {
                Section {
                    ForEach(filtered) { app in
                        Button {
                            tapped(app)
                        } label: {
                            HStack(spacing: 12) {
                                if let icon = app.icon {
                                    Image(uiImage: icon)
                                        .resizable()
                                        .frame(width: 38, height: 38)
                                        .clipShape(RoundedRectangle(cornerRadius: 9))
                                } else {
                                    Image(systemName: "app.dashed")
                                        .frame(width: 38, height: 38)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.name)
                                        .font(.headline)
                                        .foregroundColor(.primary)
                                    Text(app.bundleID)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if selection.contains(app.bundleID) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(.accentColor)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
        .navigationTitle(title)
        .toolbar {
            if allowsMultipleSelection {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onChange(orderedSelection())
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            DispatchQueue.global(qos: .userInitiated).async {
                let scanned = CyanideAppScanner.scanInstalledApps(includeIcons: true)
                DispatchQueue.main.async {
                    apps = scanned
                    loading = false
                }
            }
        }
    }

    private func orderedSelection() -> [String] {
        var ordered: [String] = []
        for app in apps where selection.contains(app.bundleID) {
            if !ordered.contains(app.bundleID) { ordered.append(app.bundleID) }
        }
        for id in selection where !ordered.contains(id) { ordered.append(id) }
        return ordered
    }

    private func tapped(_ app: CyanideAppInfo) {
        if allowsMultipleSelection {
            if selection.contains(app.bundleID) {
                selection.remove(app.bundleID)
            } else {
                selection.insert(app.bundleID)
            }
            onChange(orderedSelection())
        } else {
            selection = [app.bundleID]
            onChange([app.bundleID])
            dismiss()
        }
    }
}

struct AppPickerDemoView: View {
    @State private var selected: [String] = []

    var body: some View {
        List {
            Section {
                NavigationLink(destination: CyanideAppPickerView(
                    title: "Choose Apps",
                    footer: "Tap apps to select them.",
                    selected: selected,
                    allowsMultipleSelection: true
                ) { ids in
                    selected = ids
                }) {
                    Label("Open App Picker", systemImage: "square.grid.2x2")
                }
            } header: {
                HeaderLabel(text: "Picker", icon: "app.badge")
            }
            Section {
                if selected.isEmpty {
                    Text("No apps selected.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(selected, id: \.self) { id in
                        Text(id)
                            .font(.system(.footnote, design: .monospaced))
                    }
                }
            } header: {
                HeaderLabel(text: "Selected", icon: "checkmark.circle")
            }
        }
        .navigationTitle("App Picker")
    }
}
