//
//  InstallerQueueView.swift
//  lara
//
//  Queue review + progress sheet (ported from Cyanide QueueReviewViewController
//  and InstallProgressViewController, AGPL-3.0).
//

import SwiftUI

struct InstallerQueueView: View {
    @ObservedObject private var queue = InstallerQueue.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if queue.pendingCount == 0 {
                Section {
                    Text("No pending changes. Queue packages from the Installer tab.")
                        .foregroundColor(.secondary)
                }
            }
            if !queue.queuedInstalls.isEmpty {
                Section(header: HeaderLabel(text: "Install", icon: "arrow.down.circle")) {
                    ForEach(queue.queuedInstalls) { pkg in
                        queueRow(pkg, label: "Install")
                    }
                }
            }
            if !queue.queuedUninstalls.isEmpty {
                Section(header: HeaderLabel(text: "Uninstall", icon: "trash")) {
                    ForEach(queue.queuedUninstalls) { pkg in
                        queueRow(pkg, label: "Remove")
                    }
                }
            }
            if queue.pendingCount > 0 {
                Section {
                    Button {
                        queue.commit()
                    } label: {
                        HStack {
                            Text("Confirm")
                            Spacer()
                            if queue.isCommitting { ProgressView() }
                        }
                    }
                    .disabled(queue.isCommitting)
                    Button(role: .destructive) {
                        queue.clear()
                    } label: {
                        Text("Clear Queue")
                    }
                    .disabled(queue.isCommitting)
                } footer: {
                    Text("Confirm writes the queued state and starts/stops the affected tools. Progress is shown in the Activity sheet.")
                }
            }
        }
        .navigationTitle("Queue")
        .onChange(of: queue.showProgress) { showing in
            if showing { dismiss() }
        }
    }

    private func queueRow(_ pkg: InstallerPackage, label: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: pkg.symbolName)
                .frame(width: 26)
            VStack(alignment: .leading) {
                Text(pkg.name)
                    .font(.headline)
                Text(label)
                    .font(.caption)
                    .foregroundColor(label == "Remove" ? .red : .green)
            }
            Spacer()
            Button {
                queue.remove(pkg)
            } label: {
                Image(systemName: "minus.circle")
                    .foregroundColor(.red)
            }
            .buttonStyle(.plain)
            .disabled(queue.isCommitting)
        }
    }
}

struct InstallerProgressView: View {
    @ObservedObject private var queue = InstallerQueue.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if queue.isCommitting {
                    ProgressView()
                } else {
                    Image(systemName: (queue.lastResult ?? "").contains("failure") ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundColor((queue.lastResult ?? "").contains("failure") ? .red : .green)
                }
                Text(L(queue.isCommitting ? "Applying changes..." : (queue.lastResult ?? "Done.")))
                    .font(.subheadline)
                Spacer()
            }
            .padding()
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(queue.progressLog.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding()
            }
        }
        .navigationTitle("Activity")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
                    .disabled(queue.isCommitting)
            }
        }
    }
}
