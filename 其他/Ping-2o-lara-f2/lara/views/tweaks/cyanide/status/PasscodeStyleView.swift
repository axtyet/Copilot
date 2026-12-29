//
//  PasscodeStyleView.swift
//  lara — Theming: Lock Screen passcode keypad artwork (extended).
//  Adds per-digit photo picks, live preview, backup export/import and restore
//  on top of lara's existing Passcode Theme. Logic adapted from Cyanide's
//  passcode_theme (AGPL-3.0); uses lara's SBX/VFS overwrite primitives.
//

import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct PasscodeStyleView: View {
    @ObservedObject var mgr: laramgr
    @State private var selectedKeys: [String: Data] = [:]
    @State private var currentImages: [String: UIImage] = [:]
    @State private var showImagePicker: String?
    @State private var showStyleImporter = false
    @State private var showBackupImporter = false
    @State private var processing = false
    @State private var status = ""
    @State private var backupCount = 0
    @State private var backupDigits = 0

    private let telephonyOptions = (8...15).reversed().map { "TelephonyUI-\($0)" }
    private let digits = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"]
    private let layout: [String?] = ["1", "2", "3", "4", "5", "6", "7", "8", "9", nil, "0", nil]

    private var fm: FileManager { FileManager.default }
    private var docs: URL { fm.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    private var backupDir: URL { docs.appendingPathComponent("PasscodeStyleBackups", isDirectory: true) }
    private var mapURL: URL { backupDir.appendingPathComponent("map.plist") }
    private var exportDir: URL { docs.appendingPathComponent("PasscodeStyleBackupExport", isDirectory: true) }

    var body: some View {
        List {
            Section(header: HeaderLabel(text: L("Current Keypad"), icon: "lock")) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 5), spacing: 4) {
                    ForEach(digits, id: \.self) { d in
                        ZStack {
                            if let img = currentImages[d] {
                                Image(uiImage: img).resizable().scaledToFit().frame(height: 44)
                            } else {
                                Text(d).font(.title3).foregroundColor(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Color.gray.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }
                Button {
                    refreshKeypad()
                } label: {
                    Label(L("Refresh Preview"), systemImage: "arrow.clockwise")
                }
                .disabled(!mgr.sbxready)
            }

            Section(header: HeaderLabel(text: L("Style Digits"), icon: "circle.grid.3x3.fill")) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(Array(layout.enumerated()), id: \.offset) { _, key in
                        if let key {
                            Button {
                                showImagePicker = key
                            } label: {
                                ZStack {
                                    if let data = selectedKeys[key], let img = UIImage(data: data) {
                                        Image(uiImage: img).resizable().scaledToFill()
                                    } else {
                                        RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.2))
                                        Text(key).font(.title2).foregroundColor(.secondary)
                                    }
                                }
                                .aspectRatio(1, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        } else {
                            Color.clear.aspectRatio(1, contentMode: .fit)
                        }
                    }
                }
                Button {
                    showStyleImporter = true
                } label: {
                    Label(L("Import Style Folder"), systemImage: "folder")
                }
                Button(role: .destructive) {
                    selectedKeys.removeAll()
                    status = L("Cleared selected digits.")
                } label: {
                    Label(L("Clear All Keys"), systemImage: "xmark.circle")
                }
            }

            Section(header: HeaderLabel(text: L("Apply"), icon: "checkmark.circle")) {
                Button {
                    applyTheme()
                } label: {
                    Label(L("Apply Passcode Style"), systemImage: "paintbrush")
                }
                .disabled(!mgr.sbxready || selectedKeys.isEmpty || processing)
                Button(role: .destructive) {
                    restoreOriginals()
                } label: {
                    Label(L("Restore Original Digits"), systemImage: "arrow.counterclockwise")
                }
                .disabled(!mgr.sbxready || processing || backupCount == 0)
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundColor(.secondary)
                }
            }

            Section(header: HeaderLabel(text: L("Original Backups"), icon: "externaldrive")) {
                HStack {
                    Text(L("Backed up files"))
                    Spacer()
                    Text("\(backupCount) (\(LF("%d digits", backupDigits)))")
                        .foregroundColor(.secondary).monospaced()
                }
                Button {
                    exportBackups()
                } label: {
                    Label(L("Export Backups to Documents"), systemImage: "square.and.arrow.up")
                }
                .disabled(backupCount == 0)
                Button {
                    showBackupImporter = true
                } label: {
                    Label(L("Import Backup Folder"), systemImage: "square.and.arrow.down")
                }
                Button(role: .destructive) {
                    discardBackups()
                } label: {
                    Label(L("Discard Original Backups"), systemImage: "trash")
                }
                .disabled(backupCount == 0)
            }

            CyanideStatusLogBox()
        }
        .navigationTitle("Passcode Style")
        .onAppear {
            cySyncVarRW(mgr)
            refreshKeypad()
            refreshBackupCounts()
        }
        .sheet(item: $showImagePicker) { keyId in
            ImagePicker(imageData: $selectedKeys[keyId])
        }
        .fileImporter(isPresented: $showStyleImporter, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            handleStyleFolder(result)
        }
        .fileImporter(isPresented: $showBackupImporter, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            handleBackupFolder(result)
        }
    }

    // MARK: - Paths / matching

    private func telephonyBasePath() -> String? {
        for v in telephonyOptions {
            let p = "/var/mobile/Library/Caches/\(v)"
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue { return p }
        }
        return nil
    }

    private func digitForFilename(_ name: String) -> String? {
        let last = (name as NSString).lastPathComponent.lowercased()
        let stem = (last as NSString).deletingPathExtension
        if stem.count == 1, let c = stem.first, c >= "0" && c <= "9" { return String(c) }
        for d in digits {
            if last.contains("other-2-\(d)--dark") { return d }
        }
        for d in digits {
            for pattern in ["-\(d)-", "-\(d)@", "_\(d)_", "_\(d)@"] {
                if last.contains(pattern) { return d }
            }
        }
        return nil
    }

    private func targetsByDigit(base: String) -> [String: [String]] {
        var out: [String: [String]] = [:]
        guard let en = fm.enumerator(atPath: base) else { return out }
        for case let file as String in en {
            guard file.lowercased().hasSuffix(".png") else { continue }
            if let d = digitForFilename(file) {
                out[d, default: []].append(base + "/" + file)
            }
        }
        return out
    }

    // MARK: - Backup bookkeeping

    private func loadMap() -> [String: String] {
        guard let data = try? Data(contentsOf: mapURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: String] else {
            return [:]
        }
        return dict
    }

    private func saveMap(_ map: [String: String]) {
        try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        if let data = try? PropertyListSerialization.data(fromPropertyList: map, format: .binary, options: 0) {
            try? data.write(to: mapURL, options: .atomic)
        }
    }

    private func backupFile(for target: String) -> String {
        target.replacingOccurrences(of: "/", with: "_") + ".orig"
    }

    private func backupIfNeeded(target: String, map: inout [String: String]) -> Bool {
        try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let file = backupFile(for: target)
        let url = backupDir.appendingPathComponent(file)
        map[file] = target
        if fm.fileExists(atPath: url.path) { return true }
        guard fm.fileExists(atPath: target) else { return true }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: target)) else { return false }
        do { try data.write(to: url, options: .atomic) } catch { return false }
        return true
    }

    private func refreshBackupCounts() {
        let map = loadMap()
        let files = (try? fm.contentsOfDirectory(atPath: backupDir.path))?.filter { $0.hasSuffix(".orig") } ?? []
        backupCount = files.count
        var ds = Set<String>()
        for (_, target) in map {
            if let d = digitForFilename(target) { ds.insert(d) }
        }
        backupDigits = ds.count
    }

    private func refreshKeypad() {
        guard mgr.sbxready, let base = telephonyBasePath() else {
            currentImages = [:]
            return
        }
        let targets = targetsByDigit(base: base)
        var imgs: [String: UIImage] = [:]
        for d in digits {
            if let p = targets[d]?.first, let data = try? Data(contentsOf: URL(fileURLWithPath: p)), let img = UIImage(data: data) {
                imgs[d] = img
            }
        }
        currentImages = imgs
    }

    // MARK: - Actions

    private func handleStyleFolder(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var found = 0
            if let en = fm.enumerator(at: url, includingPropertiesForKeys: nil) {
                for case let file as URL in en {
                    let ext = file.pathExtension.lowercased()
                    guard ["png", "jpg", "jpeg"].contains(ext) else { continue }
                    if let d = digitForFilename(file.lastPathComponent), let data = try? Data(contentsOf: file) {
                        selectedKeys[d] = data
                        found += 1
                    }
                }
            }
            status = LF("Imported %d key(s).", found)
            mgr.logmsg("[PasscodeStyle] imported \(found) key(s)")
        case .failure(let error):
            status = error.localizedDescription
        }
    }

    private func applyTheme() {
        guard mgr.sbxready else { status = L("SBX is not ready."); return }
        processing = true
        status = L("Applying…")
        let keys = selectedKeys
        DispatchQueue.global(qos: .userInitiated).async {
            guard let base = telephonyBasePath() else {
                DispatchQueue.main.async { processing = false; status = L("TelephonyUI cache not found.") }
                return
            }
            let targets = targetsByDigit(base: base)
            var map = loadMap()
            var applied = 0, failed = 0
            for (digit, data) in keys {
                guard let paths = targets[digit], !paths.isEmpty else { failed += 1; continue }
                for path in paths {
                    guard backupIfNeeded(target: path, map: &map) else { failed += 1; continue }
                    let original = try? Data(contentsOf: URL(fileURLWithPath: path))
                    let res = laramgr.shared.lara_overwritefile(target: path, data: data)
                    var ok = res.ok
                    if ok, let check = try? Data(contentsOf: URL(fileURLWithPath: path)) {
                        ok = check == data
                    }
                    if !ok, let original {
                        _ = laramgr.shared.lara_overwritefile(target: path, data: original)
                        failed += 1
                    } else if ok {
                        applied += 1
                    } else {
                        failed += 1
                    }
                }
            }
            saveMap(map)
            DispatchQueue.main.async {
                processing = false
                refreshKeypad()
                refreshBackupCounts()
                status = LF("Applied %d file(s), failed %d.", applied, failed)
                laramgr.shared.logmsg("[PasscodeStyle] applied=\(applied) failed=\(failed)")
            }
        }
    }

    private func restoreOriginals() {
        guard mgr.sbxready else { status = L("SBX is not ready."); return }
        processing = true
        status = L("Restoring…")
        DispatchQueue.global(qos: .userInitiated).async {
            let map = loadMap()
            var restored = 0, failed = 0
            for (file, target) in map {
                let url = backupDir.appendingPathComponent(file)
                guard let data = try? Data(contentsOf: url) else { failed += 1; continue }
                let res = laramgr.shared.lara_overwritefile(target: target, data: data)
                if res.ok { restored += 1 } else { failed += 1 }
            }
            DispatchQueue.main.async {
                processing = false
                refreshKeypad()
                status = LF("Restored %d file(s), failed %d.", restored, failed)
                laramgr.shared.logmsg("[PasscodeStyle] restore restored=\(restored) failed=\(failed)")
            }
        }
    }

    private func exportBackups() {
        do {
            if fm.fileExists(atPath: exportDir.path) { try fm.removeItem(at: exportDir) }
            try fm.copyItem(at: backupDir, to: exportDir)
            status = LF("Exported to Documents/%@", exportDir.lastPathComponent)
        } catch {
            status = error.localizedDescription
        }
    }

    private func handleBackupFolder(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
            var map = loadMap()
            if let data = try? Data(contentsOf: url.appendingPathComponent("map.plist")),
               let imported = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: String] {
                for (k, v) in imported { if map[k] == nil { map[k] = v } }
            }
            var added = 0
            if let files = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                for f in files where f.pathExtension.lowercased() == "orig" {
                    let dest = backupDir.appendingPathComponent(f.lastPathComponent)
                    if !fm.fileExists(atPath: dest.path) {
                        if (try? fm.copyItem(at: f, to: dest)) != nil { added += 1 }
                    }
                }
            }
            saveMap(map)
            refreshBackupCounts()
            status = LF("Imported %d backup file(s).", added)
            mgr.logmsg("[PasscodeStyle] imported backups=\(added)")
        case .failure(let error):
            status = error.localizedDescription
        }
    }

    private func discardBackups() {
        try? fm.removeItem(at: backupDir)
        backupCount = 0
        backupDigits = 0
        UserDefaults.standard.set(true, forKey: "PasscodeStyleOriginalsDiscarded")
        status = L("Backups discarded. A future Apply will treat the current art as the original.")
        mgr.logmsg("[PasscodeStyle] discarded original backups")
    }
}
