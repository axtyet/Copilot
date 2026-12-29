//
//  ZeroBacklightFadeView.swift
//  lara-f2 — Cyanide Home/SpringBoard port (AGPL-3.0, kolbicz/Cyanide)
//

import SwiftUI

struct ZeroBacklightFadeView: View {
    @ObservedObject var mgr: laramgr
    @State private var running = false
    @State private var status = ""

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "Zero Backlight Fade", icon: "sun.min"),
                    footer: Text("Zeros _backlightFadeDuration on all SBScreenWakeAnimationController animation settings. Current SpringBoard session; undo restores the journaled values.")) {
                CyanideHomeRunButton(title: "Zero Backlight Fade", systemImage: "sun.min.fill",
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
        .navigationTitle("Zero Backlight Fade")
        .onAppear { CyanideHomeRuntime.bootstrap() }
    }

    private func apply() {
        running = true
        status = L("Zeroing backlight fade…")
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Zero Backlight Fade") {
            ch_zero_backlight_fade()
        } completion: { ok in
            running = false
            status = ok ? L("Backlight fade zeroed.")
                        : L("Zero Backlight Fade failed. Check the log.")
        }
    }

    private func undo() {
        running = true
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Undo Zero Backlight Fade") {
            _ = ch_tweak_undo_i(4)
            return true
        } completion: { _ in
            running = false
            status = L("Undo completed.")
        }
    }
}
