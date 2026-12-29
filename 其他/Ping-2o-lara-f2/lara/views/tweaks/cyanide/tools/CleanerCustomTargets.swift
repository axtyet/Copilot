//
//  CleanerCustomTargets.swift
//  lara
//
//  User-defined cleaner targets, stored per bundle ID + relative container
//  path (ported from Cyanide CleanerCustomTargets.m, AGPL-3.0).
//

import Foundation

struct CleanerCustomTarget: Identifiable, Hashable, Codable {
    var bundleID: String
    var relativePath: String
    var isFile: Bool
    var appName: String
    var autoSelect: Bool

    var id: String { bundleID + "#" + relativePath }
}

enum CleanerCustomTargetsStore {
    static let key = "CleanerCustomTargets"

    static func validRelativePath(_ relative: String) -> Bool {
        guard !relative.isEmpty, !relative.hasPrefix("/") else { return false }
        let parts = relative.components(separatedBy: "/")
        guard parts.count >= 2 else { return false }
        for part in parts {
            if part.isEmpty || part == "." || part == ".." || part.contains("\0") { return false }
        }
        guard ["Library", "Documents", "tmp"].contains(parts[0]) else { return false }
        if parts[0] == "Library" {
            let blocked = ["Preferences", "SyncedPreferences", "Cookies", "Saved Application State"]
            if blocked.contains(parts[1]) { return false }
        }
        return true
    }

    static func load() -> [CleanerCustomTarget] {
        guard let raw = UserDefaults.standard.array(forKey: key) as? [[String: Any]] else { return [] }
        var out: [CleanerCustomTarget] = []
        for entry in raw {
            guard let bundle = entry["bundle"] as? String, !bundle.isEmpty,
                  let path = entry["path"] as? String, validRelativePath(path) else { continue }
            let isFile = (entry["file"] as? Bool) ?? false
            let app = (entry["app"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? bundle
            let auto = (entry["auto"] as? Bool) ?? false
            out.append(CleanerCustomTarget(bundleID: bundle, relativePath: path, isFile: isFile,
                                           appName: app, autoSelect: auto))
        }
        return out
    }

    static func save(_ targets: [CleanerCustomTarget]) {
        let plain: [[String: Any]] = targets.map { t in
            ["bundle": t.bundleID, "path": t.relativePath, "file": t.isFile,
             "app": t.appName, "auto": t.autoSelect]
        }
        UserDefaults.standard.set(plain, forKey: key)
    }

    static func contains(bundleID: String, relative: String) -> Bool {
        load().contains { $0.bundleID == bundleID && $0.relativePath == relative }
    }

    @discardableResult
    static func add(bundleID: String, appName: String, relative: String, isFile: Bool, autoSelect: Bool) -> String? {
        guard !bundleID.isEmpty, validRelativePath(relative) else {
            return "Only folders and files inside an app's Library, Documents or tmp can be added — not those folders themselves and not the app's settings."
        }
        if contains(bundleID: bundleID, relative: relative) { return nil }
        var targets = load()
        targets.append(CleanerCustomTarget(bundleID: bundleID, relativePath: relative, isFile: isFile,
                                           appName: appName.isEmpty ? bundleID : appName, autoSelect: autoSelect))
        save(targets)
        return nil
    }

    static func remove(bundleID: String, relative: String) {
        save(load().filter { !($0.bundleID == bundleID && $0.relativePath == relative) })
    }

    static func setAutoSelect(bundleID: String, relative: String, autoSelect: Bool) {
        var targets = load()
        for i in targets.indices where targets[i].bundleID == bundleID && targets[i].relativePath == relative {
            targets[i].autoSelect = autoSelect
        }
        save(targets)
    }
}
