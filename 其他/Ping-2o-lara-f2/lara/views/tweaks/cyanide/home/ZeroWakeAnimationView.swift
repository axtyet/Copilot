//
//  ZeroWakeAnimationView.swift
//  lara-f2 — Cyanide Home/SpringBoard port (AGPL-3.0, kolbicz/Cyanide)
//

import SwiftUI

struct ZeroWakeAnimationView: View {
    @ObservedObject var mgr: laramgr
    @State private var running = false
    @State private var status = ""

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "Zero Wake Animation", icon: "bolt.slash"),
                    footer: Text("Zeros the screen wake animation durations and speeds in SBScreenWakeAnimationController. Current SpringBoard session; undo restores the journaled values.")) {
                CyanideHomeRunButton(title: "Zero Wake Animation", systemImage: "bolt.slash.fill",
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
        .navigationTitle("Zero Wake Animation")
        .onAppear { CyanideHomeRuntime.bootstrap() }
    }

    private func apply() {
        running = true
        status = L("Zeroing wake animation…")
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Zero Wake Animation") {
            ch_zero_wake_animation()
        } completion: { ok in
            running = false
            status = ok ? L("Wake animation zeroed.")
                        : L("Zero Wake Animation failed. Check the log.")
        }
    }

    private func undo() {
        running = true
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Undo Zero Wake Animation") {
            _ = ch_tweak_undo_i(3)
            return true
        } completion: { _ in
            running = false
            status = L("Undo completed.")
        }
    }
}
