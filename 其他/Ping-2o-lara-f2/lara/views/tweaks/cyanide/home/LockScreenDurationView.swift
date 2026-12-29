//
//  LockScreenDurationView.swift
//  lara-f2 — Cyanide Home/SpringBoard port (AGPL-3.0, kolbicz/Cyanide)
//

import SwiftUI

struct LockScreenDurationView: View {
    @ObservedObject var mgr: laramgr
    @AppStorage("ch_lock_duration_seconds") private var secondsText: String = "30"
    @State private var running = false
    @State private var current: Int64 = 0
    @State private var status = ""

    private let sbPrefsPath = "/var/mobile/Library/Preferences/com.apple.springboard.plist"
    private let key = "SBMinimumLockscreenIdleTime"

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "Lock Screen Duration", icon: "timer"),
                    footer: Text("Extends the Lock Screen's own dim-then-sleep floor (separate from Settings > Auto-Lock). Writes SBMinimumLockscreenIdleTime into com.apple.springboard. Takes effect after a respring and persists across reboots. 0 or Remove restores stock.")) {
                HStack {
                    Text(L("Current value"))
                    Spacer()
                    Text(current > 0 ? "\(current)s" : L("Stock"))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
                TextField("Seconds", text: $secondsText)
                    .keyboardType(.numberPad)
                CyanideHomeRunButton(title: "Apply Duration", systemImage: "checkmark.circle",
                                     disabled: !(mgr.rcready || mgr.vfsready || mgr.sbxready), running: running) {
                    apply(remove: false)
                }
                CyanideHomeRunButton(title: "Remove (Restore Stock)", systemImage: "trash",
                                     disabled: !(mgr.rcready || mgr.vfsready || mgr.sbxready), running: running) {
                    apply(remove: true)
                }
                CyanideHomeRunButton(title: "Read Current Value", systemImage: "arrow.clockwise",
                                     disabled: !(mgr.rcready || mgr.vfsready || mgr.sbxready), running: running) {
                    readCurrent()
                }
            }
            CyanideHomeStatusBanner(text: status)
        }
        .navigationTitle("Lock Screen Duration")
        .onAppear {
            CyanideHomeRuntime.bootstrap()
            readCurrent()
        }
    }

    private func readCurrent() {
        if mgr.rcready, mgr.sbProc != nil {
            running = true
            CyanideHomeRuntime.runIntSpringBoard(mgr, name: "Read Lock Screen Duration") {
                Int(ch_read_lockscreen_duration())
            } completion: { value in
                running = false
                current = Int64(max(0, value))
                status = value < 0 ? L("Could not read the preference.")
                                   : (current > 0 ? LF("Current floor: %lld seconds.", current) : L("Stock (no floor set)."))
            }
        } else {
            let res = mgr.getplistvalue(path: sbPrefsPath, key: key)
            if res.ok, let num = res.value as? NSNumber {
                current = num.int64Value
                status = LF("Current floor: %lld seconds.", current)
            } else {
                current = 0
                status = L("Stock (no floor set).")
            }
        }
    }

    private func apply(remove: Bool) {
        let value = remove ? 0 : (Int64(secondsText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
        if !remove && value < 1 {
            status = L("Enter a duration of at least 1 second, or use Remove.")
            return
        }
        running = true
        status = L(remove ? "Removing lock screen floor…" : "Writing lock screen floor…")
        if mgr.rcready, let proc = mgr.sbProc {
            DispatchQueue.global(qos: .userInitiated).async {
                ch_remote_set_session(proc)
                let ok: Bool
                if remove {
                    ok = ch_clear_lockscreen_duration()
                } else {
                    ok = ch_extend_lockscreen_duration(value)
                }
                DispatchQueue.main.async {
                    running = false
                    mgr.logmsg("(ch) Lock Screen Duration \(remove ? "remove" : "set \(value)s") -> \(ok ? "ok" : "failed")")
                    if ok {
                        current = remove ? 0 : value
                        status = L("Preference written. Respring to apply.")
                    } else {
                        status = L("Failed to write the preference. Check the log.")
                    }
                }
            }
        } else {
            DispatchQueue.global(qos: .userInitiated).async {
                let result: (ok: Bool, message: String)
                if remove {
                    result = mgr.setplistvalue(path: sbPrefsPath, key: (key, nil), force: true)
                } else {
                    result = mgr.setplistvalue(path: sbPrefsPath, key: (key, NSNumber(value: value)), force: true)
                }
                if result.ok { lara_flush_cfprefsd() }
                DispatchQueue.main.async {
                    running = false
                    mgr.logmsg("(ch) Lock Screen Duration plist \(result.ok ? "ok" : "failed"): \(result.message)")
                    if result.ok {
                        current = remove ? 0 : value
                        status = L("Preference written. Respring to apply.")
                    } else {
                        status = result.message
                    }
                }
            }
        }
    }
}
