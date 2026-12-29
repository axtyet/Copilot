//
//  StageStripView.swift
//  lara — Experimental: Stage Strip (shared engine with Dynamic Stage Lite).
//  Logic ported from Cyanide's stagestrip (AGPL-3.0); uses lara's RemoteCall.
//

import SwiftUI

struct StageStripView: View {
    @ObservedObject var mgr: laramgr
    @AppStorage("cy.stagestrip.slots") private var maxSlots: Int = 2
    @State private var status = ""
    @State private var working = false
    @State private var running = false

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Options"), icon: "sidebar.left")) {
                Stepper(LF("Strip slots: %d", maxSlots), value: $maxSlots, in: 1...4)
            }

            Section(header: HeaderLabel(text: L("Actions"), icon: "wrench.and.screwdriver")) {
                Button {
                    apply()
                } label: {
                    if working {
                        HStack { Text(L("Starting…")); Spacer(); ProgressView() }
                    } else {
                        Label(L("Start Stage Strip"), systemImage: "play.fill")
                    }
                }
                .disabled(working || !mgr.rcready)
                Button(role: .destructive) {
                    stop()
                } label: {
                    Label(L("Stop Stage Strip"), systemImage: "stop.fill")
                }
                .disabled(working || !mgr.rcready)
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundColor(.secondary)
                }
            }

            Section(footer: Text(L("Stage Strip shares the floating-window engine with Dynamic Stage Lite. Upstream keeps the visible left-edge sidebar disabled while the scene-compositing primitive is proven; this build exposes the same install/stop controls."))) {
                EmptyView()
            }

            CyanideStatusLogBox()
        }
        .navigationTitle("Stage Strip")
        .onAppear {
            cySyncVarRW(mgr)
            running = cy_stagestrip_running()
        }
    }

    private func apply() {
        guard let proc = cyProcPtr(mgr) else { status = L("RemoteCall on SpringBoard is not ready."); return }
        working = true
        status = L("Starting…")
        let slots = Int32(maxSlots)
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = cy_stagestrip_apply(proc, slots)
            if ok { cy_stagestrip_start_loop() }
            DispatchQueue.main.async {
                working = false
                running = cy_stagestrip_running()
                status = ok ? L("Stage Strip started.") : L("Start failed. Check the log.")
                mgr.logmsg("[StageStrip] apply ok=\(ok) slots=\(slots)")
            }
        }
    }

    private func stop() {
        let proc = cyProcPtr(mgr)
        working = true
        status = L("Stopping…")
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = cy_stagestrip_stop(proc)
            cy_stagestrip_forget()
            DispatchQueue.main.async {
                working = false
                running = cy_stagestrip_running()
                status = ok ? L("Stopped.") : L("Stop incomplete; respring to clear.")
                mgr.logmsg("[StageStrip] stop ok=\(ok)")
            }
        }
    }
}
