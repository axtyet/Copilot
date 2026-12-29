//
//  SupervisionView.swift
//  lara — System: mark the device supervised with an organization name.
//  Logic ported from Cyanide (AGPL-3.0); file writes use lara's overwrite helper.
//

import SwiftUI

struct SupervisionView: View {
    @ObservedObject var mgr: laramgr
    @State private var stateText = ""
    @State private var orgName = ""
    @State private var supervised = false
    @State private var status = ""
    @State private var working = false

    private let plistPath = "/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.configurationprofiles/Library/ConfigurationProfiles/CloudConfigurationDetails.plist"
    private let org = "lara"
    private let originalKey = "cy.supervision.originals"
    private var backupURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SupervisionBackup.plist")
    }

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Status"), icon: "building.2")) {
                HStack {
                    Text(L("Supervision"))
                    Spacer()
                    Text(L(supervised ? "Supervised" : "Not supervised"))
                        .foregroundColor(supervised ? .orange : .secondary)
                        .monospaced()
                }
                if !orgName.isEmpty {
                    HStack {
                        Text(L("Organization"))
                        Spacer()
                        Text(orgName).foregroundColor(.secondary)
                    }
                }
                if !stateText.isEmpty {
                    Text(stateText).font(.caption).foregroundColor(.secondary)
                }
            }

            Section(header: HeaderLabel(text: L("Actions"), icon: "wrench.and.screwdriver")) {
                Button {
                    setSupervision(true)
                } label: {
                    Label(L("Activate Supervision"), systemImage: "checkmark.shield")
                }
                .disabled(working || !mgr.sbxready || (supervised && orgName == org))
                Button(role: .destructive) {
                    setSupervision(false)
                } label: {
                    Label(L("Deactivate Supervision"), systemImage: "xmark.shield")
                }
                .disabled(working || !mgr.sbxready || !supervised || orgName != org)
                Button {
                    restoreBackup()
                } label: {
                    Label(L("Restore Plist Backup"), systemImage: "arrow.counterclockwise")
                }
                .disabled(working || !mgr.sbxready || !FileManager.default.fileExists(atPath: backupURL.path))
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundColor(.secondary)
                }
            }

            Section(footer: Text(L("Only changes the IsSupervised flag and OrganizationName in CloudConfigurationDetails.plist. A device supervised by a real organization is left alone. Reopen Settings to see the result."))) {
                EmptyView()
            }

            CyanideStatusLogBox()
        }
        .navigationTitle("Supervision")
        .onAppear {
            cySyncVarRW(mgr)
            refresh()
        }
    }

    private func readPlist() -> (NSMutableDictionary, PropertyListSerialization.PropertyListFormat)? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: plistPath)) else {
            return (NSMutableDictionary(), .binary)
        }
        var fmt = PropertyListSerialization.PropertyListFormat.binary
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: &fmt) as? NSMutableDictionary else {
            return nil
        }
        return (obj, fmt)
    }

    private func refresh() {
        guard mgr.sbxready else {
            stateText = L("SBX is not ready.")
            return
        }
        if !FileManager.default.fileExists(atPath: plistPath) {
            supervised = false
            orgName = ""
            stateText = L("Plist missing; activation will create it.")
            return
        }
        guard let (plist, _) = readPlist() else {
            stateText = L("Could not read CloudConfigurationDetails.plist.")
            return
        }
        supervised = (plist["IsSupervised"] as? Bool) == true
        orgName = plist["OrganizationName"] as? String ?? ""
        if !supervised {
            stateText = L("Not supervised (stock).")
        } else if orgName == org {
            stateText = L("Supervised by lara.")
        } else {
            stateText = L("Supervised by another organization; left alone.")
        }
    }

    private func setSupervision(_ target: Bool) {
        working = true
        status = L("Updating…")
        DispatchQueue.global(qos: .userInitiated).async {
            guard let (plist, fmt) = readPlist() else {
                DispatchQueue.main.async { working = false; status = L("Could not read the plist.") }
                return
            }
            let defaults = UserDefaults.standard
            let fm = FileManager.default
            if let cur = try? Data(contentsOf: URL(fileURLWithPath: plistPath)), !fm.fileExists(atPath: backupURL.path) {
                try? cur.write(to: backupURL, options: .atomic)
            }
            let currentlySupervised = (plist["IsSupervised"] as? Bool) == true
            let currentOrg = plist["OrganizationName"] as? String ?? ""
            if target {
                if currentlySupervised && currentOrg != org {
                    DispatchQueue.main.async {
                        working = false
                        status = L("Already supervised by another organization; left unchanged.")
                    }
                    return
                }
                if currentlySupervised && currentOrg == org {
                    DispatchQueue.main.async { working = false; status = L("Already supervised by lara.") }
                    return
                }
                if defaults.dictionary(forKey: originalKey) == nil {
                    var saved: [String: Any] = [:]
                    if let v = plist["IsSupervised"] { saved["IsSupervised"] = v }
                    if let v = plist["OrganizationName"] { saved["OrganizationName"] = v }
                    defaults.set(saved, forKey: originalKey)
                }
                plist["IsSupervised"] = true
                plist["OrganizationName"] = org
            } else {
                if !currentlySupervised {
                    DispatchQueue.main.async { working = false; status = L("Not supervised; nothing to change.") }
                    return
                }
                if currentOrg != org {
                    DispatchQueue.main.async {
                        working = false
                        status = L("Supervised by another organization; left unchanged.")
                    }
                    return
                }
                if let saved = defaults.dictionary(forKey: originalKey) {
                    if let v = saved["IsSupervised"] { plist["IsSupervised"] = v } else { plist.removeObject(forKey: "IsSupervised") }
                    if let v = saved["OrganizationName"] { plist["OrganizationName"] = v } else { plist.removeObject(forKey: "OrganizationName") }
                } else {
                    plist.removeObject(forKey: "IsSupervised")
                    plist.removeObject(forKey: "OrganizationName")
                }
            }
            guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: fmt, options: 0) else {
                DispatchQueue.main.async { working = false; status = L("Serialization failed.") }
                return
            }
            let res = laramgr.shared.lara_overwritefile(target: plistPath, data: data)
            var ok = res.ok
            if ok, let check = try? Data(contentsOf: URL(fileURLWithPath: plistPath)),
               let checkPlist = try? PropertyListSerialization.propertyList(from: check, options: [], format: nil) as? [String: Any] {
                ok = (checkPlist["IsSupervised"] as? Bool == true) == target
            }
            if ok && !target { defaults.removeObject(forKey: originalKey) }
            DispatchQueue.main.async {
                working = false
                refresh()
                status = ok ? (target ? L("Supervision activated.") : L("Supervision deactivated.")) : L("Write failed. Check the log.")
                laramgr.shared.logmsg("[Supervision] set \(target) ok=\(ok)")
            }
        }
    }

    private func restoreBackup() {
        working = true
        DispatchQueue.global(qos: .userInitiated).async {
            let data = try? Data(contentsOf: backupURL)
            var ok = false
            if let data {
                ok = laramgr.shared.lara_overwritefile(target: plistPath, data: data).ok
            }
            DispatchQueue.main.async {
                working = false
                refresh()
                status = ok ? L("Plist backup restored.") : L("Restore failed.")
                laramgr.shared.logmsg("[Supervision] restore backup ok=\(ok)")
            }
        }
    }
}
