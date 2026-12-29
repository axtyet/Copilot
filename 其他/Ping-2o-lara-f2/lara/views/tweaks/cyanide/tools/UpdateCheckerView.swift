//
//  UpdateCheckerView.swift
//  lara
//
//  Update checker UI.
//

import SwiftUI

struct UpdateCheckerView: View {
    @ObservedObject private var checker = UpdateCheckerLogic.shared
    @AppStorage("lara.update.autoCheckOnOpen") private var autoCheckOnOpen = false

    var body: some View {
        List {
            Section {
                LabeledContent("Current version", value: "v\(checker.currentVersion)")
                if let latest = checker.latestVersion {
                    LabeledContent("Latest release", value: "v\(latest)")
                }
                if checker.checking {
                    HStack {
                        Text("Checking...")
                        Spacer()
                        ProgressView()
                    }
                }
                if let status = checker.status, !status.isEmpty {
                    Text(L(status))
                        .font(.footnote)
                        .foregroundColor(checker.updateAvailable ? .orange : .secondary)
                }
            } header: {
                HeaderLabel(text: "Status", icon: "arrow.triangle.2.circlepath")
            } footer: {
                Text("Queries the lara-f2 GitHub releases feed. Network access is only used when you check or enable auto-check.")
            }

            Section {
                Button {
                    checker.check(manual: true)
                } label: {
                    Label("Check for Updates", systemImage: "arrow.clockwise")
                }
                .disabled(checker.checking)
                if checker.updateAvailable {
                    if let urlString = checker.latestURL, let url = URL(string: urlString) {
                        Link(destination: url) {
                            Label("View Release", systemImage: "arrow.up.forward.app")
                        }
                    } else if let url = URL(string: UpdateCheckerLogic.releasesPage) {
                        Link(destination: url) {
                            Label("View Releases", systemImage: "arrow.up.forward.app")
                        }
                    }
                    Button {
                        checker.skipLatest()
                    } label: {
                        Label("Skip This Version", systemImage: "forward.end")
                    }
                    Button {
                        checker.snoozeLatest()
                    } label: {
                        Label("Remind Me Later", systemImage: "clock")
                    }
                }
            } header: {
                HeaderLabel(text: "Actions", icon: "wrench.and.screwdriver")
            }

            if let notes = checker.releaseNotes, !notes.isEmpty, checker.updateAvailable {
                Section {
                    Text(notes)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                } header: {
                    HeaderLabel(text: "Release Notes", icon: "doc.text")
                }
            }

            Section {
                Toggle("Auto-check when this screen opens", isOn: $autoCheckOnOpen)
            } header: {
                HeaderLabel(text: "Options", icon: "gearshape")
            } footer: {
                Text("Auto-check is throttled to once per process and at most once every 24 hours. To check automatically on app launch, call UpdateCheckerLogic.shared.checkIfNeeded() from lara.swift (see PORT_NOTES.md).")
            }
        }
        .navigationTitle("Update Checker")
        .onAppear {
            if autoCheckOnOpen {
                checker.checkIfNeeded()
            }
        }
    }
}
