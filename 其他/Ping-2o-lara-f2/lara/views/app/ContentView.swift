//
//  ContentView.swift
//  lara
//
//  Created by ruter on 23.03.26.
//

import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var mgr: laramgr
    @AppStorage("selectedMethod") private var selectedmethod: method = .hybrid
    @AppStorage("logsdisplaymode") private var selectedlogsdisplaymode: logsdisplaymode = .toolbar
    
    @State private var showSettings: Bool = false
    @State private var dlingkcache: Bool = false
    @State private var fetchingProfile: Bool = false
    
    init() {
        globallogger.capture()
    }
    
    var body: some View {
        NavigationStack {
            List {
                AlertsSection
                KRWSection
                RCSection
                ActionsSection
                DebugSection
                InlineLogsView()
            }
            .navigationTitle("lara")
            .toolbar {
                if selectedlogsdisplaymode == .toolbar {
                    Button(action: {
                        mgr.showLogs.toggle()
                    }) {
                        Image(systemName: "terminal")
                    }
                }
                Button(action: {
                    showSettings.toggle()
                }) {
                    Image(systemName: "gear")
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
        }
        .onAppear {
            if !mgr.profileReady && !fetchingProfile {
                fetchSignedProfile()
            }
        }
    }

    private func fetchSignedProfile() {
        guard !fetchingProfile else { return }
        fetchingProfile = true
        RemoteProfileUpdater.shared.refreshProfile { ok, status in
            DispatchQueue.main.async {
                offsets_init()
                mgr.profileReady = lara_profile_ready()
                fetchingProfile = false
                print("[profileui] fetch result=\(ok ? 1 : 0) status=\(status) ready=\(mgr.profileReady ? 1 : 0)")
                fflush(stdout)
            }
        }
    }
    
    private var AlertsSection: some View {
        Section {
            if !mgr.hasOffsets {
                PlainAlert(title: "No offsets found!", icon: "exclamationmark.triangle.fill", text: "Kernelcache offsets are missing. Click \"Run Exploit\" and then fetch the offsets.")
            }
        }
    }
    
    private var KRWSection: some View {
        Section {
            LabeledContent(content: {
                if mgr.dsready {
                    Image(systemName: "checkmark.circle")
                } else if mgr.dsrunning {
                    VStack(alignment: .trailing, spacing: 2) {
                        HStack {
                            Text("\(Int(mgr.dsprogress * 100))%")
                            ProgressView()
                        }
                        if !mgr.dsstatus.isEmpty {
                            Text(mgr.dsstatus)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                } else if mgr.dsattempted && mgr.dsfailed {
                    Image(systemName: "xmark.circle")
                }
            }) {
                Button((mgr.dsattempted && mgr.dsfailed) ? "Retry Exploit" : "Run Exploit", action: {
                    offsets_init()
                    mgr.profileReady = lara_profile_ready()
                    mgr.run()
                })
                .disabled(mgr.dsready || mgr.dsrunning || isdebugged() || !mgr.profileReady)
            }
            if mgr.dsrunning {
                Button("Cancel Exploit", role: .destructive) {
                    mgr.cancelRun()
                }
            }
            if !mgr.profileReady && !mgr.dsrunning && !mgr.dsready {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Unsupported device or iOS build: no signed profile available"))
                        .font(.footnote)
                        .foregroundColor(.red)
                    Text(String(format: "%@ / %@", String(cString: lara_profile_current_machine()), String(cString: lara_profile_current_build())))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .monospaced()
                    Text(L("This exploit supports iOS 27.0–27.2.1 with a signed profile. Refresh the profile cache or use a supported build."))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Button(action: { fetchSignedProfile() }) {
                        if fetchingProfile {
                            HStack { Text(L("Fetching Signed Profile...")); ProgressView() }
                        } else {
                            Text(L("Fetch Signed Profile"))
                        }
                    }
                    .disabled(fetchingProfile)
                }
            } else if !mgr.dsstatus.isEmpty && !mgr.dsready && !mgr.dsrunning {
                Text(mgr.dsstatus)
                    .font(.footnote)
                    .foregroundColor(mgr.dsfailed ? .red : .secondary)
            }
            
            if mgr.mteSafeMode && mgr.dsready {
                Text(L("MTE hardware detected: socket-carrier-only mode; ANE DMA disabled."))
                    .font(.caption2)
                    .foregroundColor(.orange)
            } else if mgr.mteDegradedMode && mgr.dsready {
                Text(L("MTE hardware: socket carrier unavailable; ANE fallback active (may be unstable)."))
                    .font(.caption2)
                    .foregroundColor(.orange)
            }
            if !mgr.hasOffsets {
                Button {
                    guard !dlingkcache else { return }
                    dlingkcache = true

                    DispatchQueue.global(qos: .userInitiated).async {
                        let fetched = fetchkcache()

                        if fetched {
                            let dlkc = dlkcache()
                            DispatchQueue.main.async {
                                mgr.hasOffsets = dlkc
                                dlingkcache = false
                            }
                            return
                        }

                        DispatchQueue.main.async {
                            mgr.hasOffsets = false
                            dlingkcache = false
                        }
                    }
                } label: {
                    if dlingkcache {
                        HStack {
                            Text("Fetching Kernelcache...")
                            Spacer()
                            ProgressView()
                        }
                    } else {
                        Text("Fetch Kernelcache")
                    }
                }
                .disabled(dlingkcache || !mgr.dsready)
            } else {
                if selectedmethod == .hybrid {
                    LabeledContent(content: {
                        if mgr.vfsready && mgr.sbxready {
                            Image(systemName: "checkmark.circle")
                        } else if mgr.vfsrunning || mgr.sbxrunning {
                            HStack {
                                Text("Running...")
                                ProgressView()
                            }
                        } else if (mgr.vfsattempted && mgr.vfsfailed) || (mgr.sbxattempted && mgr.sbxfailed) {
                            Image(systemName: "xmark.circle")
                        }
                    }) {
                        Button("Initialize System", action: {
                            mgr.vfsinit { _ in
                                mgr.sbxescape()
                            }
                        })
                        .disabled(!mgr.hasOffsets || !mgr.dsready || mgr.vfsrunning || mgr.sbxrunning || (mgr.vfsready && mgr.sbxready))
                    }
                    // VFS-only path for A19 MTE devices / Font Overwrite:
                    // separate row so the two buttons never render as one
                    // combined "Initialize System Font Overwrite" label.
                    LabeledContent(content: {
                        if mgr.vfsready {
                            Image(systemName: "checkmark.circle")
                        } else if mgr.vfsrunning {
                            HStack {
                                Text("Running...")
                                ProgressView()
                            }
                        } else if mgr.vfsattempted && mgr.vfsfailed {
                            Image(systemName: "xmark.circle")
                        }
                    }) {
                        VStack(alignment: .leading, spacing: 2) {
                            Button(L("Font Overwrite")) {
                                mgr.vfsinit()
                            }
                            .disabled(!mgr.hasOffsets || !mgr.dsready || mgr.vfsrunning || mgr.sbxrunning || mgr.vfsready)
                            Text(L("VFS only (skips sandbox escape)"))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                
                // initalize vfs
                if selectedmethod == .vfs {
                    LabeledContent(content: {
                        if mgr.vfsready {
                            Image(systemName: "checkmark.circle")
                        } else if mgr.vfsrunning {
                            HStack {
                                Text("\(Int(mgr.dsprogress * 100))%")
                                ProgressView()
                            }
                        } else if mgr.vfsattempted && mgr.vfsfailed {
                            Image(systemName: "xmark.circle")
                        }
                    }) {
                        Button("Initialize VFS", action: {
                            mgr.vfsinit()
                        })
                        .disabled(!mgr.dsready || mgr.vfsready || mgr.vfsrunning || isdebugged())
                    }
                }
                
                // escape sandbox
                if selectedmethod == .sbx {
                    LabeledContent(content: {
                        if mgr.sbxready {
                            Image(systemName: "checkmark.circle")
                        } else if mgr.sbxrunning {
                            HStack {
                                Text("Running...")
                                ProgressView()
                            }
                        } else if mgr.sbxattempted && mgr.sbxfailed {
                            Image(systemName: "xmark.circle")
                        }
                    }) {
                        Button("Escape Sandbox", action: {
                            mgr.sbxescape()
                        })
                        .disabled(!mgr.dsready || mgr.sbxready || mgr.sbxrunning || isdebugged())
                    }
                }
            }
        } header: {
            HeaderLabel(text: "Kernel Read Write", icon: "externaldrive")
        } footer: {
            if isdebugged() {
                Text("Not available while a debugger is attached.")
            }
        }
    }
    
    private var RCSection: some View {
        Group {
            #if !DISABLE_REMOTECALL
            Section {
                // init remotecall
                LabeledContent(content: {
                    if mgr.rcready {
                        if mgr.sbProc?.isBroken == true {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.orange)
                        } else {
                            Image(systemName: "checkmark.circle")
                        }
                    } else if mgr.sceneTransitioning || mgr.rcrunning {
                        HStack {
                            Text(mgr.sceneTransitioning ? "Resuming…" : "Running...")
                            ProgressView()
                        }
                    } else if mgr.rcfailed {
                        Image(systemName: "xmark.circle")
                    }
                }) {
                    Button("Initialize RemoteCall", action: {
                        mgr.rcinit(process: "SpringBoard", migbypass: false) { success in
                            if success {
                                mgr.logmsg("rc init succeeded!")
                                let pid = mgr.rccall(name: "getpid")
                                mgr.logmsg("remote getpid() returned: \(pid)")
                            } else {
                                mgr.logmsg("rc init failed")
                                mgr.rcfailed = true
                            }
                        }
                    })
                    .disabled(!mgr.dsready || mgr.sceneTransitioning || isdebugged() || mgr.rcrunning || mgr.rcready)
                }
                
                // destroy remotecall
                if mgr.rcready {
                    Button("Destroy Remotecall", action: {
                        mgr.rcdestroy()
                    })
                }
            } header: {
                HeaderLabel(text: "RemoteCall", icon: "syringe")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let error = mgr.rcLastError ?? mgr.sbProc?.lastError {
                        Text(LF("Error: %@", String(describing: error)))
                            .foregroundColor(.red)
                    }
                    if mgr.sbProc?.isBroken == true {
                        Text("This RemoteCall session is faulted and cannot be reused. Tap Respring, then Initialize RemoteCall again.")
                            .foregroundColor(.orange)
                            .fontWeight(.semibold)
                    }
                    if RemoteCall.isLiveContainerRuntime() && !RemoteCall.isLiveProcessRuntime() {
                        Text("RemoteCall needs a PAC-enabled LiveContainer launch context. The main exploit may still work when RemoteCall is unavailable.")
                    }
                    if isdebugged() {
                        Text("Not available when a debugger is attached.")
                    }
                    Text("RemoteCall is relatively unstable and may not work properly.")
                    if isIOS16() {
                        Text("iOS 16 tip: Open Control Center after tapping Initialize RemoteCall. This significantly improves the success rate and speed.")
                            .fontWeight(.semibold)
                            .foregroundColor(.orange)
                        Text("If initialization fails after about 2 minutes, respring, relaunch Lara, and try again.")
                            .fontWeight(.semibold)
                            .foregroundColor(.red)
                    }
                }
                .font(.footnote)
            }
            #endif
        }
    }
    
    private var ActionsSection: some View {
        Section(header: HeaderLabel(text: "Actions", icon: "wrench.and.screwdriver")) {
            Button("Respring", action: {
                mgr.respring()
            })
            
            Button("Panic!", action: {
                mgr.panic()
            })
            
            if isdebugged() {
                Button("Detach Debugger", action: {
                    exit(0)
                })
            }
        }
    }
    
    private var DebugSection: some View {
        Group {
            if weonadebugbuild_pjbweouttahereexclamationmark {
                if mgr.dsready {
                    Section(header: HeaderLabel(text: "Debug Only", icon: "ant")) {
                        LabeledContent("kernel_base") {
                            Text(String(format: "0x%llx", mgr.kernbase))
                                .font(.system(.body, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        LabeledContent("kernel_slide") {
                            Text(String(format: "0x%llx", mgr.kernslide))
                                .font(.system(.body, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
        }
    }

}

// Separate observer so a new stdout line invalidates only the log section,
// not the whole Applying screen (and the other tab's retained views).
private struct InlineLogsView: View {
    @ObservedObject private var logger = globallogger
    @AppStorage("logsdisplaymode") private var selectedlogsdisplaymode: logsdisplaymode = .toolbar
    @AppStorage("loggerNoBS") private var loggernobs: Bool = true

    var body: some View {
        if selectedlogsdisplaymode == .content {
            Section {
                ScrollView {
                    if loggernobs {
                        let combined = logger.logs.joined(separator: "\n")
                        Text(combined)
                            .font(.system(size: 13, design: .monospaced))
                            .lineSpacing(1)
                            .textSelection(.enabled)
                            .onTapGesture {
                                UIPasteboard.general.string = combined
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            }
                    } else {
                        ForEach(Array(logger.logs.enumerated()), id: \.offset) { _, log in
                            Text(log)
                                .font(.system(size: 13, design: .monospaced))
                                .lineSpacing(1)
                                .textSelection(.enabled)
                                .onTapGesture {
                                    UIPasteboard.general.string = log
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                }
                        }
                    }
                }
                .frame(height: 250)

                Button("Copy All") {
                    UIPasteboard.general.string = logger.logs.joined(separator: "\n\n")
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                }

                Button("Clear") {
                    logger.clear()
                }
                .foregroundColor(.red)
            } header: {
                HeaderLabel(text: "Logs", icon: "terminal")
            }
        }
    }
}

#Preview {
    ContentView()
        .environmentObject(laramgr())
}
