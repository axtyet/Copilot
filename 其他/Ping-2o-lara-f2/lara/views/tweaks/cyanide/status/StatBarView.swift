//
//  StatBarView.swift
//  lara — Status Bar: battery temp + free RAM + CPU + network overlay.
//  Logic ported from Cyanide (AGPL-3.0); uses lara's RemoteCall.
//

import SwiftUI

struct StatBarView: View {
    @ObservedObject var mgr: laramgr
    @AppStorage("cy.statbar.celsius") private var celsius: Bool = true
    @AppStorage("cy.statbar.showNet") private var showNet: Bool = true
    @AppStorage("cy.statbar.showCPU") private var showCPU: Bool = true
    @AppStorage("cy.statbar.showLabels") private var showLabels: Bool = true
    @AppStorage("cy.statbar.networkOnly") private var networkOnly: Bool = false
    @AppStorage("cy.statbar.refresh") private var refresh: Double = 1.0

    @State private var running = false
    @State private var lastResult = ""
    @State private var timer: Timer?
    @State private var inFlight = false

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Status"), icon: "battery.75")) {
                HStack {
                    Text(L("Overlay"))
                    Spacer()
                    Text(L(running ? "Running" : "Stopped"))
                        .foregroundColor(running ? .green : .secondary)
                        .monospaced()
                }
                if !lastResult.isEmpty {
                    Text(lastResult)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Section(header: HeaderLabel(text: L("Display"), icon: "slider.horizontal.3")) {
                Toggle(L("Celsius"), isOn: $celsius)
                Toggle(L("Network Speed"), isOn: $showNet)
                Toggle(L("CPU Usage"), isOn: $showCPU)
                Toggle(L("Labels"), isOn: $showLabels)
                Toggle(L("Network Only"), isOn: $networkOnly)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L("Refresh Interval"))
                        Spacer()
                        Text(String(format: "%.1fs", refresh))
                            .foregroundColor(.secondary)
                            .monospaced()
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
        .navigationTitle("StatBar")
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
        let c = celsius, n = showNet, cpu = showCPU, lab = showLabels, only = networkOnly
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = cy_statbar_apply(proc, c, n, cpu, lab, only)
            DispatchQueue.main.async {
                inFlight = false
                lastResult = ok ? L("Overlay updated.") : L("Overlay update failed. Check the log.")
                mgr.logmsg("[StatBar] apply ok=\(ok)")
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
            let ok = cy_statbar_stop(proc)
            DispatchQueue.main.async {
                lastResult = ok ? L("Overlay stopped.") : L("Stop failed. Check the log.")
                mgr.logmsg("[StatBar] stop ok=\(ok)")
            }
        }
    }
}
