//
//  CylinderScriptViewerView.swift
//  lara-f2 — Cylinder port (MIT, ryannair05/Cylinder-Reborn)
//
//  Read-only Lua script viewer + one-frame validator using the embedded
//  Lua 5.5 runtime.
//

import SwiftUI

struct CylinderScriptViewerView: View {
    let effect: CylinderEffect
    @ObservedObject var prefs: CylinderPrefs
    @ObservedObject var catalog: CylinderCatalogModel
    @Environment(\.dismiss) private var dismiss

    @State private var source = ""
    @State private var testMessage = ""
    @State private var testing = false

    var body: some View {
        List {
            Section(header: HeaderLabel(text: effect.name, icon: "doc.text")) {
                HStack {
                    Text(L("Folder"))
                    Spacer()
                    Text(effect.folder + (effect.isBundled ? " (bundled)" : " (user)"))
                        .foregroundColor(.secondary)
                        .monospaced()
                }
                Button {
                    prefs.toggle(effect)
                } label: {
                    Text(prefs.isSelected(effect) ? L("Deselect Effect") : L("Select Effect"))
                }
                Button {
                    testing = true
                    testMessage = ""
                    catalog.validate(effect) { err in
                        testing = false
                        testMessage = err.map { "Error: \($0)" } ?? "OK: loaded and ran one synthetic frame."
                    }
                } label: {
                    HStack {
                        Text(L("Test Script"))
                        Spacer()
                        if testing { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(testing)
                if let broken = catalog.broken[effect.id] {
                    Text("Broken: \(broken)")
                        .font(.footnote)
                        .foregroundColor(.orange)
                }
                if !testMessage.isEmpty {
                    Text(testMessage)
                        .font(.footnote)
                        .foregroundColor(testMessage.hasPrefix("OK") ? .green : .red)
                        .textSelection(.enabled)
                }
            }

            Section(header: HeaderLabel(text: "Source", icon: "chevron.left.forwardslash.chevron.right")) {
                ScrollView {
                    Text(source.isEmpty ? L("Script source unavailable.") : source)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(.vertical, 4)
                }
                .frame(minHeight: 260)
            }
        }
        .navigationTitle(effect.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(L("Done")) { dismiss() }
            }
        }
        .onAppear {
            source = CylinderCatalogModel.source(for: effect)
        }
    }
}
