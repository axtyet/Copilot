//
//  JitCandidatesView.swift
//  lara
//
//  JIT Enabler enhancement: list only sideloaded apps whose embedded profile
//  carries get-task-allow (logic from Cyanide lara_tools.m, AGPL-3.0), using
//  lara's existing enable_jit RemoteCall helper.
//

import SwiftUI

struct JitCandidatesView: View {
    @ObservedObject private var mgr = laramgr.shared
    @State private var apps: [CyanideAppInfo] = []
    @State private var loading = false
    @State private var enablingID: String?
    @State private var status: String?

    var body: some View {
        List {
            Section {
                if !mgr.sbxready {
                    Text("Sandbox escape is not ready. Run Initialize System first to scan app bundles.")
                        .foregroundColor(.secondary)
                }
                if !mgr.dsready {
                    Text("Kernel R/W is not ready.")
                        .foregroundColor(.secondary)
                }
                if let status, !status.isEmpty {
                    Text(L(status))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                Button {
                    scan()
                } label: {
                    HStack {
                        Label("Scan Candidates", systemImage: "arrow.clockwise")
                        Spacer()
                        if loading { ProgressView() }
                    }
                }
                .disabled(!mgr.sbxready || loading)
            } header: {
                HeaderLabel(text: "Candidates", icon: "bolt.horizontal.fill")
            } footer: {
                Text("Only apps whose embedded.mobileprovision allows get-task-allow are listed. lara attaches as a debugger and detaches, which lets the app use JIT until it quits. Only works for apps signed with a development profile.")
            }

            Section {
                if loading && apps.isEmpty {
                    HStack {
                        Text("Scanning app bundles...")
                        Spacer()
                        ProgressView()
                    }
                } else if apps.isEmpty {
                    Text("No candidates found. Tap Scan Candidates.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(apps) { app in
                        HStack(spacing: 12) {
                            if let icon = app.icon {
                                Image(uiImage: icon)
                                    .resizable()
                                    .frame(width: 40, height: 40)
                                    .clipShape(RoundedRectangle(cornerRadius: 9))
                            } else {
                                Image(systemName: "app.dashed")
                                    .frame(width: 40, height: 40)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name)
                                    .font(.headline)
                                Text(app.bundleID)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button {
                                enable(app)
                            } label: {
                                if enablingID == app.bundleID {
                                    ProgressView()
                                } else {
                                    Text("Enable")
                                }
                            }
                            .disabled(enablingID != nil || !mgr.dsready)
                        }
                    }
                }
            } header: {
                HeaderLabel(text: "get-task-allow Apps", icon: "checkmark.seal")
            }
        }
        .navigationTitle("JIT Enabler")
        .onAppear {
            if mgr.sbxready && apps.isEmpty { scan() }
        }
        .onChange(of: mgr.sbxready) { ready in
            if ready { scan() } else { apps = [] }
        }
    }

    private func scan() {
        guard mgr.sbxready, !loading else { return }
        loading = true
        status = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let own = Bundle.main.bundleIdentifier ?? ""
            let all = CyanideAppScanner.scanInstalledApps(includeIcons: true)
            let candidates = all.filter { app in
                app.bundleID != own && CyanideAppScanner.profileAllowsDebugging(appPath: app.bundlePath)
            }
            DispatchQueue.main.async {
                apps = candidates
                loading = false
                status = candidates.isEmpty ? "No get-task-allow apps found." : "Found \(candidates.count) candidate(s)."
                mgr.logmsg("(jit) candidate scan: \(candidates.count)")
            }
        }
    }

    private func enable(_ app: CyanideAppInfo) {
        guard enablingID == nil else { return }
        guard mgr.dsready else {
            status = "Kernel R/W is not ready."
            return
        }
        enablingID = app.bundleID
        status = "Enabling JIT for \(app.name)..."
        mgr.logmsg("(jit) enabling for \(app.bundleID)...")

        let runEnable: () -> Void = {
            guard let sbProc = mgr.sbProc else {
                DispatchQueue.main.async {
                    enablingID = nil
                    status = "RemoteCall session is not open."
                }
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let err: Int32 = app.bundleID.withCString { cstr in
                    enable_jit(sbProc, cstr)
                }
                DispatchQueue.main.async {
                    enablingID = nil
                    if err == 0 {
                        status = "JIT enabled for \(app.name)."
                        mgr.logmsg("(jit) enabled for \(app.bundleID)")
                    } else {
                        status = "JIT enable failed (code \(err)). Check the log."
                        mgr.logmsg("(jit) failed for \(app.bundleID) code=\(err)")
                    }
                }
            }
        }

        if mgr.rcready {
            runEnable()
        } else {
            mgr.rcinit(process: "SpringBoard", migbypass: false) { success in
                if success {
                    runEnable()
                } else {
                    enablingID = nil
                    status = "RemoteCall init failed."
                    mgr.logmsg("(jit) rcinit failed")
                }
            }
        }
    }
}
