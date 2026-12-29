//
//  HideHomeBarView.swift
//  lara-f2 — Cyanide Home/SpringBoard port (AGPL-3.0, kolbicz/Cyanide)
//
//  Hide Home Bar: zeroes MaterialKit's Assets.car page, matching Cyanide's
//  hide_home_bar (ported onto lara's mgr.vfs primitives). A local backup is
//  kept in Documents so the file can be restored without rebooting.
//

import SwiftUI

struct HideHomeBarView: View {
    @ObservedObject var mgr: laramgr
    @State private var running = false
    @State private var status = ""
    @State private var hasBackup = false

    private let assetsPath = "/System/Library/PrivateFrameworks/MaterialKit.framework/Assets.car"

    private var backupURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CH_MaterialKit_Assets.car.backup")
    }

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "Hide Home Bar", icon: "iphone"),
                    footer: Text("Zeroes MaterialKit.framework/Assets.car so the home indicator is not drawn. Respring to refresh SpringBoard assets. A backup is stored in Documents before the first apply.")) {
                CyanideHomeRunButton(title: "Hide Home Bar", systemImage: "eye.slash",
                                     disabled: !mgr.vfsready, running: running) {
                    apply()
                }
                CyanideHomeRunButton(title: "Restore Assets.car", systemImage: "arrow.uturn.backward",
                                     disabled: !(mgr.vfsready || mgr.sbxready) || !hasBackup, running: running) {
                    restore()
                }
                HStack {
                    Text(L("Backup"))
                    Spacer()
                    Text(L(hasBackup ? "Available" : "Not created"))
                        .foregroundColor(hasBackup ? .green : .secondary)
                        .monospaced()
                }
                if !mgr.vfsready {
                    Text(L("VFS must be initialized (vfsready) to zero the file page."))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }

            CyanideHomeStatusBanner(text: status)
        }
        .navigationTitle("Hide Home Bar")
        .onAppear {
            hasBackup = FileManager.default.fileExists(atPath: backupURL.path)
        }
    }

    private func apply() {
        guard mgr.vfsready else {
            status = L("VFS is not ready.")
            return
        }
        running = true
        status = L("Backing up and zeroing MaterialKit Assets.car…")
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var backupOK = fm.fileExists(atPath: backupURL.path)
            if !backupOK {
                if let data = mgr.vfsread(path: assetsPath, maxSize: 32 * 1024 * 1024), !data.isEmpty {
                    backupOK = (try? data.write(to: backupURL)) != nil
                }
            }
            let ok = mgr.vfszeropage(at: assetsPath, dumb: true)
            DispatchQueue.main.async {
                running = false
                hasBackup = backupOK
                mgr.logmsg("(ch) Hide Home Bar -> \(ok ? "zeroed" : "failed") backup=\(backupOK)")
                status = ok ? L("Assets.car zeroed. Respring to see the hidden home bar.")
                            : L("Failed to zero MaterialKit Assets.car. Check the log.")
            }
        }
    }

    private func restore() {
        guard FileManager.default.fileExists(atPath: backupURL.path) else {
            status = L("No backup found.")
            return
        }
        running = true
        status = L("Restoring MaterialKit Assets.car from backup…")
        DispatchQueue.global(qos: .userInitiated).async {
            let ok: Bool
            do {
                let data = try Data(contentsOf: backupURL)
                let result = mgr.lara_overwritefile(target: assetsPath, data: data)
                ok = result.ok
                if !ok { mgr.logmsg("(ch) Hide Home Bar restore: \(result.message)") }
            } catch {
                mgr.logmsg("(ch) Hide Home Bar restore: \(error.localizedDescription)")
                ok = false
            }
            DispatchQueue.main.async {
                running = false
                mgr.logmsg("(ch) Restore Home Bar Assets.car -> \(ok ? "ok" : "failed")")
                status = ok ? L("Assets.car restored. Respring to reload the stock home bar.")
                            : L("Restore failed. Check the log.")
            }
        }
    }
}
