//
//  FeatureFlagsView.swift
//  lara
//
//  Generic flipper for /private/var/preferences/FeatureFlags/Domain/*.plist.
//  Lists existing flags and lets the user add or flip arbitrary flag overrides.
//

import SwiftUI

struct FeatureFlagsView: View {
    @ObservedObject var mgr: laramgr

    @State private var domains: [String] = []
    @State private var flagsByDomain: [String: [String: Bool]] = [:]
    @State private var query = ""
    @State private var expanded: Set<String> = []
    @State private var loading = false
    @State private var busyKey: String?
    @State private var alertMessage: String?
    @State private var confirmRestore = false

    @State private var customDomain = "SpringBoard"
    @State private var customFlag = ""
    @State private var customEnabled = true

    private let store = PreferenceStore.shared

    private var canWrite: Bool {
        mgr.sbxready || mgr.vfsready
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredDomains: [(domain: String, flags: [(name: String, enabled: Bool)])] {
        let term = trimmedQuery
        let ordered = domains.sorted { lhs, rhs in
            if lhs == "SpringBoard" { return rhs != "SpringBoard" }
            if rhs == "SpringBoard" { return false }
            if lhs == "UIKit" { return rhs != "UIKit" }
            if rhs == "UIKit" { return false }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
        return ordered.compactMap { domain in
            let flags = flagsByDomain[domain] ?? [:]
            let matches = flags.keys.sorted().filter { flag in
                term.isEmpty || domain.localizedCaseInsensitiveContains(term) || flag.localizedCaseInsensitiveContains(term)
            }
            guard !matches.isEmpty else { return nil }
            return (domain, matches.map { (name: $0, enabled: flags[$0] ?? false) })
        }
    }

    var body: some View {
        List {
            Section {
                Text("Flip SpringBoard feature-flag overrides and inspect other FeatureFlags domain files. Changes are cached at boot, so a reboot is required.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if !canWrite {
                Section {
                    Label(
                        "Run the exploit and initialize VFS or Sandbox escape first.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.footnote)
                    .foregroundColor(.orange)
                }
            }

            Section {
                TextField("Domain file (e.g. SpringBoard)", text: $customDomain)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.body, design: .monospaced))
                TextField("Flag name (e.g. CornerPocket)", text: $customFlag)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.body, design: .monospaced))
                Toggle("Enabled", isOn: $customEnabled)
                    .disabled(!canWrite || busyKey != nil)
                Button {
                    addOrFlip()
                } label: {
                    if busyKey == "custom" {
                        HStack {
                            ProgressView()
                            Text("Flipping…")
                        }
                    } else {
                        Label("Flip Flag", systemImage: "flag.fill")
                    }
                }
                .disabled(!canWrite || busyKey != nil || customFlag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                HeaderLabel(text: "Add / Flip Flag", icon: "flag.fill")
            } footer: {
                Text("Writes /private/var/preferences/FeatureFlags/Domain/<domain>.plist with { Enabled = true/false }. Reboot to apply.")
            }

            if loading {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Reading feature flags…")
                            .foregroundColor(.secondary)
                    }
                }
            }

            if !trimmedQuery.isEmpty && filteredDomains.isEmpty && !loading {
                Section {
                    Text("No matching flags.")
                        .foregroundColor(.secondary)
                }
            }

            ForEach(filteredDomains, id: \.domain) { entry in
                Section {
                    DisclosureGroup(isExpanded: expandedBinding(for: entry.domain)) {
                        ForEach(entry.flags, id: \.name) { item in
                            Toggle(isOn: binding(domain: entry.domain, flag: item.name)) {
                                Text(item.name)
                                    .font(.system(.body, design: .monospaced))
                                    .lineLimit(2)
                            }
                            .disabled(!canWrite || busyKey != nil)
                        }
                    } label: {
                        HStack {
                            Label(entry.domain, systemImage: "flag")
                                .font(.headline)
                            Spacer()
                            if trimmedQuery.isEmpty {
                                Text("\(entry.flags.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                } footer: {
                    Text("/private/var/preferences/FeatureFlags/Domain/\(entry.domain).plist")
                        .font(.caption2)
                }
            }

            if domains.isEmpty && !loading && trimmedQuery.isEmpty && canWrite {
                Section {
                    Text("No FeatureFlags domain files were found. Add a flag manually above.")
                        .foregroundColor(.secondary)
                }
            }

            if store.hasAnyFeatureFlagBackup {
                Section {
                    Button(role: .destructive) {
                        confirmRestore = true
                    } label: {
                        Label("Restore Changed Flags", systemImage: "arrow.uturn.backward")
                    }
                    .disabled(!canWrite || busyKey != nil)
                } footer: {
                    Text("Restores the original values of every flag changed with this screen and removes the saved entries. Reboot after restoring.")
                }
            }
        }
        .navigationTitle("Flag Flipper")
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search domains or flags"
        )
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    loadFlags()
                } label: {
                    if loading {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(loading || !canWrite)
            }
        }
        .onAppear {
            if canWrite {
                loadFlags()
            }
        }
        .onChange(of: mgr.sbxready) { ready in
            if ready || mgr.vfsready {
                loadFlags()
            }
        }
        .onChange(of: mgr.vfsready) { ready in
            if ready || mgr.sbxready {
                loadFlags()
            }
        }
        .alert("Feature Flags", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
        .alert("Restore changed flags?", isPresented: $confirmRestore) {
            Button("Cancel", role: .cancel) {}
            Button("Restore", role: .destructive) {
                restoreFlags()
            }
        } message: {
            Text("This writes back the original values for every flag changed here. Reboot to apply the restored values.")
        }
    }

    private func binding(domain: String, flag: String) -> Binding<Bool> {
        Binding(
            get: { flagsByDomain[domain]?[flag] ?? false },
            set: { newValue in
                flip(domain: domain, flag: flag, enabled: newValue)
            }
        )
    }

    private func expandedBinding(for domain: String) -> Binding<Bool> {
        Binding(
            get: { !trimmedQuery.isEmpty || expanded.contains(domain) },
            set: { isOpen in
                guard trimmedQuery.isEmpty else { return }
                if isOpen {
                    expanded.insert(domain)
                } else {
                    expanded.remove(domain)
                }
            }
        )
    }

    private func loadFlags() {
        guard canWrite, !loading else { return }
        loading = true
        let store = self.store
        let mgr = self.mgr

        DispatchQueue.global(qos: .userInitiated).async {
            let domainNames = store.listFeatureFlagDomains(mgr: mgr)
            var loaded: [String: [String: Bool]] = [:]
            for domain in domainNames {
                loaded[domain] = store.readFeatureFlags(domainName: domain, mgr: mgr)
            }

            DispatchQueue.main.async {
                self.domains = domainNames
                self.flagsByDomain = loaded
                self.loading = false
            }
        }
    }

    private func flip(domain: String, flag: String, enabled: Bool) {
        guard canWrite, busyKey == nil else { return }
        busyKey = "\(domain)|\(flag)"
        let store = self.store
        let mgr = self.mgr

        DispatchQueue.global(qos: .userInitiated).async {
            let result = store.writeFeatureFlag(domainName: domain, flag: flag, enabled: enabled, mgr: mgr)
            DispatchQueue.main.async {
                self.busyKey = nil
                if result.ok {
                    self.flagsByDomain[domain, default: [:]][flag] = enabled
                    self.alertMessage = "\(flag) set to \(enabled ? "Enabled" : "Disabled") in \(domain).plist.\n\nReboot the device to apply feature flags."
                } else {
                    self.alertMessage = "Failed to flip \(flag):\n\(result.message)"
                    self.loadFlags()
                }
            }
        }
    }

    private func addOrFlip() {
        guard canWrite, busyKey == nil else { return }
        let domain = customDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        let flag = customFlag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !domain.isEmpty, !flag.isEmpty else {
            alertMessage = "Enter both a domain file and a flag name."
            return
        }
        busyKey = "custom"
        let enabled = customEnabled
        let store = self.store
        let mgr = self.mgr

        DispatchQueue.global(qos: .userInitiated).async {
            let result = store.writeFeatureFlag(domainName: domain, flag: flag, enabled: enabled, mgr: mgr)
            DispatchQueue.main.async {
                self.busyKey = nil
                if result.ok {
                    self.alertMessage = "\(flag) set to \(enabled ? "Enabled" : "Disabled") in \(domain).plist.\n\nReboot the device to apply feature flags."
                    self.loadFlags()
                } else {
                    self.alertMessage = "Failed to flip \(flag):\n\(result.message)"
                }
            }
        }
    }

    private func restoreFlags() {
        guard canWrite, busyKey == nil else { return }
        busyKey = "restore"
        let store = self.store
        let mgr = self.mgr

        DispatchQueue.global(qos: .userInitiated).async {
            let result = store.restoreFeatureFlags(mgr: mgr)
            DispatchQueue.main.async {
                self.busyKey = nil
                self.alertMessage = result.message
                self.loadFlags()
            }
        }
    }
}
