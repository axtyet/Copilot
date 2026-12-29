//
//  SystemInfoView.swift
//  lara
//
//  System Info UI (ported from Cyanide SystemInfoViewController, AGPL-3.0).
//

import SwiftUI

private enum SystemInfoSort: String, CaseIterable, Identifiable {
    case name = "Name"
    case app = "App size"
    case data = "Data size"
    case total = "Total size"

    var id: String { rawValue }
}

struct SystemInfoView: View {
    @ObservedObject private var mgr = laramgr.shared
    @State private var deviceRows: [SystemInfoRow] = []
    @State private var kernelRows: [SystemInfoRow] = []
    @State private var storageRows: [SystemInfoRow] = []
    @State private var batteryRows: [SystemInfoRow] = []
    @State private var batteryStatus = "Not read yet."
    @State private var readingBattery = false
    @State private var apps: [SystemInfoApp] = []
    @State private var appsStatus: String?
    @State private var scanningApps = false
    @State private var sort: SystemInfoSort = .total

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "Device", icon: "iphone")) {
                ForEach(deviceRows) { row in
                    LabeledContent(row.label, value: row.value)
                }
            }

            Section(header: HeaderLabel(text: "Kernel Access", icon: "cpu")) {
                ForEach(kernelRows) { row in
                    LabeledContent(row.label, value: row.value)
                }
            }

            Section {
                ForEach(batteryRows) { row in
                    LabeledContent(row.label, value: row.value)
                }
                Button {
                    readBattery()
                } label: {
                    HStack {
                        Label("Refresh Battery", systemImage: "battery.100.bolt")
                        Spacer()
                        if readingBattery { ProgressView() }
                    }
                }
                .disabled(readingBattery)
            } header: {
                HeaderLabel(text: "Battery", icon: "battery.75")
            } footer: {
                Text(L(batteryStatus))
            }

            Section(header: HeaderLabel(text: "Storage", icon: "internaldrive")) {
                ForEach(storageRows) { row in
                    LabeledContent(row.label, value: row.value)
                }
            }

            Section {
                Picker("Sort Apps By", selection: $sort) {
                    ForEach(SystemInfoSort.allCases) { s in
                        Text(L(s.rawValue)).tag(s)
                    }
                }
                .pickerStyle(.menu)
                Button {
                    scanApps()
                } label: {
                    HStack {
                        Label("Rescan Apps", systemImage: "arrow.clockwise")
                        Spacer()
                        if scanningApps { ProgressView() }
                    }
                }
                .disabled(scanningApps || !mgr.sbxready)
                if let appsStatus, !appsStatus.isEmpty {
                    Text(L(appsStatus))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                ForEach(sortedApps) { app in
                    HStack(spacing: 10) {
                        if let icon = app.icon {
                            Image(uiImage: icon)
                                .resizable()
                                .frame(width: 34, height: 34)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        } else {
                            Image(systemName: "app.dashed")
                                .frame(width: 34, height: 34)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name)
                                .font(.headline)
                            Text(app.bundleID)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            HStack(spacing: 8) {
                                Text("App \(cyFormatBytes(app.appBytes))")
                                Text("Data \(cyFormatBytes(app.dataBytes))")
                                if app.incomplete {
                                    Text("≥")
                                        .foregroundColor(.orange)
                                }
                            }
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        }
                        Spacer()
                        Text(cyFormatBytes(app.totalBytes))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                    }
                }
            } header: {
                HeaderLabel(text: apps.isEmpty ? "Apps" : "\(apps.count) Apps", icon: "square.grid.2x2")
            } footer: {
                Text("Installed apps only, app bundle plus data container. Shared App Group data and system apps are not included, so Settings can show larger numbers. \"≥\" marks an app whose folders couldn't all be read.")
            }
        }
        .navigationTitle("System Info")
        .onAppear {
            refreshLocal()
            readBattery()
            if mgr.sbxready && apps.isEmpty { scanApps() }
        }
        .onChange(of: mgr.dsready) { _ in refreshLocal() }
        .onChange(of: mgr.sbxready) { ready in
            if ready && apps.isEmpty { scanApps() }
        }
    }

    private var sortedApps: [SystemInfoApp] {
        switch sort {
        case .name:
            return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .app:
            return apps.sorted { $0.appBytes > $1.appBytes }
        case .data:
            return apps.sorted { $0.dataBytes > $1.dataBytes }
        case .total:
            return apps.sorted { $0.totalBytes > $1.totalBytes }
        }
    }

    private func refreshLocal() {
        deviceRows = SystemInfoLogic.deviceRows(mgr: mgr)
        kernelRows = SystemInfoLogic.kernelRows(mgr: mgr)
        storageRows = SystemInfoLogic.storageRows()
    }

    private func readBattery() {
        guard !readingBattery else { return }
        readingBattery = true
        batteryStatus = "Reading..."
        DispatchQueue.global(qos: .userInitiated).async {
            let result = SystemInfoLogic.batteryRows(mgr: mgr)
            DispatchQueue.main.async {
                readingBattery = false
                batteryRows = result.rows
                if result.rows.isEmpty {
                    batteryStatus = "Battery information is unavailable. Kernel access or an open RemoteCall session may be required."
                } else {
                    batteryStatus = "Read from AppleSmartBattery in \(result.source)."
                }
                refreshLocal()
            }
        }
    }

    private func scanApps() {
        guard !scanningApps, mgr.sbxready else { return }
        scanningApps = true
        appsStatus = "Calculating... this can take a moment"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = SystemInfoLogic.scanApps()
            DispatchQueue.main.async {
                scanningApps = false
                apps = result
                appsStatus = result.isEmpty ? "No apps could be read." : nil
                mgr.logmsg("(sysinfo) scanned \(result.count) app(s)")
            }
        }
    }
}
