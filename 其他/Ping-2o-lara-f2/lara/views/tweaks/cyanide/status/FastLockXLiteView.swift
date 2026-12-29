//
//  FastLockXLiteView.swift
//  lara — Experimental: Face ID retry pulse / unlock helper.
//  Logic ported from Cyanide's fastlockx_lite (AGPL-3.0); uses lara's RemoteCall.
//

import SwiftUI

struct FastLockXLiteView: View {
    @ObservedObject var mgr: laramgr
    @AppStorage("cy.flx.pulse") private var pulse: Bool = true
    @AppStorage("cy.flx.unlock") private var attemptUnlock: Bool = false
    @AppStorage("cy.flx.blockMusic") private var blockMusic: Bool = true
    @AppStorage("cy.flx.blockFlash") private var blockFlash: Bool = true
    @AppStorage("cy.flx.blockLPM") private var blockLPM: Bool = false
    @AppStorage("cy.flx.diag") private var diag: Bool = false
    @AppStorage("cy.flx.interval") private var interval: Double = 1.0
    @State private var status = ""
    @State private var working = false

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Options"), icon: "faceid")) {
                Toggle(L("Pulse Face ID Retry"), isOn: $pulse)
                Toggle(L("Attempt Unlock"), isOn: $attemptUnlock)
                Toggle(L("Block on Music"), isOn: $blockMusic)
                Toggle(L("Block on Flashlight"), isOn: $blockFlash)
                Toggle(L("Block on Low Power Mode"), isOn: $blockLPM)
                Toggle(L("Diagnostic Logging"), isOn: $diag)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L("Retry Interval"))
                        Spacer()
                        Text(String(format: "%.1fs", interval)).foregroundColor(.secondary).monospaced()
                    }
                    Slider(value: $interval, in: 0.2...5.0, step: 0.1)
                }
            }

            Section(header: HeaderLabel(text: L("Actions"), icon: "wrench.and.screwdriver")) {
                Button {
                    run { cy_fastlockx_probe($0) }
                } label: {
                    Label(L("Probe SpringBoard"), systemImage: "magnifyingglass")
                }
                .disabled(working || !mgr.rcready)
                Button {
                    run { cy_fastlockx_run($0, pulse, attemptUnlock, blockMusic, blockFlash, blockLPM, diag, interval) }
                } label: {
                    Label(L("Run Once"), systemImage: "play.fill")
                }
                .disabled(working || !mgr.rcready)
                Button {
                    run { cy_fastlockx_always_on($0, true, pulse, attemptUnlock, blockMusic, blockFlash, blockLPM, diag, interval) }
                } label: {
                    Label(L("Enable Always-On Retry"), systemImage: "clock.arrow.circlepath")
                }
                .disabled(working || !mgr.rcready)
                Button(role: .destructive) {
                    run { cy_fastlockx_always_on($0, false, pulse, attemptUnlock, blockMusic, blockFlash, blockLPM, diag, interval) }
                } label: {
                    Label(L("Disable Always-On Retry"), systemImage: "stop.fill")
                }
                .disabled(working || !mgr.rcready)
                Button {
                    run { cy_fastlockx_set_active($0, true) }
                } label: {
                    Label(L("Mark Always-On Active"), systemImage: "checkmark.circle")
                }
                .disabled(working || !mgr.rcready)
                Button {
                    run { cy_fastlockx_set_active($0, false) }
                } label: {
                    Label(L("Mark Always-On Inactive"), systemImage: "pause.circle")
                }
                .disabled(working || !mgr.rcready)
                Button {
                    run { cy_fastlockx_attempt_unlock($0, diag) }
                } label: {
                    Label(L("Attempt Unlock Now"), systemImage: "lock.open")
                }
                .disabled(working || !mgr.rcready)
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundColor(.secondary)
                }
            }

            Section(footer: Text(L("Manual/test helper. It does not inject hooks; it asks SpringBoard to pulse Face ID retry and optionally unlock. Always-On schedules timers in SpringBoard until disabled or respring."))) {
                EmptyView()
            }

            CyanideStatusLogBox()
        }
        .navigationTitle("FastLockX Lite")
        .onAppear { cySyncVarRW(mgr) }
    }

    private func run(_ work: @escaping (UnsafeMutableRawPointer) -> Bool) {
        guard let proc = cyProcPtr(mgr) else { status = L("RemoteCall on SpringBoard is not ready."); return }
        working = true
        status = L("Working…")
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = work(proc)
            DispatchQueue.main.async {
                working = false
                status = ok ? L("Done.") : L("Action failed. Check the log.")
                mgr.logmsg("[FastLockX Lite] action ok=\(ok)")
            }
        }
    }
}
