//
//  NSBarView.swift
//  lara — Status Bar: network speed overlay.
//  Logic ported from Cyanide (AGPL-3.0); uses lara's RemoteCall.
//

import SwiftUI

struct NSBarView: View {
    @ObservedObject var mgr: laramgr
    @AppStorage("cy.nsbar.position") private var position: Int = 0
    @AppStorage("cy.nsbar.refresh") private var refresh: Double = 1.0

    @State private var running = false
    @State private var lastResult = ""
    @State private var timer: Timer?
    @State private var inFlight = false

    private let positions = [
        L("Top Left"), L("Bottom Left"), L("Top Right"), L("Bottom Right"), L("Center")
    ]

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Status"), icon: "wifi")) {
                HStack {
                    Text(L("Overlay"))
                    Spacer()
                    Text(L(running ? "Running" : "Stopped"))
                        .foregroundColor(running ? .green : .secondary)
                        .monospaced()
                }
                if !lastResult.isEmpty {
                    Text(lastResult).font(.caption).foregroundColor(.secondary)
                }
            }

            Section(header: HeaderLabel(text: L("Layout"), icon: "rectangle.3.group")) {
                Picker(L("Position"), selection: $position) {
                    ForEach(0..<positions.count, id: \.self) { i in
                        Text(positions[i]).tag(i)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L("Refresh Interval"))
                        Spacer()
                        Text(String(format: "%.1fs", refresh)).foregroundColor(.secondary).monospaced()
                    }
                    Slider(value: $refresh, in: 0.5...5.0, step: 0.5)
                }
            }

            Section(header: HeaderLabel(text: L("Actions"), icon: "wrench.and.screwdriver")) {
                Button {
                    start()
                } label: {
                    Label(L("Apply / Start Overlay"), systemImage: "play.fill")
                }
                .disabled(!mgr.rcready)
                Button {
                    applyOnce()
                } label: {
                    Label(L("Update Once"), systemImage: "arrow.clockwise")
                }
                .disabled(!mgr.rcready)
                Button(role: .destructive) {
                    stop()
                } label: {
                    Label(L("Stop Overlay"), systemImage: "stop.fill")
                }
                .disabled(!mgr.rcready)
            }

            CyanideStatusLogBox()
        }
        .navigationTitle("NSBar")
        .onDisappear { timer?.invalidate(); timer = nil }
        .onChange(of: mgr.rcready) { ready in
            if !ready { timer?.invalidate(); timer = nil; running = false }
        }
        .onAppear { cySyncVarRW(mgr) }
    }

    private func applyOnce() {
        guard !inFlight, mgr.rcready, !mgr.appInBackground, let proc = cyProcPtr(mgr) else {
            lastResult = L("RemoteCall on SpringBoard is not ready.")
            return
        }
        inFlight = true
        let pos = Int32(position)
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = cy_nsbar_apply(proc, pos)
            DispatchQueue.main.async {
                inFlight = false
                lastResult = ok ? L("Overlay updated.") : L("Overlay update failed. Check the log.")
                mgr.logmsg("[NSBar] apply ok=\(ok)")
            }
        }
    }

    private func start() {
        guard mgr.rcready else { return }
        timer?.invalidate()
        running = true
        applyOnce()
        timer = Timer.scheduledTimer(withTimeInterval: max(0.5, refresh), repeats: true) { _ in
            applyOnce()
        }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        running = false
        guard let proc = cyProcPtr(mgr) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = cy_nsbar_stop(proc)
            DispatchQueue.main.async {
                lastResult = ok ? L("Overlay stopped.") : L("Stop failed. Check the log.")
                mgr.logmsg("[NSBar] stop ok=\(ok)")
            }
        }
    }
}
