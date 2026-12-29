//
//  MobileGestaltExtrasView.swift
//  lara — System: MobileGestalt extras beyond lara's GestaltView.
//  Adds Cyanide's Green Tea restrictions toggle, wallpaper parallax, iPadOS UI,
//  internal flag cleanup, and backup/restore. Uses lara's overwrite helper.
//

import SwiftUI

struct MobileGestaltExtrasView: View {
    @ObservedObject var mgr: laramgr
    @State private var mg: NSMutableDictionary = NSMutableDictionary()
    @State private var loaded = false
    @State private var revision = 0
    @State private var status = ""
    @State private var working = false

    private let mgPath = "/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/com.apple.MobileGestalt.plist"
    private let greenTeaKey = "iyfxmLogGVIaH7aEgqwcIA"
    private let notGreenTeaKey = "4snMZS8LJkSctKypt2m+xA"
    private let ipadClassKey = "mtrAoWJ3gsq+I90ZnQ0vQw"
    private let ipadKeys = [
        "uKc7FPnEO++lVhHWHFlGbQ", "mG0AnH/Vy1veoqoLRAIgTA", "UCG5MkVahJxG1YULbbd5Bg",
        "ZYqko/XM5zD3XBfN5RmaXA", "nVh/gwNpy7Jv1NOk00CMrw", "qeaj75wk3HF4DwQ8qbIi7g"
    ]
    private let internalKeys = ["EqrsVvjcYDdxHBiQmGhAWw", "Oji6HRoPi7rH7HPdWVakuw", "LBJfwOEzExRxzlAnSuI7eg"]
    private let parallaxKey = "UIParallaxCapability"

    private var fm: FileManager { FileManager.default }
    private var backupDir: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MobileGestalt", isDirectory: true)
    }
    private var originalURL: URL { backupDir.appendingPathComponent("Original.plist") }
    private var backupsURL: URL { backupDir.appendingPathComponent("Backups", isDirectory: true) }

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Status"), icon: "cpu")) {
                HStack {
                    Text(L("Cache"))
                    Spacer()
                    Text(L(loaded ? "Loaded" : "Not loaded"))
                        .foregroundColor(loaded ? .green : .secondary)
                        .monospaced()
                }
                Button {
                    load()
                } label: {
                    Label(L("Reload"), systemImage: "arrow.clockwise")
                }
                .disabled(working || !mgr.sbxready)
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundColor(.secondary)
                }
            }

            Section(header: HeaderLabel(text: L("Extras"), icon: "gearshape.2")) {
                Toggle(L("Disable Wallpaper Parallax"), isOn: parallaxBinding())
                Toggle(L("Remove China Restrictions (Experimental)"), isOn: greenTeaBinding())
                    .disabled(!greenTeaAvailable())
                Toggle(L("iPadOS Interface (Risky)"), isOn: ipadBinding())
                Toggle(L("Internal Features"), isOn: internalBinding())
            }

            Section(header: HeaderLabel(text: L("Apply"), icon: "checkmark.circle")) {
                Button {
                    applyChanges()
                } label: {
                    if working {
                        HStack { Text(L("Writing…")); Spacer(); ProgressView() }
                    } else {
                        Label(L("Apply MobileGestalt Extras"), systemImage: "square.and.arrow.down")
                    }
                }
                .disabled(working || !loaded || !mgr.sbxready)
                Button(role: .destructive) {
                    restoreOriginal()
                } label: {
                    Label(L("Restore Original Cache"), systemImage: "arrow.counterclockwise")
                }
                .disabled(working || !mgr.sbxready || !fm.fileExists(atPath: originalURL.path))
            }

            Section(footer: Text(L("These keys modify the MobileGestalt cache. A reboot is required. Keep a backup; enabling the iPadOS interface is risky and unsupported with an alphanumeric passcode."))) {
                EmptyView()
            }

            CyanideStatusLogBox()
        }
        .navigationTitle("MobileGestalt Extras")
        .onAppear {
            cySyncVarRW(mgr)
            load()
        }
    }

    // MARK: - Loading

    private func load() {
        guard mgr.sbxready else { return }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: mgPath)),
              let parsed = try? PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: nil) as? NSMutableDictionary,
              parsed["CacheExtra"] is NSMutableDictionary else {
            status = L("Could not load MobileGestalt cache.")
            loaded = false
            return
        }
        try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: originalURL.path) {
            try? data.write(to: originalURL, options: .atomic)
        }
        mg = parsed
        loaded = true
        revision += 1
        status = L("Loaded.")
    }

    private func extra() -> NSMutableDictionary {
        if let e = mg["CacheExtra"] as? NSMutableDictionary { return e }
        let e = NSMutableDictionary()
        mg["CacheExtra"] = e
        return e
    }

    private func cacheData() -> NSMutableData? {
        if let d = mg["CacheData"] as? NSMutableData { return d }
        if let d = mg["CacheData"] as? NSData {
            let m = d.mutableCopy() as! NSMutableData
            mg["CacheData"] = m
            return m
        }
        return nil
    }

    private func originalExtra() -> [String: Any] {
        guard let data = try? Data(contentsOf: originalURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let extra = plist["CacheExtra"] as? [String: Any] else { return [:] }
        return extra
    }

    private func originalCacheData() -> NSData? {
        guard let data = try? Data(contentsOf: originalURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let d = plist["CacheData"] as? NSData else { return nil }
        return d
    }

    private func offset(_ key: String) -> Int {
        key.withCString { findcachedataoff($0) }
    }

    private func readInt64(_ key: String, from data: NSData?) -> Int64? {
        guard let data else { return nil }
        let off = offset(key)
        guard off >= 0, off + 8 <= data.length else { return nil }
        var value: Int64 = 0
        data.getBytes(&value, range: NSRange(location: off, length: 8))
        return value
    }

    private func writeInt64(_ key: String, value: Int64, to data: NSMutableData) -> Bool {
        let off = offset(key)
        guard off >= 0, off + 8 <= data.length else { return false }
        var v = value
        data.replaceBytes(in: NSRange(location: off, length: 8), withBytes: &v)
        return true
    }

    // MARK: - Bindings

    private func parallaxBinding() -> Binding<Bool> {
        Binding(get: {
            _ = revision
            return (extra()[parallaxKey] as? Int) == 0
        }, set: { on in
            let e = extra()
            if on { e[parallaxKey] = 0 }
            else if let orig = originalExtra()[parallaxKey] { e[parallaxKey] = orig }
            else { e.removeObject(forKey: parallaxKey) }
            revision += 1
        })
    }

    private func greenTeaAvailable() -> Bool {
        _ = revision
        guard let data = cacheData() else { return false }
        guard let g = readInt64(greenTeaKey, from: data), let n = readInt64(notGreenTeaKey, from: data) else { return false }
        return (g == 0 || g == 1) && (n == 0 || n == 1)
    }

    private func greenTeaBinding() -> Binding<Bool> {
        Binding(get: {
            _ = revision
            guard let data = cacheData(),
                  let origG = readInt64(greenTeaKey, from: originalCacheData()),
                  let origN = readInt64(notGreenTeaKey, from: originalCacheData()),
                  let g = readInt64(greenTeaKey, from: data),
                  let n = readInt64(notGreenTeaKey, from: data) else { return false }
            let restricted = origG == 1 && origN == 0
            return restricted && g == 0 && n == 1
        }, set: { on in
            guard let data = cacheData() else { return }
            let origG = readInt64(greenTeaKey, from: originalCacheData()) ?? 1
            let origN = readInt64(notGreenTeaKey, from: originalCacheData()) ?? 0
            _ = writeInt64(greenTeaKey, value: on ? 0 : origG, to: data)
            _ = writeInt64(notGreenTeaKey, value: on ? 1 : origN, to: data)
            revision += 1
        })
    }

    private func ipadBinding() -> Binding<Bool> {
        Binding(get: {
            _ = revision
            return (extra()[ipadKeys[0]] as? Int) == 1
        }, set: { on in
            let e = extra()
            if on {
                guard (e["+3Uf0Pm5F8Xy7Onyvko0vA"] as? String) == "iPhone" else { return }
                if let data = cacheData() {
                    _ = writeInt64(ipadClassKey, value: 3, to: data)
                }
                for k in ipadKeys { e[k] = 1 }
            } else {
                if let data = cacheData() {
                    let orig = readInt64(ipadClassKey, from: originalCacheData()) ?? 1
                    _ = writeInt64(ipadClassKey, value: orig, to: data)
                }
                let origExtra = originalExtra()
                for k in ipadKeys {
                    if let v = origExtra[k] { e[k] = v } else { e.removeObject(forKey: k) }
                }
            }
            revision += 1
        })
    }

    private func internalBinding() -> Binding<Bool> {
        Binding(get: {
            _ = revision
            guard let data = cacheData(), let v = readInt64(internalKeys[0], from: data) else { return false }
            return v == 1
        }, set: { on in
            guard let data = cacheData() else { return }
            for k in internalKeys {
                let orig = readInt64(k, from: originalCacheData()) ?? 0
                _ = writeInt64(k, value: on ? 1 : orig, to: data)
            }
            revision += 1
        })
    }

    // MARK: - Write / Restore

    private func applyChanges() {
        guard mgr.sbxready else { status = L("SBX is not ready."); return }
        guard PropertyListSerialization.propertyList(mg, isValidFor: .binary) else {
            status = L("Invalid property list; write aborted.")
            return
        }
        guard let out = try? PropertyListSerialization.data(fromPropertyList: mg, format: .binary, options: 0), !out.isEmpty else {
            status = L("Serialization failed.")
            return
        }
        working = true
        status = L("Writing cache…")
        DispatchQueue.global(qos: .userInitiated).async {
            try? fm.createDirectory(at: backupsURL, withIntermediateDirectories: true)
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd HH.mm.ss"
            let backup = backupsURL.appendingPathComponent(fmt.string(from: Date()) + ".plist")
            if let cur = try? Data(contentsOf: URL(fileURLWithPath: mgPath)) {
                try? cur.write(to: backup, options: .atomic)
            }
            let res = laramgr.shared.lara_overwritefile(target: mgPath, data: out)
            var ok = res.ok
            if ok, let check = try? Data(contentsOf: URL(fileURLWithPath: mgPath)),
               let parsed = try? PropertyListSerialization.propertyList(from: check, options: [], format: nil) as? [String: Any] {
                ok = parsed["CacheExtra"] is [String: Any]
            }
            DispatchQueue.main.async {
                working = false
                status = ok ? L("Applied. Reboot to see changes.") : L("Write failed. Check the log.")
                laramgr.shared.logmsg("[MGExtras] apply ok=\(ok)")
            }
        }
    }

    private func restoreOriginal() {
        working = true
        DispatchQueue.global(qos: .userInitiated).async {
            var ok = false
            if let data = try? Data(contentsOf: originalURL) {
                ok = laramgr.shared.lara_overwritefile(target: mgPath, data: data).ok
            }
            DispatchQueue.main.async {
                working = false
                if ok { load() }
                status = ok ? L("Original cache restored.") : L("Restore failed.")
                laramgr.shared.logmsg("[MGExtras] restore ok=\(ok)")
            }
        }
    }
}
