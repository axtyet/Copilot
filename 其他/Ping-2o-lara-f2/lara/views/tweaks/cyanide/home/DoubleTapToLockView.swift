//
//  DoubleTapToLockView.swift
//  lara-f2 — Cyanide Home/SpringBoard port (AGPL-3.0, kolbicz/Cyanide)
//

import SwiftUI

struct DoubleTapToLockView: View {
    @ObservedObject var mgr: laramgr
    @State private var running = false
    @State private var status = ""

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "Double-Tap to Lock", icon: "hand.tap"),
                    footer: Text("Installs transparent double-tap catchers on empty Home Screen page areas and on the Lock Screen main page. Double-tapping them simulates the Lock button press. Passcode window is excluded. Current SpringBoard session; undo removes the recognizers.")) {
                CyanideHomeRunButton(title: "Enable Double-Tap to Lock", systemImage: "lock",
                                     disabled: !mgr.rcready, running: running) {
                    apply()
                }
                CyanideHomeRunButton(title: "Undo (Remove Recognizers)", systemImage: "arrow.uturn.backward",
                                     disabled: !mgr.rcready, running: running) {
                    undo()
                }
            }
            CyanideHomeStatusBanner(text: status)
        }
        .navigationTitle("Double-Tap to Lock")
        .onAppear { CyanideHomeRuntime.bootstrap() }
    }

    private func apply() {
        running = true
        status = L("Installing double-tap recognizers…")
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Double-Tap to Lock") {
            ch_double_tap_to_lock()
        } completion: { ok in
            running = false
            status = ok ? L("Double-tap to lock enabled.")
                        : L("Double-Tap to Lock failed. Check the log.")
        }
    }

    private func undo() {
        running = true
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Undo Double-Tap to Lock") {
            _ = ch_tweak_undo_i(5)
            return true
        } completion: { _ in
            running = false
            status = L("Undo completed.")
        }
    }
}
