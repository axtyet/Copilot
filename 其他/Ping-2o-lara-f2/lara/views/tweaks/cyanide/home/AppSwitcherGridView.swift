//
//  AppSwitcherGridView.swift
//  lara-f2 — Cyanide Home/SpringBoard port (AGPL-3.0, kolbicz/Cyanide)
//

import SwiftUI

struct AppSwitcherGridView: View {
    @ObservedObject var mgr: laramgr
    @State private var running = false
    @State private var status = ""

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "App Switcher Grid", icon: "square.grid.2x2"),
                    footer: Text("Replaces SpringBoard's switcherStyle implementation with the grid style. Applies to the current SpringBoard session; respring restores stock.")) {
                CyanideHomeRunButton(title: "Enable Grid App Switcher", systemImage: "square.grid.2x2.fill",
                                     disabled: !mgr.rcready, running: running) {
                    run(apply: true)
                }
                CyanideHomeRunButton(title: "Restore Stock Switcher", systemImage: "arrow.uturn.backward",
                                     disabled: !mgr.rcready, running: running) {
                    run(apply: false)
                }
            }
            CyanideHomeStatusBanner(text: status)
        }
        .navigationTitle("App Switcher Grid")
        .onAppear { CyanideHomeRuntime.bootstrap() }
    }

    private func run(apply: Bool) {
        running = true
        status = L(apply ? "Enabling grid switcher…" : "Restoring stock switcher…")
        CyanideHomeRuntime.runSpringBoard(mgr, name: apply ? "App Switcher Grid" : "Restore App Switcher") {
            apply ? ch_appswitchergrid_apply() : ch_appswitchergrid_stop()
        } completion: { ok in
            running = false
            status = ok ? L(apply ? "Grid App Switcher enabled for this session."
                                  : "Stock App Switcher restored.")
                        : L("Operation failed or is unavailable on this SpringBoard build.")
        }
    }
}
