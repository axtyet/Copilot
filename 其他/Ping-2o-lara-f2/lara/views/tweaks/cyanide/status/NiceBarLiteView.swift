//
//  NiceBarLiteView.swift
//  lara — Status Bar: configurable text slots around the notch / Dynamic Island.
//  Logic ported from Cyanide (AGPL-3.0); uses lara's RemoteCall.
//

import SwiftUI

struct NiceBarLiteView: View {
    @ObservedObject var mgr: laramgr
    @AppStorage("cy.nicebar.celsius") private var celsius: Bool = true
    @AppStorage("cy.nicebar.refresh") private var refresh: Double = 1.0

    @State private var kinds: [Int] = [3, 2, 2, 2, 2]
    @State private var systemItems: [Int] = [5, 0, 1, 3, 2]
    @State private var texts: [String] = ["", "", "", "", ""]
    @State private var timeFormats: [String] = ["HH:mm", "HH:mm", "HH:mm", "HH:mm", "HH:mm"]
    @State private var weathers: [String] = ["", "", "", "", ""]
    @State private var languages: [String] = ["en", "en", "en", "en", "en"]
    @State private var running = false
    @State private var lastResult = ""
    @State private var timer: Timer?
    @State private var inFlight = false

    private let slotNames = [
        L("Top Left"), L("Top Right"), L("Bottom Left"), L("Bottom Right"), L("Bottom Center")
    ]
    private let kindNames = [
        L("Off"), L("Custom Text"), L("System"), L("Date / Time"), L("Weather")
    ]
    private let systemNames = [
        L("Battery Temp"), L("Free RAM"), L("Battery"), L("Network Speed"), L("Uptime"),
        L("Date"), L("Lunar Date"), L("Today Traffic"), L("Current IP"), L("Free Disk"),
        L("Thermal State")
    ]

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Status"), icon: "character.cursor.ibeam")) {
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

            Section(header: HeaderLabel(text: L("Options"), icon: "slider.horizontal.3")) {
                Toggle(L("Celsius"), isOn: $celsius)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L("Refresh Interval"))
                        Spacer()
                        Text(String(format: "%.1fs", refresh)).foregroundColor(.secondary).monospaced()
                    }
                    Slider(value: $refresh, in: 0.5...5.0, step: 0.5)
                }
            }

            ForEach(0..<5, id: \.self) { i in
                Section(header: HeaderLabel(text: slotNames[i], icon: "square.split.2x1")) {
                    Picker(L("Content"), selection: $kinds[i]) {
                        ForEach(0..<kindNames.count, id: \.self) { k in
                            Text(kindNames[k]).tag(k)
                        }
                    }
                    if kinds[i] == 1 {
                        TextField(L("Custom Text"), text: $texts[i])
                    } else if kinds[i] == 2 {
                        Picker(L("System Item"), selection: $systemItems[i]) {
                            ForEach(0..<systemNames.count, id: \.self) { k in
                                Text(systemNames[k]).tag(k)
                            }
                        }
                    } else if kinds[i] == 3 {
                        TextField(L("Time Format"), text: $timeFormats[i])
                    } else if kinds[i] == 4 {
                        TextField(L("Weather Text"), text: $weathers[i])
                    }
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
        .navigationTitle("NiceBar Lite")
        .onDisappear { timer?.invalidate(); timer = nil }
        .onChange(of: mgr.rcready) { ready in
            if !ready { timer?.invalidate(); timer = nil; running = false }
        }
        .onAppear { cySyncVarRW(mgr) }
    }

    private func buildJSON() -> String {
        var slots: [[String: Any]] = []
        for i in 0..<5 {
            slots.append([
                "kind": kinds[i],
                "systemItem": systemItems[i],
                "customText": texts[i],
                "timeFormat": timeFormats[i],
                "weatherText": weathers[i],
                "systemLanguage": languages[i]
            ])
        }
        let obj: [String: Any] = [
            "celsius": celsius,
            "updateMask": 0,
            "slots": slots
        ]
        if let data = try? JSONSerialization.data(withJSONObject: obj),
           let s = String(data: data, encoding: .utf8) {
            return s
        }
        return "{}"
    }

    private func applyOnce() {
        guard !inFlight, mgr.rcready, !mgr.appInBackground, let proc = cyProcPtr(mgr) else {
            lastResult = L("RemoteCall on SpringBoard is not ready.")
            return
        }
        inFlight = true
        let json = buildJSON()
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = json.withCString { cy_nicebarlite_apply(proc, $0) }
            DispatchQueue.main.async {
                inFlight = false
                lastResult = ok ? L("Overlay updated.") : L("Overlay update failed. Check the log.")
                mgr.logmsg("[NiceBar Lite] apply ok=\(ok)")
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
            let ok = cy_nicebarlite_stop(proc)
            DispatchQueue.main.async {
                lastResult = ok ? L("Overlay stopped.") : L("Stop failed. Check the log.")
                mgr.logmsg("[NiceBar Lite] stop ok=\(ok)")
            }
        }
    }
}
