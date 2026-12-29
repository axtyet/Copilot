//
//  KillAllAppsView.swift
//  lara — Experimental: ask SpringBoard to close all running user apps.
//  Logic ported from Cyanide's killallapps (AGPL-3.0), runtime selector probing
//  only (no static addresses or hardcoded offsets).
//

import SwiftUI

struct KillAllAppsView: View {
    @ObservedObject var mgr: laramgr
    @State private var status = ""
    @State private var working = false

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Actions"), icon: "xmark.app")) {
                Button(role: .destructive) {
                    killAll()
                } label: {
                    if working {
                        HStack { Text(L("Closing apps…")); Spacer(); ProgressView() }
                    } else {
                        Label(L("Close All Running Apps"), systemImage: "xmark.circle.fill")
                    }
                }
                .disabled(working || !mgr.rcready)
                Button {
                    cy_killallapps_forget()
                    status = L("Forgot saved state.")
                } label: {
                    Label(L("Forget Saved State"), systemImage: "xmark.circle")
                }
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundColor(.secondary)
                }
            }
            Section(footer: Text(L("Uses SpringBoard's own application controller to ask each user app to exit, skipping lara, SpringBoard and system UI services. No static addresses are used."))) { EmptyView() }
            CyanideStatusLogBox()
        }
        .navigationTitle("Kill All Apps")
        .onAppear { cySyncVarRW(mgr) }
    }

    private func killAll() {
        guard let proc = cyProcPtr(mgr) else { status = L("RemoteCall on SpringBoard is not ready."); return }
        working = true
        status = L("Closing apps…")
        DispatchQueue.global(qos: .userInitiated).async {
            var killed: Int32 = 0
            let ok = cy_killallapps_apply(proc, &killed)
            DispatchQueue.main.async {
                working = false
                status = ok ? LF("Closed %d app(s).", killed) : L("Incomplete or failed. Check the log.")
                mgr.logmsg("[KillAllApps] ok=\(ok) killed=\(killed)")
            }
        }
    }
}
