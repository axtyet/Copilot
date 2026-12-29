//
//  DisableIconFlyInView.swift
//  lara-f2 — Cyanide Home/SpringBoard port (AGPL-3.0, kolbicz/Cyanide)
//

import SwiftUI

struct DisableIconFlyInView: View {
    @ObservedObject var mgr: laramgr
    @State private var running = false
    @State private var status = ""

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "Disable Icon Fly-In", icon: "arrow.down.right.and.arrow.up.left"),
                    footer: Text("Patches SBCoverSheetPresentationManager's icon fly-in spring parameters so unlocking does not play the icon fly-in animation. Current SpringBoard session; respring restores stock.")) {
                CyanideHomeRunButton(title: "Disable Icon Fly-In", systemImage: "eye.slash",
                                     disabled: !mgr.rcready, running: running) {
                    apply()
                }
                CyanideHomeRunButton(title: "Undo", systemImage: "arrow.uturn.backward",
                                     disabled: !mgr.rcready, running: running) {
                    undo()
                }
            }
            CyanideHomeStatusBanner(text: status)
        }
        .navigationTitle("Disable Icon Fly-In")
        .onAppear { CyanideHomeRuntime.bootstrap() }
    }

    private func apply() {
        running = true
        status = L("Disabling icon fly-in…")
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Disable Icon Fly-In") {
            ch_disable_icon_fly_in()
        } completion: { ok in
            running = false
            status = ok ? L("Icon fly-in disabled for this session.")
                        : L("Disable Icon Fly-In failed. Check the log.")
        }
    }

    private func undo() {
        running = true
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Undo Disable Icon Fly-In") {
            _ = ch_tweak_undo_i(1)
            return true
        } completion: { _ in
            running = false
            status = L("Undo completed.")
        }
    }
}
