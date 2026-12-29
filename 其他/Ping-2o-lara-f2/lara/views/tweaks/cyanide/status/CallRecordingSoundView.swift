//
//  CallRecordingSoundView.swift
//  lara — System: silence the call-recording disclosure sounds.
//  Logic ported from Cyanide (AGPL-3.0); uses lara's SBX/VFS overwrite.
//

import SwiftUI

struct CallRecordingSoundView: View {
    @ObservedObject var mgr: laramgr
    @State private var status = ""
    @State private var silenced = false
    @State private var hasBackup = false
    @State private var working = false

    private let targetDir = "/var/mobile/Library/CallServices/Greetings/default"
    private let payloads: [(name: String, base: String, ext: String)] = [
        ("StartDisclosureWithTone.m4a", "StartDisclosureWithTone", "m4a"),
        ("StopDisclosure.caf", "StopDisclosure", "caf")
    ]

    private var fm: FileManager { FileManager.default }
    private var backupDir: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CallRecordingSoundBackups", isDirectory: true)
    }

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Status"), icon: "phone.badge.waveform")) {
                HStack {
                    Text(L("Disclosure sounds"))
                    Spacer()
                    Text(L(silenced ? "Silenced" : "Stock"))
                        .foregroundColor(silenced ? .orange : .secondary)
                        .monospaced()
                }
                HStack {
                    Text(L("Original backup"))
                    Spacer()
                    Text(L(hasBackup ? "Available" : "Missing"))
                        .foregroundColor(hasBackup ? .green : .secondary)
                }
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundColor(.secondary)
                }
            }

            Section(header: HeaderLabel(text: L("Actions"), icon: "wrench.and.screwdriver")) {
                Button {
                    disableSounds()
                } label: {
                    Label(L("Silence Disclosure Sounds"), systemImage: "speaker.slash.fill")
                }
                .disabled(working || !mgr.sbxready)
                Button(role: .destructive) {
                    restoreSounds()
                } label: {
                    Label(L("Restore Original Sounds"), systemImage: "arrow.counterclockwise")
                }
                .disabled(working || !mgr.sbxready)
            }

            Section(footer: Text(L("Backs up the stock sounds in Documents/CallRecordingSoundBackups before replacing them. Respring or restart call services for the change to take effect."))) {
                EmptyView()
            }

            CyanideStatusLogBox()
        }
        .navigationTitle("Call Recording Sound")
        .onAppear {
            cySyncVarRW(mgr)
            refresh()
        }
    }

    private func payloadURL(base: String, ext: String) -> URL? {
        Bundle.main.url(forResource: base, withExtension: ext)
            ?? Bundle.main.url(forResource: base, withExtension: ext, subdirectory: "cyanide_status")
            ?? Bundle.main.url(forResource: base, withExtension: ext, subdirectory: "classes/cyanide_status")
    }

    private func refresh() {
        guard mgr.sbxready else { return }
        var allSilenced = true
        var backupFound = false
        for p in payloads {
            let target = targetDir + "/" + p.name
            let backup = backupDir.appendingPathComponent(p.name + ".orig")
            if fm.fileExists(atPath: backup.path) { backupFound = true }
            guard let payload = payloadURL(base: p.base, ext: p.ext), let pData = try? Data(contentsOf: payload),
                  let cur = try? Data(contentsOf: URL(fileURLWithPath: target)), cur == pData else {
                allSilenced = false
                continue
            }
        }
        silenced = allSilenced
        hasBackup = backupFound
    }

    private func disableSounds() {
        working = true
        status = L("Silencing…")
        DispatchQueue.global(qos: .userInitiated).async {
            try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
            var okCount = 0
            for p in payloads {
                guard let payload = payloadURL(base: p.base, ext: p.ext), let pData = try? Data(contentsOf: payload) else {
                    continue
                }
                let target = targetDir + "/" + p.name
                let backup = backupDir.appendingPathComponent(p.name + ".orig")
                if !fm.fileExists(atPath: backup.path),
                   let current = try? Data(contentsOf: URL(fileURLWithPath: target)),
                   current != pData {
                    try? current.write(to: backup, options: .atomic)
                }
                let res = laramgr.shared.lara_overwritefile(target: target, data: pData)
                if res.ok { okCount += 1 }
            }
            DispatchQueue.main.async {
                working = false
                refresh()
                status = LF("Silenced %d of %d sound(s).", okCount, payloads.count)
                laramgr.shared.logmsg("[CallRecording] silence ok=\(okCount)/\(payloads.count)")
            }
        }
    }

    private func restoreSounds() {
        working = true
        status = L("Restoring…")
        DispatchQueue.global(qos: .userInitiated).async {
            var okCount = 0
            for p in payloads {
                let target = targetDir + "/" + p.name
                let backup = backupDir.appendingPathComponent(p.name + ".orig")
                guard let data = try? Data(contentsOf: backup) else { continue }
                let res = laramgr.shared.lara_overwritefile(target: target, data: data)
                if res.ok { okCount += 1 }
            }
            DispatchQueue.main.async {
                working = false
                refresh()
                status = okCount > 0 ? LF("Restored %d sound(s).", okCount) : L("No original backups found.")
                laramgr.shared.logmsg("[CallRecording] restore ok=\(okCount)")
            }
        }
    }
}
