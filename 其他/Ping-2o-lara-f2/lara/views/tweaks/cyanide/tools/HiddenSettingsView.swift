//
//  HiddenSettingsView.swift
//  lara
//
//  Hidden preference toggles (ported from Cyanide's Hidden Settings tool,
//  originally from lara's lara_pref_toggles, written via lara's
//  Managed Preferences plist helpers).
//

import SwiftUI

private struct HiddenPrefToggle: Identifiable {
    let id: String
    let title: String
    let detail: String
    let key: String
    let path: String
}

struct HiddenSettingsView: View {
    @ObservedObject private var mgr = laramgr.shared
    @State private var values: [String: Bool] = [:]
    @State private var status: String?
    @State private var loading = false

    private let toggles: [HiddenPrefToggle] = [
        HiddenPrefToggle(id: "touches", title: "Show Touches",
                         detail: "Draws a dot wherever you touch the screen.",
                         key: "BKDigitizerVisualizeTouches", path: fileloc.backboardd.rawValue),
        HiddenPrefToggle(id: "build", title: "Show Build Version",
                         detail: "Shows the iOS build number in the status bar.",
                         key: "UIStatusBarShowBuildVersion", path: fileloc.globalprefs.rawValue),
        HiddenPrefToggle(id: "metalhud", title: "Metal HUD in All Apps",
                         detail: "Shows the Metal frame-rate overlay in apps that render with Metal.",
                         key: "MetalForceHudEnabled", path: fileloc.globalprefs.rawValue),
        HiddenPrefToggle(id: "lowbatt", title: "Disable Low Battery Alerts",
                         detail: "No more 20 % / 10 % battery pop-ups.",
                         key: "SBHideLowPowerAlerts", path: fileloc.springboard.rawValue),
        HiddenPrefToggle(id: "breadcrumbs", title: "Disable Breadcrumbs",
                         detail: "No \"◀ App\" back link in the status bar after switching apps.",
                         key: "SBNeverBreadcrumb", path: fileloc.springboard.rawValue),
        HiddenPrefToggle(id: "lockafterrespring", title: "Disable Lock After Respring",
                         detail: "The device stays unlocked after a respring.",
                         key: "SBDontLockAfterCrash", path: fileloc.springboard.rawValue),
        HiddenPrefToggle(id: "pastesound", title: "Play Sound on Paste",
                         detail: "Plays a sound when an app reads the clipboard.",
                         key: "PlaySoundOnPaste", path: fileloc.pasteboard.rawValue),
        HiddenPrefToggle(id: "pastenotify", title: "System Paste Notifications",
                         detail: "Shows a banner whenever an app pastes.",
                         key: "AnnounceAllPastes", path: fileloc.pasteboard.rawValue),
        HiddenPrefToggle(id: "appstoredbg", title: "App Store Debug Gesture",
                         detail: "Enables the App Store's hidden debug menu gesture.",
                         key: "debugGestureEnabled", path: fileloc.appstore.rawValue),
        HiddenPrefToggle(id: "notesdbg", title: "Notes Debug Mode",
                         detail: "Enables Notes' debug mode.",
                         key: "DebugModeEnabled", path: fileloc.notes.rawValue)
    ]

    private var canWrite: Bool { mgr.sbxready || mgr.vfsready }

    var body: some View {
        List {
            Section {
                if !canWrite {
                    Text("Sandbox escape or VFS is not ready. Preferences are read-only.")
                        .foregroundColor(.secondary)
                }
                if loading {
                    HStack {
                        Text("Reading preferences...")
                        Spacer()
                        ProgressView()
                    }
                }
                Button {
                    loadAll()
                } label: {
                    Label("Refresh Values", systemImage: "arrow.clockwise")
                }
                .disabled(loading)
                if let status, !status.isEmpty {
                    Text(L(status))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            } header: {
                HeaderLabel(text: "Status", icon: "eye.slash.fill")
            } footer: {
                Text("Most toggles need a respring to take effect. Off removes the key so iOS returns to its default. Some keys overlap with lara's MobileGestalt toggles.")
            }

            Section {
                ForEach(toggles) { pref in
                    Toggle(isOn: Binding(
                        get: { values[pref.id] ?? false },
                        set: { on in setValue(pref, on: on) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pref.title)
                            Text(L(pref.detail))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .disabled(!canWrite || loading)
                }
            } header: {
                HeaderLabel(text: "Preferences", icon: "slider.horizontal.3")
            }
        }
        .navigationTitle("Hidden Settings")
        .onAppear {
            loadAll()
        }
    }

    private func readValue(_ pref: HiddenPrefToggle) -> Bool? {
        if let direct = NSDictionary(contentsOfFile: pref.path), let value = direct[pref.key] {
            if let b = value as? Bool { return b }
            if let n = value as? NSNumber { return n.boolValue }
            return nil
        }
        if let data = mgr.vfsready ? mgr.vfsread(path: pref.path, maxSize: 2 * 1024 * 1024) : nil,
           let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
           let dict = obj as? [String: Any], let value = dict[pref.key] {
            if let b = value as? Bool { return b }
            if let n = value as? NSNumber { return n.boolValue }
        }
        return nil
    }

    private func loadAll() {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        var next: [String: Bool] = [:]
        for pref in toggles {
            next[pref.id] = readValue(pref) ?? false
        }
        values = next
    }

    private func setValue(_ pref: HiddenPrefToggle, on: Bool) {
        guard canWrite else {
            status = "Sandbox escape or VFS is not ready."
            return
        }
        let result = mgr.setplistvalue(path: pref.path, key: (pref.key, on ? true : nil), force: true)
        if result.ok {
            values[pref.id] = on
            status = "\(pref.title): \(on ? "enabled" : "removed"). Respring to apply."
            mgr.logmsg("(hidden) \(pref.key) -> \(on ? "true" : "removed")")
        } else {
            status = "\(pref.title) failed: \(result.message)"
            mgr.logmsg("(hidden) \(pref.key) failed: \(result.message)")
            loadAll()
        }
    }
}
