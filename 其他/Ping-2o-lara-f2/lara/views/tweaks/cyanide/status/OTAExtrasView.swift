//
//  OTAExtrasView.swift
//  lara — System: OTA Updates status + enable cleanup.
//  Adds Cyanide's status readout and enable-time cleanup on top of lara's
//  existing OTAView (launchd disabled.plist via ota_set_disabled).
//

import SwiftUI
import notify

struct OTAExtrasView: View {
    @ObservedObject var mgr: laramgr
    @State private var status = ""
    @State private var working = false
    @State private var daemonStates: [(String, Bool)] = []

    private let plistPath = "/private/var/db/com.apple.xpc.launchd/disabled.plist"
    private let daemonLabels = [
        "com.apple.mobile.softwareupdated",
        "com.apple.OTATaskingAgent",
        "com.apple.softwareupdateservicesd",
        "com.apple.mobile.NRDUpdated"
    ]
    private let mgPath = "/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/com.apple.MobileGestalt.plist"
    private let catalogPrefs = [
        "/var/mobile/Library/Preferences/com.apple.softwareupdateservicesd.plist",
        "/var/mobile/Library/Preferences/com.apple.MobileSoftwareUpdate.plist"
    ]
    private let mgInternalKeys = ["EqrsVvjcYDdxHBiQmGhAWw", "Oji6HRoPi7rH7HPdWVakuw", "LBJfwOEzExRxzlAnSuI7eg"]

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Status"), icon: "icloud.slash")) {
                if daemonStates.isEmpty {
                    Text(L("Tap Refresh to read OTA daemon state.")).foregroundColor(.secondary)
                } else {
                    ForEach(daemonStates, id: \.0) { item in
                        HStack {
                            Text(item.0).font(.caption)
                            Spacer()
                            Image(systemName: item.1 ? "checkmark.circle.fill" : "xmark.circle")
                                .foregroundColor(item.1 ? .red : .secondary)
                        }
                    }
                }
                Button {
                    refresh()
                } label: {
                    Label(L("Refresh State"), systemImage: "arrow.clockwise")
                }
                .disabled(!mgr.sbxready && !mgr.vfsready)
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundColor(.secondary)
                }
            }

            Section(header: HeaderLabel(text: L("Actions"), icon: "wrench.and.screwdriver")) {
                Button {
                    setOTA(disabled: true)
                } label: {
                    Label(L("Disable OTA Updates"), systemImage: "nosign")
                }
                .disabled(working || !mgr.vfsready)
                Button {
                    setOTA(disabled: false)
                } label: {
                    Label(L("Enable OTA Updates + Cleanup"), systemImage: "checkmark.circle")
                }
                .disabled(working || !mgr.vfsready)
            }

            Section(footer: Text(L("Modifies launchd's disabled.plist through lara's VFS primitive. Enabling also resets the OTA catalog preference and the MobileGestalt internal flags. Reboot to apply."))) {
                EmptyView()
            }

            CyanideStatusLogBox()
        }
        .navigationTitle("OTA Updates (Extras)")
        .onAppear {
            cySyncVarRW(mgr)
            refresh()
        }
    }

    private func readPlistData(_ path: String) -> Data? {
        if let d = try? Data(contentsOf: URL(fileURLWithPath: path)) { return d }
        if mgr.vfsready { return mgr.vfsread(path: path, maxSize: 2 * 1024 * 1024) }
        return nil
    }

    private func refresh() {
        guard let data = readPlistData(plistPath),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            daemonStates = daemonLabels.map { ($0, false) }
            status = L("Could not read disabled.plist.")
            return
        }
        daemonStates = daemonLabels.map { ($0, (plist[$0] as? Bool) == true) }
        let blocked = daemonStates.filter { $0.1 }.count
        status = LF("%d of %d update daemons blocked.", blocked, daemonLabels.count)
    }

    private func setOTA(disabled: Bool) {
        working = true
        status = disabled ? L("Disabling OTA updates…") : L("Enabling OTA updates…")
        DispatchQueue.global(qos: .userInitiated).async {
            var ok = ota_set_disabled(disabled)
            if !disabled && ok {
                ok = runEnableCleanup()
            }
            DispatchQueue.main.async {
                working = false
                refresh()
                status = ok ? L("Done. Reboot to apply.") : L("Operation failed. Check the log.")
                mgr.logmsg("[OTA] \(disabled ? "disable" : "enable") ok=\(ok)")
            }
        }
    }

    private func runEnableCleanup() -> Bool {
        var ok = true
        for path in catalogPrefs {
            var plist: NSMutableDictionary = NSMutableDictionary()
            if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
               let parsed = try? PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: nil) as? NSMutableDictionary {
                plist = parsed
            }
            if (plist["SUQueryCustomerBuilds"] as? Bool) == true { continue }
            plist["SUQueryCustomerBuilds"] = true
            if let out = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                let res = mgr.lara_overwritefile(target: path, data: out)
                if !res.ok { ok = false }
            } else { ok = false }
        }
        notify_post("SUPreferencesChangedNotification")

        guard mgr.sbxready, let data = try? Data(contentsOf: URL(fileURLWithPath: mgPath)),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: nil) as? NSMutableDictionary,
              let cacheData = plist["CacheData"] as? NSMutableData else {
            return ok
        }
        var changed = false
        for key in mgInternalKeys {
            let off = key.withCString { findcachedataoff($0) }
            guard off >= 0, off + 8 <= cacheData.length else { continue }
            var old: Int64 = 0
            cacheData.getBytes(&old, range: NSRange(location: off, length: 8))
            if old != 0 {
                var zero: Int64 = 0
                cacheData.replaceBytes(in: NSRange(location: off, length: 8), withBytes: &zero)
                changed = true
            }
        }
        if changed, let out = try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0) {
            let res = mgr.lara_overwritefile(target: mgPath, data: out)
            if !res.ok { ok = false }
        }
        return ok
    }
}
