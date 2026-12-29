//
//  WatchPairingOverrideView.swift
//  lara — System: Apple Watch pairing compatibility override.
//  Logic ported from Cyanide's nano_registry (AGPL-3.0); file operations use
//  lara's SBX/VFS write primitives.
//

import SwiftUI
import notify

struct WatchPairingOverrideView: View {
    @ObservedObject var mgr: laramgr
    @AppStorage("cy.nano.max") private var maxPairing: Int = 99
    @AppStorage("cy.nano.min") private var minPairing: Int = 23
    @AppStorage("cy.nano.minChip") private var minChip: Int = 10
    @AppStorage("cy.nano.minQuick") private var minQuick: Int = 6
    @State private var status = ""
    @State private var working = false

    private let plistPath = "/var/mobile/Library/Preferences/com.apple.NanoRegistry.plist"
    private let daemonPlistPath = "/var/mobile/Library/Preferences/com.apple.nanoregistryd.plist"
    private let assetName = "NanoRegistryPairingCompatibilityIndex.plist"
    private let keys = [
        "maxPairingCompatibilityVersion",
        "minPairingCompatibilityVersion",
        "minPairingCompatibilityVersionWithChipID",
        "minQuickSwitchCompatibilityVersion"
    ]

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Preset"), icon: "applewatch")) {
                Button {
                    maxPairing = 99; minPairing = 23; minChip = 10; minQuick = 6
                } label: {
                    Label(L("Use watchOS Range 99/23/10/6"), systemImage: "wand.and.stars")
                }
            }

            Section(header: HeaderLabel(text: L("Pairing Limits"), icon: "slider.horizontal.3")) {
                Stepper(LF("Max pairing: %d", maxPairing), value: $maxPairing, in: 1...255)
                Stepper(LF("Min pairing: %d", minPairing), value: $minPairing, in: 0...255)
                Stepper(LF("Min pairing (chip ID): %d", minChip), value: $minChip, in: 0...255)
                Stepper(LF("Min quick switch: %d", minQuick), value: $minQuick, in: 0...255)
            }

            Section(header: HeaderLabel(text: L("Actions"), icon: "wrench.and.screwdriver")) {
                Button {
                    applyOverride()
                } label: {
                    if working {
                        HStack { Text(L("Working…")); Spacer(); ProgressView() }
                    } else {
                        Label(L("Apply Pairing Override"), systemImage: "checkmark.circle")
                    }
                }
                .disabled(working || !mgr.sbxready)
                Button(role: .destructive) {
                    clearOverride()
                } label: {
                    Label(L("Clear Override"), systemImage: "trash")
                }
                .disabled(working || !mgr.sbxready)
                Button {
                    seedCompatibilityIndex()
                } label: {
                    Label(L("Seed Phone Compatibility Index"), systemImage: "list.bullet.rectangle")
                }
                .disabled(working || !mgr.sbxready)
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundColor(.secondary)
                }
            }

            Section(footer: Text(L("These are pairing protocol generations, not Apple Watch model numbers. Respring or reboot after applying so the system reloads the values."))) {
                EmptyView()
            }

            CyanideStatusLogBox()
        }
        .navigationTitle("Watch Pairing Override")
        .onAppear {
            cySyncVarRW(mgr)
            loadCurrent()
        }
    }

    private func loadCurrent() {
        guard mgr.sbxready, let data = try? Data(contentsOf: URL(fileURLWithPath: plistPath)),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return
        }
        if let v = plist[keys[0]] as? Int { maxPairing = v }
        if let v = plist[keys[1]] as? Int { minPairing = v }
        if let v = plist[keys[2]] as? Int { minChip = v }
        if let v = plist[keys[3]] as? Int { minQuick = v }
    }

    private func writePlist(_ path: String, _ plist: Any, label: String) -> Bool {
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0) else {
            status = L("Could not serialize the property list.")
            return false
        }
        let res = mgr.lara_overwritefile(target: path, data: data)
        if !res.ok {
            status = LF("%@ failed: %@", label, res.message)
            mgr.logmsg("[WatchPairing] \(label) failed: \(res.message)")
            return false
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        notify_post("com.apple.nanoregistry.pairingcompatibilityversion")
        return true
    }

    private func applyOverride() {
        guard minPairing <= maxPairing, minChip <= maxPairing, minQuick <= maxPairing else {
            status = L("Minimum values must not exceed the maximum.")
            return
        }
        working = true
        status = L("Writing override…")
        let maxV = maxPairing, minV = minPairing, chipV = minChip, quickV = minQuick
        DispatchQueue.global(qos: .userInitiated).async {
            var plist: NSMutableDictionary = NSMutableDictionary()
            if let data = try? Data(contentsOf: URL(fileURLWithPath: plistPath)),
               let parsed = try? PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: nil) as? NSMutableDictionary {
                plist = parsed
            }
            plist[keys[0]] = maxV
            plist[keys[1]] = minV
            plist[keys[2]] = chipV
            plist[keys[3]] = quickV
            let ok = writePlist(plistPath, plist, label: "Apply Pairing Override")
            DispatchQueue.main.async {
                working = false
                if ok {
                    status = L("Pairing override written. Respring before pairing.")
                    mgr.logmsg("[WatchPairing] wrote max=\(maxV) min=\(minV) chip=\(chipV) quick=\(quickV)")
                }
            }
        }
    }

    private func clearOverride() {
        working = true
        status = L("Clearing override…")
        DispatchQueue.global(qos: .userInitiated).async {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: plistPath)),
                  let plist = try? PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: nil) as? NSMutableDictionary else {
                DispatchQueue.main.async {
                    working = false
                    status = L("No override plist found.")
                }
                return
            }
            var removed = 0
            for k in keys {
                if plist[k] != nil { plist.removeObject(forKey: k); removed += 1 }
            }
            var ok = true
            if removed > 0 {
                ok = writePlist(plistPath, plist, label: "Clear Override")
            }
            DispatchQueue.main.async {
                working = false
                status = ok ? LF("Cleared %d override key(s).", removed) : L("Clear failed.")
                mgr.logmsg("[WatchPairing] cleared \(removed) key(s) ok=\(ok)")
            }
        }
    }

    private func seedCompatibilityIndex() {
        working = true
        status = L("Seeding compatibility index…")
        let maxV = maxPairing
        DispatchQueue.global(qos: .userInitiated).async {
            guard let dData = try? Data(contentsOf: URL(fileURLWithPath: daemonPlistPath)),
                  let dPlist = try? PropertyListSerialization.propertyList(from: dData, options: [], format: nil) as? [String: Any],
                  let urlStr = dPlist["latestAssetURL"] as? String, !urlStr.isEmpty else {
                DispatchQueue.main.async {
                    working = false
                    status = L("No latestAssetURL in com.apple.nanoregistryd.plist.")
                }
                return
            }
            var assetPath = urlStr
            if let url = URL(string: urlStr), url.isFileURL { assetPath = url.path }
            let compatPath = assetPath.hasSuffix("/") ? assetPath + assetName : assetPath + "/" + assetName
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: compatPath)),
                  let root = try? PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: nil) as? NSMutableDictionary,
                  let iphone = root["iPhone"] as? NSMutableDictionary else {
                DispatchQueue.main.async {
                    working = false
                    status = L("Compatibility index missing or unreadable.")
                }
                return
            }
            var info = utsname()
            uname(&info)
            let machine = withUnsafePointer(to: &info.machine) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) { String(cString: $0) }
            }
            let backup = compatPath + ".lara.bak"
            if !FileManager.default.fileExists(atPath: backup) {
                try? FileManager.default.copyItem(atPath: compatPath, toPath: backup)
            }
            iphone[machine] = maxV
            root["iPhone"] = iphone
            let ok = writePlist(compatPath, root, label: "Seed Compatibility Index")
            DispatchQueue.main.async {
                working = false
                status = ok ? LF("Seeded %@ = %d.", machine, maxV) : L("Seed failed.")
                mgr.logmsg("[WatchPairing] seed \(machine)=\(maxV) ok=\(ok)")
            }
        }
    }
}
