//
//  SilentAutomationsView.swift
//  lara — Experimental: hide Shortcuts automation banners.
//  Logic ported from Cyanide (AGPL-3.0).
//

import SwiftUI

struct SilentAutomationsView: View {
    @ObservedObject var mgr: laramgr
    @State private var status = ""
    @State private var working = false
    @State private var authStatus: Int = -1

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Status"), icon: "bell.slash")) {
                HStack {
                    Text(L("Shortcuts notification setting"))
                    Spacer()
                    Text(authText(authStatus)).foregroundColor(.secondary)
                }
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundColor(.secondary)
                }
            }
            Section(header: HeaderLabel(text: L("Actions"), icon: "wrench.and.screwdriver")) {
                Button {
                    run(L("Hide"), hide: true)
                } label: {
                    Label(L("Hide Automation Banners"), systemImage: "bell.slash.fill")
                }
                .disabled(working || !mgr.rcready)
                Button {
                    run(L("Show"), hide: false)
                } label: {
                    Label(L("Show Shortcuts Notifications"), systemImage: "bell.fill")
                }
                .disabled(working || !mgr.rcready)
            }
            Section(footer: Text(L("Writes Shortcuts' notification authorization through SpringBoard's bulletin server. Automations still run; only the banner is hidden."))) { EmptyView() }
            CyanideStatusLogBox()
        }
        .navigationTitle("Silent Automations")
        .onAppear {
            cySyncVarRW(mgr)
            refreshStatus()
        }
    }

    private func authText(_ value: Int) -> String {
        switch value {
        case 1: return L("Denied (hidden)")
        case 2: return L("Authorized (shown)")
        case -1: return L("Not saved")
        default: return "\(value)"
        }
    }

    private func refreshStatus() {
        guard let proc = cyProcPtr(mgr) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let s = cy_silentautomations_status(proc)
            DispatchQueue.main.async { authStatus = s }
        }
    }

    private func run(_ label: String, hide: Bool) {
        guard let proc = cyProcPtr(mgr) else { status = L("RemoteCall on SpringBoard is not ready."); return }
        working = true
        status = L("Working…")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = cy_silentautomations_set(proc, hide)
            let now = cy_silentautomations_status(proc)
            DispatchQueue.main.async {
                working = false
                authStatus = now
                status = result == 0 ? LF("%@ saved.", label) : (result == 1 ? L("Sent; not yet saved.") : L("Failed or unsupported."))
                mgr.logmsg("[SilentAutomations] \(label) result=\(result) auth=\(now)")
            }
        }
    }
}
