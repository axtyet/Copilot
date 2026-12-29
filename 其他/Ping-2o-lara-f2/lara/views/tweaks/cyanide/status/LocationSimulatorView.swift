//
//  LocationSimulatorView.swift
//  lara — System: CoreLocation static location simulator.
//  Logic ported from Cyanide (AGPL-3.0); uses lara's RemoteCall on a host app.
//

import SwiftUI

struct LocationSimulatorView: View {
    @ObservedObject var mgr: laramgr
    @AppStorage("cy.locsim.lat") private var latText: String = "37.3349"
    @AppStorage("cy.locsim.lon") private var lonText: String = "-122.0090"
    @AppStorage("cy.locsim.alt") private var altText: String = "10"
    @AppStorage("cy.locsim.hacc") private var haccText: String = "10"
    @AppStorage("cy.locsim.vacc") private var vaccText: String = "10"
    @AppStorage("cy.locsim.host") private var host: String = "Maps"
    @AppStorage("cy.locsim.launch") private var launchHost: Bool = true
    @AppStorage("cy.locsim.strict") private var strictHosts: Bool = false
    @State private var status = ""
    @State private var working = false

    private let presets: [(String, String, String)] = [
        ("Apple Park", "37.3349", "-122.0090"),
        ("Cupertino", "37.3318", "-122.0312"),
        ("London", "51.5074", "-0.1278"),
        ("Tokyo", "35.6762", "139.6503"),
        ("New York", "40.7128", "-74.0060")
    ]

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Coordinates"), icon: "location")) {
                TextField(L("Latitude"), text: $latText).keyboardType(.numbersAndPunctuation)
                TextField(L("Longitude"), text: $lonText).keyboardType(.numbersAndPunctuation)
                TextField(L("Altitude (m)"), text: $altText).keyboardType(.numbersAndPunctuation)
                TextField(L("Horizontal Accuracy (m)"), text: $haccText).keyboardType(.numbersAndPunctuation)
                TextField(L("Vertical Accuracy (m)"), text: $vaccText).keyboardType(.numbersAndPunctuation)
            }

            Section(header: HeaderLabel(text: L("Presets"), icon: "mappin.and.ellipse")) {
                ForEach(presets, id: \.0) { p in
                    Button(L(p.0)) {
                        latText = p.1
                        lonText = p.2
                    }
                }
            }

            Section(header: HeaderLabel(text: L("Host Process"), icon: "app.connected.to.app.below.fill")) {
                TextField(L("Host process"), text: $host)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Toggle(L("Launch host if needed (Maps)"), isOn: $launchHost)
                Toggle(L("Also target strict hosts"), isOn: $strictHosts)
            }

            Section(header: HeaderLabel(text: L("Actions"), icon: "wrench.and.screwdriver")) {
                Button {
                    apply()
                } label: {
                    if working {
                        HStack { Text(L("Working…")); Spacer(); ProgressView() }
                    } else {
                        Label(L("Simulate Location"), systemImage: "play.fill")
                    }
                }
                .disabled(working || !mgr.dsready)
                Button(role: .destructive) {
                    stop()
                } label: {
                    Label(L("Restore Real Location"), systemImage: "stop.fill")
                }
                .disabled(working || !mgr.dsready)
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundColor(.secondary)
                }
            }

            Section(footer: Text(L("Requires Apple Maps installed and set up when using Maps as the host. Only apps that respect simulated locations will use this point."))) {
                EmptyView()
            }

            CyanideStatusLogBox()
        }
        .navigationTitle("Location Simulator")
        .onAppear { cySyncVarRW(mgr) }
    }

    private func apply() {
        guard let lat = Double(latText), let lon = Double(lonText),
              let alt = Double(altText), let hacc = Double(haccText), let vacc = Double(vaccText) else {
            status = L("Invalid coordinates.")
            return
        }
        working = true
        status = L("Requesting location simulation…")
        let h = host, launch = launchHost, strict = strictHosts
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = h.withCString { cy_locationsim_apply(lat, lon, alt, hacc, vacc, $0, launch, strict) }
            DispatchQueue.main.async {
                working = false
                status = ok ? L("Simulation started.") : L("Simulation failed. Check the log.")
                mgr.logmsg("[LocationSim] apply ok=\(ok)")
            }
        }
    }

    private func stop() {
        working = true
        status = L("Restoring real location…")
        let h = host, launch = launchHost, strict = strictHosts
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = h.withCString { cy_locationsim_stop($0, launch, strict) }
            DispatchQueue.main.async {
                working = false
                status = ok ? L("Restore request sent.") : L("Restore failed. Check the log.")
                mgr.logmsg("[LocationSim] stop ok=\(ok)")
            }
        }
    }
}
