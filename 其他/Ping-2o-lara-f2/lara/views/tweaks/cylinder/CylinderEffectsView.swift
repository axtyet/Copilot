//
//  CylinderEffectsView.swift
//  lara-f2 — Cylinder port (MIT, ryannair05/Cylinder-Reborn)
//
//  Port of CLEffectsController: ordered multi-select list of effects grouped
//  by author folder, with selection order badges, Clear, script validation and
//  user-script import from /Library/Cylinder through lara's VFS reader.
//

import SwiftUI

struct CylinderEffectsView: View {
    @ObservedObject var mgr: laramgr
    @ObservedObject var prefs: CylinderPrefs
    @ObservedObject var catalog: CylinderCatalogModel

    @State private var searchText = ""
    @State private var viewing: CylinderEffect?
    @State private var importMessage = ""

    private var filtered: [CylinderEffect] {
        guard !searchText.isEmpty else { return catalog.effects }
        return catalog.effects.filter {
            $0.name.localizedCaseInsensitiveContains(searchText) ||
            $0.folder.localizedCaseInsensitiveContains(searchText)
        }
    }

    private var folders: [(folder: String, effects: [CylinderEffect])] {
        let grouped = Dictionary(grouping: filtered, by: { $0.folder })
        return grouped.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { ($0, grouped[$0] ?? []) }
    }

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "Selection", icon: "checklist"),
                    footer: Text("Tap an effect to toggle it. Multiple effects run in the numbered order shown; Clear removes all. Changes are saved automatically and clear the active formula.")) {
                HStack {
                    Text(L("Selected"))
                    Spacer()
                    Text("\(prefs.selected.count)")
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                }
                if !prefs.selected.isEmpty {
                    Text(prefs.selectedSummary)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                Button(role: .destructive) {
                    prefs.clearSelection()
                } label: {
                    Text(L("Clear"))
                }
                .disabled(prefs.selected.isEmpty)
            }

            Section(header: HeaderLabel(text: "Scripts", icon: "wrench.and.screwdriver"),
                    footer: Text("Bundled scripts are extracted to Application Support/Cylinder/bundled. User scripts can be imported from /Library/Cylinder with the VFS reader.")) {
                Button {
                    catalog.validateAll()
                } label: {
                    HStack {
                        Text(L("Validate All Scripts"))
                        Spacer()
                        if catalog.validating { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(catalog.validating || catalog.effects.isEmpty)
                Button {
                    importMessage = "Importing…"
                    catalog.importFromVFS(mgr: mgr) { msg in
                        importMessage = msg
                    }
                } label: {
                    Text(L("Import /Library/Cylinder Scripts (VFS)"))
                }
                .disabled(!mgr.vfsready)
                if !catalog.status.isEmpty {
                    Text(catalog.status)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                if !importMessage.isEmpty {
                    Text(importMessage)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }

            if catalog.effects.isEmpty {
                Section {
                    Text(catalog.loading ? L("Loading effects…") : L("No effects found. Reload from the Cylinder hub."))
                        .foregroundColor(.secondary)
                }
            }

            ForEach(folders, id: \.folder) { group in
                Section(header: HeaderLabel(text: group.folder, icon: "folder")) {
                    ForEach(group.effects) { effect in
                        effectRow(effect)
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: Text("Search effects"))
        .navigationTitle("Effects")
        .sheet(item: $viewing) { effect in
            NavigationStack {
                CylinderScriptViewerView(effect: effect, prefs: prefs, catalog: catalog)
            }
        }
    }

    @ViewBuilder
    private func effectRow(_ effect: CylinderEffect) -> some View {
        let selectedIndex = prefs.selectionIndex(effect)
        let broken = catalog.broken[effect.id]
        HStack(spacing: 12) {
            Button {
                prefs.toggle(effect)
            } label: {
                Image(systemName: selectedIndex != nil ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(selectedIndex != nil ? .accentColor : .secondary)
                    .font(.title3)
            }
            .buttonStyle(.plain)

            Button {
                prefs.toggle(effect)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(effect.name)
                            .foregroundColor(.primary)
                        if let broken {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.orange)
                                .accessibilityLabel(Text("Broken: \(broken)"))
                        }
                    }
                    Text(effect.folder + (effect.isBundled ? "" : " · user"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let selectedIndex {
                Text("\(selectedIndex + 1)")
                    .font(.caption.monospacedDigit().bold())
                    .foregroundColor(.white)
                    .frame(minWidth: 22, minHeight: 22)
                    .background(Circle().fill(Color.accentColor))
            }

            Button {
                viewing = effect
            } label: {
                Image(systemName: "doc.text")
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
        }
    }
}
