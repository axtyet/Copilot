//
//  HideNewAppDotsView.swift
//  lara-f2 — Cyanide Home/SpringBoard port (AGPL-3.0, kolbicz/Cyanide)
//

import SwiftUI

struct HideNewAppDotsView: View {
    @ObservedObject var mgr: laramgr
    @State private var running = false
    @State private var status = ""

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "Hide New App Dots", icon: "app.badge"),
                    footer: Text("Clears the blue \"new\" / \"updated\" dots from apps and makes SBApplication report none until the next respring. Current SpringBoard session; undo restores journaled values.")) {
                CyanideHomeRunButton(title: "Hide New App Dots", systemImage: "eye.slash",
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
        .navigationTitle("Hide New App Dots")
        .onAppear { CyanideHomeRuntime.bootstrap() }
    }

    private func apply() {
        running = true
        status = L("Hiding new app dots…")
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Hide New App Dots") {
            ch_hide_new_app_dots()
        } completion: { ok in
            running = false
            status = ok ? L("New app dots hidden for this session.")
                        : L("Hide New App Dots failed or was partial. Check the log.")
        }
    }

    private func undo() {
        running = true
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Undo Hide New App Dots") {
            _ = ch_tweak_undo_i(2)
            return true
        } completion: { _ in
            running = false
            status = L("Undo completed.")
        }
    }
}
