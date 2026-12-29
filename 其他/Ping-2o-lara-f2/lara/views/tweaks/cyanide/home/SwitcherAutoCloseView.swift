//
//  SwitcherAutoCloseView.swift
//  lara-f2 — Cyanide Home/SpringBoard port (AGPL-3.0, kolbicz/Cyanide)
//

import SwiftUI

struct SwitcherAutoCloseView: View {
    @ObservedObject var mgr: laramgr
    @AppStorage("ch_autoclose_bundles") private var bundleText: String = ""
    @State private var running = false
    @State private var status = ""

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "Auto-Close Switcher Cards", icon: "rectangle.stack.badge.minus"),
                    footer: Text("When one of these apps quits, SpringBoard removes its App Switcher card as if swiped away. Enter bundle IDs separated by commas or new lines. Set up in SpringBoard's memory; works for every launch until respring.")) {
                TextEditor(text: $bundleText)
                    .font(.system(.footnote, design: .monospaced))
                    .frame(minHeight: 90)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                CyanideHomeRunButton(title: "Apply Auto-Close List", systemImage: "checkmark.circle",
                                     disabled: !mgr.rcready, running: running) {
                    apply()
                }
                CyanideHomeRunButton(title: "Stop (Keep Cards)", systemImage: "stop.circle",
                                     disabled: !mgr.rcready, running: running) {
                    stop()
                }
            }
            CyanideHomeStatusBanner(text: status)
        }
        .navigationTitle("Switcher Auto-Close")
        .onAppear { CyanideHomeRuntime.bootstrap() }
    }

    private func apply() {
        let list = bundleText
        guard !list.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            status = L("Add at least one bundle ID.")
            return
        }
        running = true
        status = L("Registering exit observers…")
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Switcher Auto-Close") {
            ch_autoclose_apply(list)
        } completion: { ok in
            running = false
            status = ok ? L("Auto-close observers installed.")
                        : L("Could not install observers. Check the log.")
        }
    }

    private func stop() {
        running = true
        status = L("Removing observers…")
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Stop Switcher Auto-Close") {
            ch_autoclose_stop()
        } completion: { ok in
            running = false
            status = ok ? L("Switcher cards are kept again.") : L("Stop failed.")
        }
    }
}
