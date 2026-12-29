//
//  CacheCleanerView.swift
//  lara
//
//  Cache Cleaner UI (ported from Cyanide CleanerViewController, AGPL-3.0).
//

import SwiftUI

struct CacheCleanerView: View {
    @ObservedObject private var mgr = laramgr.shared
    @State private var apps: [CleanerItem] = []
    @State private var customItems: [CleanerItem] = []
    @State private var crashItem: CleanerItem?
    @State private var customTargets: [CleanerCustomTarget] = []
    @State private var scanning = false
    @State private var cleaning = false
    @State private var status: String?
    @State private var showCleanConfirm = false
    @State private var showAddTarget = false
    @State private var lastFreed: UInt64 = 0

    private var allItems: [CleanerItem] {
        apps + customItems + (crashItem.map { [$0] } ?? [])
    }

    private var selectedItems: [CleanerItem] {
        allItems.filter(\.selected)
    }

    private var selectedCount: Int { selectedItems.count }
    private var selectedBytes: UInt64 { selectedItems.reduce(0) { $0 + $1.totalBytes } }
    private var totalBytes: UInt64 { allItems.reduce(0) { $0 + $1.totalBytes } }

    var body: some View {
        List {
            Section {
                if !mgr.sbxready {
                    Text("Sandbox escape is not ready. Run Initialize System first to read and clean app containers.")
                        .foregroundColor(.secondary)
                } else {
                    Label("Sandbox escape ready", systemImage: "checkmark.circle")
                        .foregroundColor(.green)
                }
                if let status, !status.isEmpty {
                    Text(L(status))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                if scanning {
                    HStack {
                        Text("Scanning app containers...")
                        Spacer()
                        ProgressView()
                    }
                } else {
                    HStack {
                        Text("Selected")
                        Spacer()
                        Text("\(selectedCount) item(s), \(cyFormatBytes(selectedBytes))")
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                    HStack {
                        Text("Reclaimable")
                        Spacer()
                        Text(cyFormatBytes(totalBytes))
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                }
            } header: {
                HeaderLabel(text: "Summary", icon: "trash.fill")
            } footer: {
                Text("Only app Library/Caches and tmp folders, exact crash-log roots, and custom targets you add are cleaned. Active apps and system apps are not selected.")
            }

            Section {
                Button {
                    showAddTarget = true
                } label: {
                    Label("Add Custom Target", systemImage: "plus.circle")
                }
                .disabled(!mgr.sbxready || scanning || cleaning)
                ForEach(customTargets) { target in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(target.appName)
                                .font(.headline)
                            Text(target.relativePath)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                            Text(target.isFile ? "File" : "Folder")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Toggle("Auto", isOn: Binding(
                            get: { target.autoSelect },
                            set: { value in
                                CleanerCustomTargetsStore.setAutoSelect(bundleID: target.bundleID,
                                                                         relative: target.relativePath,
                                                                         autoSelect: value)
                                customTargets = CleanerCustomTargetsStore.load()
                            }
                        ))
                        .labelsHidden()
                        Button(role: .destructive) {
                            CleanerCustomTargetsStore.remove(bundleID: target.bundleID, relative: target.relativePath)
                            customTargets = CleanerCustomTargetsStore.load()
                            rescan()
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.plain)
                    }
                }
            } header: {
                HeaderLabel(text: "Custom Targets", icon: "folder.badge.gearshape")
            } footer: {
                Text("Custom targets are stored per app bundle ID + relative container path. 'Auto' pre-selects them after a scan like caches.")
            }

            if crashItem != nil || !customItems.isEmpty {
                Section {
                    if let crash = crashItem {
                        itemRow(crash, subtitle: "CrashReporter logs", icon: "doc.text.magnifyingglass") { selected in
                            crashItem?.selected = selected
                        }
                    }
                    ForEach(customItems) { item in
                        itemRow(item, subtitle: item.customRelative ?? "", icon: item.customIsFile ? "doc" : "folder") { selected in
                            if let idx = customItems.firstIndex(where: { $0.id == item.id }) {
                                customItems[idx].selected = selected
                            }
                        }
                    }
                } header: {
                    HeaderLabel(text: "Custom & Crash Logs", icon: "exclamationmark.triangle")
                }
            }

            Section {
                if apps.isEmpty && !scanning {
                    Text("No app caches found.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(apps) { item in
                        itemRow(item, subtitle: item.bundleID, icon: "app.dashed") { selected in
                            if let idx = apps.firstIndex(where: { $0.id == item.id }) {
                                apps[idx].selected = selected
                            }
                        }
                    }
                }
            } header: {
                HeaderLabel(text: "App Caches", icon: "internaldrive")
            }

            Section {
                Button {
                    selectAll()
                } label: {
                    Label(selectedCount == 0 ? "Select All" : "Clear Selection", systemImage: "checkmark.circle")
                }
                .disabled(scanning || cleaning || allItems.isEmpty)
                Button {
                    selectLargeCaches()
                } label: {
                    Label("Select Large Caches (≥ 50 MB)", systemImage: "arrow.up.circle")
                }
                .disabled(scanning || cleaning || allItems.isEmpty)
                Button(role: .destructive) {
                    showCleanConfirm = true
                } label: {
                    HStack {
                        Label("Clean Selected", systemImage: "trash.fill")
                        Spacer()
                        if cleaning { ProgressView() }
                    }
                }
                .disabled(!mgr.sbxready || scanning || cleaning || selectedCount == 0)
            } header: {
                HeaderLabel(text: "Actions", icon: "wrench.and.screwdriver")
            }
        }
        .navigationTitle("Cache Cleaner")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    rescan()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(!mgr.sbxready || scanning || cleaning)
            }
        }
        .onAppear {
            customTargets = CleanerCustomTargetsStore.load()
            if mgr.sbxready { rescan() }
        }
        .onChange(of: mgr.sbxready) { ready in
            if ready { rescan() }
        }
        .alert("Clean Selected Items?", isPresented: $showCleanConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Clean", role: .destructive) {
                cleanSelected()
            }
        } message: {
            Text(LF("Delete contents of %d selected item(s), about %@?", selectedCount, cyFormatBytes(selectedBytes)))
        }
        .sheet(isPresented: $showAddTarget) {
            NavigationStack {
                AddCleanerTargetView {
                    customTargets = CleanerCustomTargetsStore.load()
                    rescan()
                }
            }
        }
    }

    private func itemRow(_ item: CleanerItem, subtitle: String, icon: String, onToggle: @escaping (Bool) -> Void) -> some View {
        Button {
            guard item.canSelect else { return }
            onToggle(!item.selected)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.appName)
                        .font(.headline)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    HStack(spacing: 8) {
                        if item.kind == .appCaches {
                            Text("Caches \(cyFormatBytes(item.cacheBytes))")
                            Text("tmp \(cyFormatBytes(item.tempBytes))")
                        } else {
                            Text(cyFormatBytes(item.totalBytes))
                            if item.fileCount > 0 { Text("\(item.fileCount) file(s)") }
                        }
                        if item.active {
                            Text("Active")
                                .foregroundColor(.orange)
                        }
                        if item.incomplete {
                            Text("Incomplete")
                                .foregroundColor(.orange)
                        }
                        if item.systemApp {
                            Text("System")
                                .foregroundColor(.secondary)
                        }
                    }
                    .font(.caption2)
                    .foregroundColor(.secondary)
                }
                Spacer()
                if item.canSelect {
                    Image(systemName: item.selected ? "checkmark.circle.fill" : "circle")
                        .foregroundColor(item.selected ? .red : .secondary)
                } else {
                    Image(systemName: "lock.fill")
                        .foregroundColor(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!item.canSelect)
    }

    private func rescan() {
        guard mgr.sbxready, !scanning, !cleaning else { return }
        scanning = true
        status = nil
        let targets = CleanerCustomTargetsStore.load()
        customTargets = targets
        DispatchQueue.global(qos: .userInitiated).async {
            let result = CacheCleanerLogic.scan(customTargets: targets)
            DispatchQueue.main.async {
                apps = result.apps
                customItems = result.custom
                crashItem = result.crashLogs
                scanning = false
                let total = result.apps.count + result.custom.count + (result.crashLogs == nil ? 0 : 1)
                status = total == 0 ? "No reclaimable caches found." : "Found \(total) item(s)."
                mgr.logmsg("(cleaner) scan complete: \(total) item(s)")
            }
        }
    }

    private func selectAll() {
        let shouldSelect = selectedCount == 0
        for i in apps.indices where apps[i].canSelect { apps[i].selected = shouldSelect }
        for i in customItems.indices where customItems[i].canSelect { customItems[i].selected = shouldSelect }
        if let crash = crashItem, crash.canSelect { crashItem?.selected = shouldSelect }
    }

    private func selectLargeCaches() {
        for i in apps.indices where apps[i].canSelect {
            apps[i].selected = apps[i].totalBytes >= CacheCleanerLogic.largeCacheThreshold
        }
        for i in customItems.indices where customItems[i].canSelect {
            customItems[i].selected = customItems[i].totalBytes >= CacheCleanerLogic.largeCacheThreshold
        }
        crashItem?.selected = false
    }

    private func cleanSelected() {
        guard mgr.sbxready, !cleaning else { return }
        let targets = selectedItems
        guard !targets.isEmpty else { return }
        cleaning = true
        status = "Cleaning \(targets.count) item(s)..."
        DispatchQueue.global(qos: .userInitiated).async {
            var freed: UInt64 = 0
            var errors: [String] = []
            for item in targets {
                let result = CacheCleanerLogic.clean(item)
                freed += result.freed
                errors.append(contentsOf: result.errors)
            }
            DispatchQueue.main.async {
                cleaning = false
                lastFreed = freed
                if errors.isEmpty {
                    status = "Cleaned \(targets.count) item(s), freed \(cyFormatBytes(freed))."
                } else {
                    status = "Cleaned \(targets.count) item(s), freed \(cyFormatBytes(freed)), \(errors.count) error(s)."
                    for e in errors.prefix(5) { mgr.logmsg("(cleaner) \(e)") }
                }
                mgr.logmsg("(cleaner) \(status ?? "")")
                rescan()
            }
        }
    }
}

private struct AddCleanerTargetView: View {
    let onAdded: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selectedBundleID = ""
    @State private var selectedAppName = ""
    @State private var relativePath = ""
    @State private var isFile = false
    @State private var autoSelect = true
    @State private var showPicker = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                Button {
                    showPicker = true
                } label: {
                    HStack {
                        Text("App")
                        Spacer()
                        Text(selectedBundleID.isEmpty ? "Choose..." : selectedAppName)
                            .foregroundColor(.secondary)
                    }
                }
                TextField("Library/Caches/Example", text: $relativePath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Toggle("Target is a file", isOn: $isFile)
                Toggle("Select automatically", isOn: $autoSelect)
            } header: {
                HeaderLabel(text: "Custom Target", icon: "folder.badge.plus")
            } footer: {
                Text("Path is relative to the app's data container, under Library, Documents, or tmp. App settings folders are refused.")
            }
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundColor(.red)
                        .font(.footnote)
                }
            }
            Section {
                Button("Add Target") {
                    let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let err = CleanerCustomTargetsStore.add(bundleID: selectedBundleID, appName: selectedAppName,
                                                              relative: trimmed, isFile: isFile, autoSelect: autoSelect) {
                        errorMessage = err
                    } else {
                        cyLog("cleaner added custom target \(selectedBundleID):\(trimmed)")
                        onAdded()
                        dismiss()
                    }
                }
                .disabled(selectedBundleID.isEmpty || relativePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .navigationTitle("Add Target")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
        }
        .sheet(isPresented: $showPicker) {
            NavigationStack {
                CyanideAppPickerView(title: "Choose App",
                                     footer: "Pick the app whose container holds the target.",
                                     selected: selectedBundleID.isEmpty ? [] : [selectedBundleID],
                                     allowsMultipleSelection: false) { ids in
                    if let id = ids.first {
                        selectedBundleID = id
                        selectedAppName = CyanideAppScanner.scanInstalledApps(includeIcons: false)
                            .first { $0.bundleID == id }?.name ?? id
                    }
                    showPicker = false
                }
            }
        }
    }
}
