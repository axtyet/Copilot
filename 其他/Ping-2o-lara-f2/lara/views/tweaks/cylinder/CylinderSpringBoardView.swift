//
//  CylinderSpringBoardView.swift
//  lara-f2 — Cylinder port (MIT, ryannair05/Cylinder-Reborn)
//
//  RemoteCall probe of Cylinder's SpringBoard hook points, the one supporting
//  hook expressible with existing IMP substitution (-[SBFolderView
//  iconVisibilityHandling] -> 0), SpringBoard prefs plist export and an
//  honest statement of what lara's current primitives cannot do (per-frame
//  in-SpringBoard Lua execution).
//

import SwiftUI

struct CylinderSpringBoardView: View {
    @ObservedObject var mgr: laramgr
    @ObservedObject var prefs: CylinderPrefs
    @ObservedObject var catalog: CylinderCatalogModel

    @State private var probes: [CylinderHookProbe] = []
    @State private var status = ""
    @State private var log = ""
    @State private var running = false
    @State private var hookInstalled = false
    @State private var probeSummary = ""

    private let prefsTarget = "/var/mobile/Library/Preferences/com.ryannair05.cylinder.plist"

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "SpringBoard RemoteCall", icon: "terminal")) {
                HStack {
                    Text(L("SpringBoard RemoteCall"))
                    Spacer()
                    if mgr.rcready {
                        Image(systemName: "checkmark.circle").foregroundColor(.green)
                    } else if mgr.rcrunning {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(L("Not initialized")).foregroundColor(.secondary)
                    }
                }
                if !mgr.rcready {
                    Button(L("Initialize RemoteCall")) {
                        mgr.rcinit(process: "SpringBoard", migbypass: false)
                    }
                    .disabled(!mgr.dsready || mgr.rcrunning || isdebugged())
                }
            }

            Section(header: HeaderLabel(text: "RemoteCall Actions", icon: "wrench.and.screwdriver"),
                    footer: Text("Probe inspects the Objective-C runtime in SpringBoard via lara's RemoteCall. The visibility hook substitutes SBFolderView.iconVisibilityHandling with NSObject.isProxy's IMP (returns 0 / SBIconVisibilityHandlingNone) and is journaled per SpringBoard session for restore. It is a supporting Cylinder hook only and does not animate icons by itself. The prefs export writes the classic com.ryannair05.cylinder.plist via lara's file-write primitives for an in-SpringBoard Cylinder runtime.")) {
                Button {
                    probeHooks()
                } label: {
                    HStack {
                        Label("Probe Cylinder Hook Points", systemImage: "magnifyingglass")
                        Spacer()
                        if running { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(running || !mgr.rcready)

                Button {
                    installVisibilityHook()
                } label: {
                    Label("Install Visibility Hook", systemImage: "eye.slash")
                }
                .disabled(running || !mgr.rcready || hookInstalled)

                Button {
                    restoreVisibilityHook()
                } label: {
                    Label("Restore Visibility Hook", systemImage: "arrow.uturn.backward")
                }
                .disabled(running || !mgr.rcready || !hookInstalled)

                HStack {
                    Text(L("Visibility Hook"))
                    Spacer()
                    Text(hookInstalled ? L("Installed") : L("Not installed"))
                        .foregroundColor(hookInstalled ? .green : .secondary)
                }

                Button {
                    exportPrefsPlist()
                } label: {
                    Label("Write Prefs Plist to SpringBoard Domain", systemImage: "doc.badge.gearshape")
                }
                .disabled(running || (!mgr.vfsready && !mgr.sbxready))

                if !mgr.vfsready && !mgr.sbxready {
                    Text(L("VFS or sandbox escape must be initialized to write the prefs plist."))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }

            if !status.isEmpty {
                Section {
                    Text(status)
                        .font(.footnote)
                        .textSelection(.enabled)
                }
            }

            if !probes.isEmpty {
                Section(header: HeaderLabel(text: "Hook Point Probe", icon: "list.bullet.rectangle"),
                        footer: Text(probeSummary)) {
                    ForEach(probes) { probe in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: probe.methodFound ? "checkmark.circle.fill" :
                                    (probe.classFound ? "minus.circle" : "xmark.circle"))
                                .foregroundColor(probe.methodFound ? .green : (probe.classFound ? .orange : .red))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(probe.label)
                                    .font(.system(.caption, design: .monospaced))
                                Text(probe.methodFound ? "IMP \(probe.imp)" :
                                        (probe.classFound ? "method not found" : "class not found"))
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }

            Section(header: HeaderLabel(text: "Live Animation Limitation", icon: "exclamationmark.triangle"),
                    footer: Text("No fake success: Apply for live page-swipe animation is intentionally not exposed here because lara's current primitives cannot run Lua per frame inside SpringBoard. Everything else in this port (Lua 5.5 runtime, bundled scripts, effect/formula selection, in-app preview and validation) works in-process.")) {
                Text("Cylinder's tweak hooks SpringBoard and evaluates Lua on every page scroll frame. lara's existing primitives are RemoteCall (call existing functions / read-write remote memory / substitute an IMP with another existing IMP) plus VFS/sbx file writes. There is no persistent code-injection or dylib-loading primitive into SpringBoard, and the app's embedded Lua runtime lives in lara's address space, not SpringBoard's. Substituting IMPs with existing functions cannot express the per-frame scroll callback.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                Text("Exact hook points an in-SpringBoard runtime needs (all probed above):")
                    .font(.footnote)
                Text("""
                • SBFolderView -scrollViewDidScroll:  (run Lua per visible SBIconListView; modern getLeadingVisiblePageIndex:trailingVisiblePageIndex: / iconListViewForPageIndex: / _scrollOffsetForPageAtIndex: and legacy subview walk)
                • SBIconListView -willRemoveSubview: / -didAddSubview: / -setIconsNeedLayout  (attach/detach icon views, restore before layout)
                • SBFolderView -iconVisibilityHandling / -updateVisibleColumnRangeWithTotalLists:columnsPerList:iconVisibilityHandling:  (keep offscreen icons visible while transformed)
                • SBIconView -prepareToCrossfadeImageWithView:anchorPoint:options: / -cleanupAfterCrossfade
                • SBFluidSwitcherViewController -_temporarilyHideMatchMovedZoomDownAnimationViewAnimated:  (flying icon hand-back)
                • SpringBoard -applicationDidFinishLaunching:  (defer Lua init until UIScreen is valid)
                • Darwin notification com.ryannair05.cylinder/settingsChanged  (reload prefs/scripts)
                • Scripts directory: /Library/Cylinder (53+ bundled scripts, folder/name.lua, relative dofile include/)
                """)
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
            }

            if !log.isEmpty {
                Section(header: HeaderLabel(text: "Log", icon: "doc.text.magnifyingglass")) {
                    Text(log)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle("SpringBoard Apply & Hooks")
        .onAppear {
            hookInstalled = mgr.rcready ? CylinderSpringBoardBridge.visibilityInstalled : false
        }
    }

    private func appendLog(_ line: String) {
        let stamp = Self.formatter.string(from: Date())
        log = "[\(stamp)] \(line)\n" + log
        if log.count > 16000 { log = String(log.prefix(16000)) }
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private func runInSession(name: String,
                              work: @escaping () -> (Bool, String),
                              completion: @escaping (Bool, String) -> Void) {
        guard mgr.rcready, let proc = mgr.sbProc else {
            Alertinator.shared.alert(title: L("RemoteCall Not Ready"),
                                     body: L("Initialize RemoteCall on SpringBoard first (Applying tab)."))
            return
        }
        running = true
        status = "\(name)…"
        mgr.logmsg("(cyl) \(name)...")
        DispatchQueue.global(qos: .userInitiated).async {
            ch_remote_set_session(proc)
            let (ok, msg) = work()
            DispatchQueue.main.async {
                running = false
                status = msg
                appendLog("\(name): \(ok ? "OK" : "FAIL") — \(msg)")
                mgr.logmsg("(cyl) \(name) -> \(ok ? "ok" : "failed"): \(msg)")
                completion(ok, msg)
            }
        }
    }

    private func probeHooks() {
        var result: [CylinderHookProbe] = []
        runInSession(name: "Probe Hook Points") {
            result = CylinderSpringBoardBridge.probe()
            if result.isEmpty { return (false, "Probe failed or returned no rows.") }
            let found = result.filter { $0.methodFound }.count
            return (true, "Probe complete: \(found)/\(result.count) hook points resolved.")
        } completion: { ok, msg in
            probes = result
            let found = result.filter { $0.methodFound }.count
            let missing = result.count - found
            probeSummary = ok ? "\(found) methods found, \(missing) missing on this SpringBoard." : msg
        }
    }

    private func installVisibilityHook() {
        runInSession(name: "Install Visibility Hook") {
            let (code, msg) = CylinderSpringBoardBridge.installVisibilityHook()
            return (code == 1 || code == 2, msg)
        } completion: { _, _ in
            hookInstalled = CylinderSpringBoardBridge.visibilityInstalled
        }
    }

    private func restoreVisibilityHook() {
        runInSession(name: "Restore Visibility Hook") {
            let (code, msg) = CylinderSpringBoardBridge.restoreVisibilityHook()
            return (code == 1 || code == 2, msg)
        } completion: { _, _ in
            hookInstalled = CylinderSpringBoardBridge.visibilityInstalled
        }
    }

    private func exportPrefsPlist() {
        guard let data = prefs.springBoardPlistData() else {
            status = "Could not serialize Cylinder prefs plist."
            return
        }
        running = true
        status = "Writing \(prefsTarget)…"
        let target = prefsTarget
        DispatchQueue.global(qos: .userInitiated).async {
            let result = mgr.lara_overwritefile(target: target, data: data)
            DispatchQueue.main.async {
                running = false
                status = result.ok ? "Wrote \(target) (\(data.count) bytes)."
                                   : "Write failed: \(result.message)"
                appendLog("Write prefs plist: \(result.ok ? "OK" : "FAIL") — \(result.message)")
                mgr.logmsg("(cyl) Write prefs plist -> \(result.ok ? "ok" : "failed")")
            }
        }
    }
}
