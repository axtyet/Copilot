//
//  CylinderCatalog.swift
//  lara-f2 — Cylinder port (MIT, ryannair05/Cylinder-Reborn)
//
//  Bundled Lua effect catalog (62 scripts from Cylinder-Reborn, plus their
//  include/ helpers), user script directories, and script validation.
//

import Foundation
import Combine

struct CylinderEffect: Identifiable, Hashable {
    let id: String
    let name: String
    let folder: String
    let path: String
    let isBundled: Bool
}

final class CylinderCatalogModel: ObservableObject {
    @Published var effects: [CylinderEffect] = []
    @Published var broken: [String: String] = [:]
    @Published var status: String = ""
    @Published var loading = false
    @Published var validating = false

    private static let bundledResource = "CylinderBundledScripts"

    static var applicationSupportRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Cylinder", isDirectory: true)
    }

    static var bundledRoot: URL {
        applicationSupportRoot.appendingPathComponent("bundled", isDirectory: true)
    }

    static var documentsUserRoot: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Cylinder", isDirectory: true)
    }

    static let systemCylinderRoot = "/Library/Cylinder"

    static func materializeBundledScripts() -> (ok: Bool, count: Int, message: String) {
        guard let url = Bundle.main.url(forResource: bundledResource, withExtension: "json")
            ?? Bundle.main.url(forResource: bundledResource, withExtension: "json", subdirectory: "cylinder")
            ?? Bundle.main.url(forResource: bundledResource, withExtension: "json", subdirectory: "classes/cylinder") else {
            return (false, 0, "Bundled script catalog resource is missing from the app bundle.")
        }
        guard let data = try? Data(contentsOf: url),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] else {
            return (false, 0, "Bundled script catalog could not be parsed.")
        }

        let fm = FileManager.default
        let root = bundledRoot
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            return (false, 0, "Could not create \(root.path): \(error.localizedDescription)")
        }

        var written = 0
        for row in rows {
            guard let relative = row["relative"], let source = row["source"], !relative.isEmpty else { continue }
            let dest = root.appendingPathComponent(relative)
            let parent = dest.deletingLastPathComponent()
            try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
            let old = (try? String(contentsOf: dest, encoding: .utf8)) ?? nil
            if old != source {
                do {
                    try source.write(to: dest, atomically: true, encoding: .utf8)
                    written += 1
                } catch {
                    return (false, written, "Could not write \(relative): \(error.localizedDescription)")
                }
            }
        }
        return (true, written, "\(rows.count) bundled script files ready (\(written) written).")
    }

    static func scanEffects(root: URL, bundled: Bool) -> [CylinderEffect] {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        var out: [CylinderEffect] = []
        for dir in children {
            guard let isDir = try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory, isDir else { continue }
            let folder = dir.lastPathComponent
            if folder == "include" || folder.hasPrefix(".") { continue }
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for file in files where file.pathExtension.lowercased() == "lua" {
                let name = file.deletingPathExtension().lastPathComponent
                if name.isEmpty { continue }
                out.append(CylinderEffect(id: "\(folder)/\(name)", name: name, folder: folder,
                                          path: file.path, isBundled: bundled))
            }
        }
        return out
    }

    static func loadAllEffects() -> (effects: [CylinderEffect], message: String) {
        let bundled = materializeBundledScripts()
        var seen = Set<String>()
        var result: [CylinderEffect] = []

        func append(_ list: [CylinderEffect]) {
            for effect in list where !seen.contains(effect.id) {
                seen.insert(effect.id)
                result.append(effect)
            }
        }

        append(scanEffects(root: bundledRoot, bundled: true))
        append(scanEffects(root: documentsUserRoot, bundled: false))
        let systemRoot = URL(fileURLWithPath: systemCylinderRoot, isDirectory: true)
        if FileManager.default.isReadableFile(atPath: systemRoot.path) {
            append(scanEffects(root: systemRoot, bundled: false))
        }
        result.sort {
            let cmp = $0.name.localizedCaseInsensitiveCompare($1.name)
            if cmp == .orderedSame { return $0.folder < $1.folder }
            return cmp == .orderedAscending
        }
        return (result, bundled.message)
    }

    func reload() {
        loading = true
        status = "Loading Lua effects…"
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = Self.loadAllEffects()
            DispatchQueue.main.async {
                self.effects = loaded.effects
                self.loading = false
                self.status = "\(loaded.effects.count) effects available. \(loaded.message)"
            }
        }
    }

    /// Copies user scripts from /Library/Cylinder through lara's VFS reader
    /// into Documents/Cylinder so the in-app Lua engine can load them.
    func importFromVFS(mgr: laramgr, completion: @escaping (String) -> Void) {
        guard mgr.vfsready else {
            completion("VFS is not ready. Initialize VFS on the Applying tab first.")
            return
        }
        status = "Importing scripts from /Library/Cylinder…"
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let destRoot = Self.documentsUserRoot
            var copied = 0
            var skipped = 0
            func copyDir(_ folder: String) {
                let srcDir = "\(Self.systemCylinderRoot)/\(folder)"
                guard let entries = mgr.vfslistdir(path: srcDir) else { return }
                for (name, isDir) in entries {
                    if name.hasPrefix(".") { continue }
                    if isDir {
                        if name == "include" { copyDir("\(folder)/\(name)") }
                        continue
                    }
                    guard name.lowercased().hasSuffix(".lua") else { continue }
                    let srcPath = "\(srcDir)/\(name)"
                    guard let data = mgr.vfsread(path: srcPath, maxSize: 2 * 1024 * 1024), !data.isEmpty else {
                        skipped += 1
                        continue
                    }
                    let destDir = destRoot.appendingPathComponent(folder, isDirectory: true)
                    let dest = destDir.appendingPathComponent(name)
                    do {
                        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
                        try data.write(to: dest, options: .atomic)
                        copied += 1
                    } catch {
                        skipped += 1
                    }
                }
            }
            if let dirs = mgr.vfslistdir(path: Self.systemCylinderRoot) {
                for (folder, isDir) in dirs where isDir && !folder.hasPrefix(".") && folder != "include" {
                    copyDir(folder)
                }
            }
            let loaded = Self.loadAllEffects()
            DispatchQueue.main.async {
                self.effects = loaded.effects
                let msg = copied > 0 ? "Imported \(copied) user script(s) from /Library/Cylinder (skipped \(skipped))."
                                     : "No user scripts imported from /Library/Cylinder (skipped \(skipped))."
                self.status = msg
                completion(msg)
            }
        }
    }

    func validate(_ effect: CylinderEffect, completion: ((String?) -> Void)? = nil) {
        let path = effect.path
        let id = effect.id
        DispatchQueue.global(qos: .userInitiated).async {
            let err = CylinderLuaValidator.validate(path: path)
            DispatchQueue.main.async {
                if let err {
                    self.broken[id] = err
                } else {
                    self.broken.removeValue(forKey: id)
                }
                completion?(err)
            }
        }
    }

    func validateAll() {
        guard !validating, !effects.isEmpty else { return }
        validating = true
        let snapshot = effects
        status = "Validating \(snapshot.count) Lua scripts…"
        DispatchQueue.global(qos: .userInitiated).async {
            var errors: [String: String] = [:]
            for effect in snapshot {
                if let err = CylinderLuaValidator.validate(path: effect.path) {
                    errors[effect.id] = err
                }
            }
            DispatchQueue.main.async {
                self.broken = errors
                self.validating = false
                self.status = errors.isEmpty ? "All \(snapshot.count) scripts loaded and ran one frame."
                                             : "\(errors.count) script(s) failed validation."
            }
        }
    }

    static func source(for effect: CylinderEffect) -> String {
        (try? String(contentsOfFile: effect.path, encoding: .utf8)) ?? ""
    }
}
