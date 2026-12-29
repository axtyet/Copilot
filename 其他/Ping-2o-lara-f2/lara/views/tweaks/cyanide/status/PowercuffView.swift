//
//  PowercuffView.swift
//  lara — System: thermal CPU/GPU underclock via thermalmonitord.
//  Logic ported from Cyanide / rpetrich's Powercuff (AGPL-3.0).
//

import SwiftUI

struct PowercuffView: View {
    @ObservedObject var mgr: laramgr
    @AppStorage("cy.powercuff.level") private var level: String = "nominal"
    @State private var status = ""
    @State private var working = false

    private let levels: [(String, String)] = [
        ("off", "Off (reset thermal simulation)"),
        ("nominal", "Nominal"),
        ("light", "Light"),
        ("moderate", "Moderate"),
        ("heavy", "Heavy")
    ]

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Thermal Level"), icon: "thermometer")) {
                ForEach(levels, id: \.0) { item in
                    Button {
                        level = item.0
                    } label: {
                        HStack {
                            Text(L(item.1))
                            Spacer()
                            if level == item.0 {
                                Image(systemName: "checkmark").foregroundColor(.accentColor)
                            }
                        }
                    }
                }
            }

            Section(header: HeaderLabel(text: L("Actions"), icon: "wrench.and.screwdriver")) {
                Button {
                    apply(level)
                } label: {
                    if working {
                        HStack {
                            Text(L("Applying…"))
                            Spacer()
                            ProgressView()
                        }
                    } else {
                        Label(L("Apply Powercuff Level"), systemImage: "bolt.fill")
                    }
                }
                .disabled(working || !mgr.dsready)
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundColor(.secondary)
                }
            }

            CyanideStatusLogBox()
        }
        .navigationTitle("Powercuff")
        .onAppear { cySyncVarRW(mgr) }
    }

    private func apply(_ lvl: String) {
        working = true
        status = L("Attaching to thermalmonitord…")
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = lvl.withCString { cy_powercuff_apply($0) }
            DispatchQueue.main.async {
                working = false
                status = ok ? LF("Applied thermal level: %@.", lvl) : L("Powercuff failed. Check the log.")
                mgr.logmsg("[Powercuff] \(lvl) ok=\(ok)")
            }
        }
    }
}
