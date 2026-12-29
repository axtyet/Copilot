//
//  LocationServicesView.swift
//  lara — System: system-wide Location Services on/off.
//  Logic ported from Cyanide (AGPL-3.0); uses lara's RemoteCall.
//

import SwiftUI

struct LocationServicesView: View {
    @ObservedObject var mgr: laramgr
    @State private var enabled = false
    @State private var viaPrefs = false
    @State private var status = ""
    @State private var working = false

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Status"), icon: "location.fill")) {
                HStack {
                    Text(L("Location Services"))
                    Spacer()
                    Text(L(enabled ? "On" : "Off"))
                        .foregroundColor(enabled ? .green : .red)
                        .monospaced()
                }
                Button {
                    enabled = cy_locationservices_enabled() != 0
                    status = L("Refreshed.")
                } label: {
                    Label(L("Refresh State"), systemImage: "arrow.clockwise")
                }
            }

            Section(header: HeaderLabel(text: L("Actions"), icon: "wrench.and.screwdriver")) {
                Button {
                    setEnabled(true)
                } label: {
                    Label(L("Turn Location Services On"), systemImage: "location.fill")
                }
                .disabled(working || !mgr.dsready || enabled)
                Button(role: .destructive) {
                    setEnabled(false)
                } label: {
                    Label(L("Turn Location Services Off"), systemImage: "location.slash.fill")
                }
                .disabled(working || !mgr.dsready || !enabled)
                Toggle(L("Send via Preferences fallback"), isOn: $viaPrefs)
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundColor(.secondary)
                }
            }

            CyanideStatusLogBox()
        }
        .navigationTitle("Location Services")
        .onAppear {
            cySyncVarRW(mgr)
            enabled = cy_locationservices_enabled() != 0
        }
    }

    private func setEnabled(_ target: Bool) {
        working = true
        status = L("Sending request…")
        let proc = viaPrefs ? nil : cyProcPtr(mgr)
        let prefs = viaPrefs
        DispatchQueue.global(qos: .userInitiated).async {
            let callResult = cy_locationservices_set(proc, target, prefs)
            var changed = false
            if callResult != 0 {
                changed = cy_locationservices_wait(target, 8000)
            }
            let now = cy_locationservices_enabled() != 0
            DispatchQueue.main.async {
                working = false
                enabled = now
                if callResult == 0 {
                    status = L("Request was not sent (target unavailable).")
                } else if changed {
                    status = target ? L("Location Services turned on.") : L("Location Services turned off.")
                } else {
                    status = L("Request sent; state did not change yet. Open Settings once and retry.")
                }
                mgr.logmsg("[LocationServices] target=\(target) call=\(callResult) changed=\(changed) now=\(now)")
            }
        }
    }
}
