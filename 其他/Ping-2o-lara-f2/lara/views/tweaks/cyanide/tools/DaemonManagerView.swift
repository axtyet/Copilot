//
//  DaemonManagerView.swift
//  lara
//
//  Daemon Manager UI (ported from Cyanide DaemonsViewController, AGPL-3.0).
//

import SwiftUI

struct DaemonManagerView: View {
    @ObservedObject private var mgr = laramgr.shared
    @StateObject private var model = DaemonManagerModel()
    @AppStorage("DaemonsShowAdvanced") private var showAdvanced = false
    @State private var showSaveConfirm = false
    @State private var resultMessage: String?

    private var stagedOff: Int { model.staged.values.filter { $0 }.count }
    private var stagedOn: Int { model.staged.values.filter { !$0 }.count }

    var body: some View {
        List {
            Section {
                if !mgr.vfsready {
                    Text("VFS is not ready. Initialize VFS before saving daemon changes.")
                        .foregroundColor(.secondary)
                }
                if let status = model.status, !status.isEmpty {
                    Text(L(status))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                if model.busy {
                    HStack {
                        Text("Working...")
                        Spacer()
                        ProgressView()
                    }
                }
                if !model.staged.isEmpty {
                    HStack {
                        Text("Pending changes")
                        Spacer()
                        Text("\(stagedOff) disable, \(stagedOn) enable")
                            .foregroundColor(.secondary)
                    }
                }
                Button {
                    model.load()
                } label: {
                    Label("Refresh disabled.plist", systemImage: "arrow.clockwise")
                }
                .disabled(model.busy)
                Button(role: .destructive) {
                    model.discard()
                } label: {
                    Label("Discard Changes", systemImage: "arrow.uturn.backward")
                }
                .disabled(model.staged.isEmpty || model.busy)
            } header: {
                HeaderLabel(text: "Status", icon: "gearshape.2.fill")
            } footer: {
                Text("Switched on means the service may run. Tap Save to write launchd's disabled.plist. Changes take effect after a restart. Most daemons only run while something needs them, so \"not running\" doesn't mean disabled.")
            }

            ForEach(DaemonCatalog.groups.filter { !$0.advanced }) { group in
                Section {
                    NavigationLink(destination: DaemonGroupView(group: group, model: model)) {
                        DaemonGroupRow(group: group, model: model)
                    }
                }
            }

            Section {
                Toggle("Show Advanced", isOn: $showAdvanced)
                if showAdvanced {
                    ForEach(DaemonCatalog.groups.filter { $0.advanced }) { group in
                        NavigationLink(destination: DaemonGroupView(group: group, model: model)) {
                            DaemonGroupRow(group: group, model: model)
                        }
                    }
                }
                if let disabled = model.disabled,
                   let legacy = DaemonCatalog.legacyRecoveryGroup(disabled: disabled) {
                    NavigationLink(destination: DaemonGroupView(group: legacy, model: model)) {
                        DaemonGroupRow(group: legacy, model: model)
                    }
                }
            } header: {
                HeaderLabel(text: "Advanced", icon: "exclamationmark.triangle")
            } footer: {
                Text("Advanced groups include services other parts of iOS rely on. Only labels in this catalog are ever written.")
            }
        }
        .navigationTitle("Daemon Manager")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Save") {
                    showSaveConfirm = true
                }
                .disabled(model.staged.isEmpty || model.busy || !model.snapshotValid)
            }
        }
        .onAppear {
            if model.disabled == nil { model.load() }
        }
        .onChange(of: mgr.vfsready) { ready in
            if ready && model.disabled == nil { model.load() }
        }
        .alert("Save Changes?", isPresented: $showSaveConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Save", role: stagedOff > 0 ? .destructive : nil) {
                save()
            }
        } message: {
            Text(saveConfirmationMessage())
        }
        .alert("Daemon Manager", isPresented: .constant(resultMessage != nil)) {
            Button("OK") { resultMessage = nil }
        } message: {
            Text(L(resultMessage ?? ""))
        }
    }

    private func saveConfirmationMessage() -> String {
        var parts: [String] = []
        if stagedOff > 0 { parts.append("\(stagedOff) daemon(s) will be disabled") }
        if stagedOn > 0 { parts.append("\(stagedOn) will be enabled") }
        var message = parts.joined(separator: ", ") + " after the next restart."
        var cautions: [String] = []
        for group in DaemonCatalog.groups {
            guard let caution = group.caution else { continue }
            if group.labels.contains(where: { model.staged[$0] == true }) {
                cautions.append("\(group.title): \(caution)")
            }
        }
        if !cautions.isEmpty {
            message += "\n\n⚠️ " + cautions.joined(separator: "\n\n⚠️ ")
        }
        return message
    }

    private func save() {
        model.save { ok, message in
            resultMessage = message
        }
    }
}

struct DaemonGroupRow: View {
    let group: DaemonGroup
    @ObservedObject var model: DaemonManagerModel

    var body: some View {
        let stagedCount = group.labels.filter { model.isStagedChange($0) }.count
        let disabledCount = group.labels.filter { model.willBeDisabled($0) }.count
        HStack(spacing: 12) {
            Image(systemName: group.symbol)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(group.title)
                    .font(.headline)
                Text(group.summary)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text("\(group.labels.count) daemon(s)")
                    if disabledCount > 0 {
                        Text("• \(disabledCount) disabled").foregroundColor(.red)
                    }
                    if stagedCount > 0 {
                        Text("• \(stagedCount) pending").foregroundColor(.orange)
                    }
                    if group.caution != nil {
                        Text("• caution").foregroundColor(.orange)
                    }
                }
                .font(.caption2)
                .foregroundColor(.secondary)
            }
        }
    }
}

struct DaemonGroupView: View {
    let group: DaemonGroup
    @ObservedObject var model: DaemonManagerModel

    var body: some View {
        List {
            Section {
                ForEach(group.labels, id: \.self) { label in
                    let allowed = DaemonCatalog.changeIsAllowed(label: label, disable: !model.willBeDisabled(label))
                    let running = model.isRunning(label)
                    let staged = model.isStagedChange(label)
                    Toggle(isOn: Binding(
                        get: { !model.willBeDisabled(label) },
                        set: { on in model.set(label: label, disable: !on) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(label)
                                .font(.system(size: 13, design: .monospaced))
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                            HStack(spacing: 6) {
                                if model.willBeDisabled(label) {
                                    Text("Disabled")
                                        .foregroundColor(.red)
                                } else if let running {
                                    Text(running ? "Running" : "Not running")
                                        .foregroundColor(running ? .green : .secondary)
                                } else {
                                    Text("Enabled")
                                }
                                if staged {
                                    Text("• pending")
                                        .foregroundColor(.orange)
                                }
                            }
                            .font(.caption2)
                        }
                    }
                    .disabled(!model.snapshotValid || model.busy || !allowed)
                }
            } header: {
                HeaderLabel(text: group.title, icon: group.symbol)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L(group.summary))
                    if let caution = group.caution, !caution.isEmpty {
                        Text("⚠️ " + L(caution))
                            .foregroundColor(.orange)
                    }
                    Text("Switched on means the daemon may run. Changes are written when you tap Save and take effect after a restart. Most daemons only run while something needs them, so \"not running\" doesn't mean disabled.")
                }
            }
        }
        .navigationTitle(group.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
