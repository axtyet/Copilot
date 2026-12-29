//
//  DisableAppLibraryView.swift
//  lara-f2 — Cyanide Home/SpringBoard port (AGPL-3.0, kolbicz/Cyanide)
//

import SwiftUI

struct DisableAppLibraryView: View {
    @ObservedObject var mgr: laramgr
    @State private var running = false
    @State private var status = ""

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "Disable App Library", icon: "square.grid.3x3.topleft.filled"),
                    footer: Text("Disables the App Library page/trailing controller in SpringBoard. Memory patch for the current SpringBoard session; respring restores stock. Undo puts the journaled values back without respringing.")) {
                CyanideHomeRunButton(title: "Disable App Library", systemImage: "eye.slash",
                                     disabled: !mgr.rcready, running: running) {
                    apply()
                }
                CyanideHomeRunButton(title: "Undo (Restore App Library)", systemImage: "arrow.uturn.backward",
                                     disabled: !mgr.rcready, running: running) {
                    undo()
                }
            }
            CyanideHomeStatusBanner(text: status)
        }
        .navigationTitle("Disable App Library")
        .onAppear { CyanideHomeRuntime.bootstrap() }
    }

    private func apply() {
        running = true
        status = L("Disabling App Library…")
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Disable App Library") {
            ch_disable_app_library()
        } completion: { ok in
            running = false
            status = ok ? L("App Library disabled for this SpringBoard session.")
                        : L("Disable App Library failed. Check the log.")
        }
    }

    private func undo() {
        running = true
        status = L("Undoing Disable App Library…")
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Undo Disable App Library") {
            _ = ch_tweak_undo_i(0)
            return true
        } completion: { _ in
            running = false
            status = L("Undo completed. Respring if the App Library page is still hidden.")
        }
    }
}
