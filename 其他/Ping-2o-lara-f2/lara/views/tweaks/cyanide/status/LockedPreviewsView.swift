//
//  LockedPreviewsView.swift
//  lara — Experimental: show notification previews for Face ID-locked apps.
//  Logic ported from Cyanide (AGPL-3.0).
//

import SwiftUI

struct LockedPreviewsView: View {
    @ObservedObject var mgr: laramgr
    @State private var status = ""
    @State private var working = false
    @State private var relockPending = false

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Status"), icon: "bell.badge")) {
                HStack {
                    Text(L("Relock pending"))
                    Spacer()
                    Text(L(relockPending ? "Yes" : "No")).foregroundColor(.secondary).monospaced()
                }
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundColor(.secondary)
                }
            }
            Section(header: HeaderLabel(text: L("Actions"), icon: "wrench.and.screwdriver")) {
                Button {
                    run(L("Apply")) { cy_lockedpreviews_apply($0) }
                } label: {
                    Label(L("Show Locked App Previews"), systemImage: "eye")
                }
                .disabled(working || !mgr.rcready)
                Button(role: .destructive) {
                    run(L("Stop")) { cy_lockedpreviews_stop($0) }
                } label: {
                    Label(L("Lock Previews Again"), systemImage: "lock")
                }
                .disabled(working || !mgr.rcready)
                Button {
                    cy_lockedpreviews_forget()
                    status = L("Forgot saved state.")
                } label: {
                    Label(L("Forget Saved State"), systemImage: "xmark.circle")
                }
            }
            Section(footer: Text(L("Makes BulletinBoard treat Face ID-protected apps as unlocked for preview settings. Opening the app still requires Face ID."))) { EmptyView() }
            CyanideStatusLogBox()
        }
        .navigationTitle("Locked App Previews")
        .onAppear {
            cySyncVarRW(mgr)
            relockPending = cy_lockedpreviews_relock_pending()
        }
    }

    private func run(_ label: String, _ work: @escaping (UnsafeMutableRawPointer) -> Bool) {
        guard let proc = cyProcPtr(mgr) else { status = L("RemoteCall on SpringBoard is not ready."); return }
        working = true
        status = L("Working…")
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = work(proc)
            DispatchQueue.main.async {
                working = false
                relockPending = cy_lockedpreviews_relock_pending()
                status = ok ? LF("%@ succeeded.", label) : LF("%@ failed. Check the log.", label)
                mgr.logmsg("[LockedPreviews] \(label) ok=\(ok)")
            }
        }
    }
}
