//
//  CylinderFormulasView.swift
//  lara-f2 — Cylinder port (MIT, ryannair05/Cylinder-Reborn)
//
//  Port of CLFormulasController: save the current ordered selection as a
//  named formula, apply a formula (replaces the current effects), delete one.
//

import SwiftUI

struct CylinderFormulasView: View {
    @ObservedObject var prefs: CylinderPrefs
    @ObservedObject var catalog: CylinderCatalogModel

    @State private var showCreateAlert = false
    @State private var newName = ""
    @State private var message = ""

    private var formulaNames: [String] {
        prefs.formulas.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "Current Selection", icon: "checklist"),
                    footer: Text("A new formula saves whatever effects are selected right now. Selecting a formula replaces the current effects with the formula's saved effect list.")) {
                Text(prefs.selectedSummary)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                if let selectedFormula = prefs.selectedFormula {
                    HStack {
                        Text(L("Active Formula"))
                        Spacer()
                        Text(selectedFormula).foregroundColor(.secondary)
                    }
                }
                Button {
                    if prefs.selected.isEmpty {
                        message = "You have no effects enabled. Select effects in the Effects Library first."
                    } else {
                        newName = ""
                        showCreateAlert = true
                    }
                } label: {
                    Text(L("Create New Formula"))
                }
                if !message.isEmpty {
                    Text(message)
                        .font(.footnote)
                        .foregroundColor(.orange)
                }
            }

            Section(header: HeaderLabel(text: "Formulas", icon: "function")) {
                if formulaNames.isEmpty {
                    Text(L("No formulas yet."))
                        .foregroundColor(.secondary)
                }
                ForEach(formulaNames, id: \.self) { name in
                    let effects = prefs.formulas[name] ?? []
                    Button {
                        prefs.applyFormula(named: name)
                        message = ""
                    } label: {
                        HStack {
                            Image(systemName: prefs.selectedFormula == name ? "checkmark.circle.fill" : "circle")
                                .foregroundColor(prefs.selectedFormula == name ? .accentColor : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(name).foregroundColor(.primary)
                                Text(effects.map { $0["effect"] ?? "?" }.joined(separator: ", "))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Text("\(effects.count)")
                                .font(.caption.monospacedDigit())
                                .foregroundColor(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            prefs.deleteFormula(named: name)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .navigationTitle("Formulas")
        .alert("Create Formula", isPresented: $showCreateAlert) {
            TextField("Formula name", text: $newName)
            Button("Create") {
                let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    message = "You didn't type anything."
                } else if prefs.formulas[trimmed] != nil {
                    message = "A formula with that name already exists. Delete it first or choose another name."
                } else {
                    prefs.createFormula(named: trimmed)
                    message = "Created formula \"\(trimmed)\"."
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The new formula will have whatever effects you have enabled right now.")
        }
    }
}
