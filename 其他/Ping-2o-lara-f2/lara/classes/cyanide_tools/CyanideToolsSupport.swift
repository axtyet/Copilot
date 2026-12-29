//
//  CyanideToolsSupport.swift
//  lara
//
//  Shared helpers for the tools ported from Cyanide (AGPL-3.0).
//  See PORT_NOTES.md at the repository root for attribution and integration.
//

import Foundation
import UIKit

func cyLog(_ message: String) {
    laramgr.shared.logmsg("(tools) \(message)")
}

func cyFormatBytes(_ bytes: UInt64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    return formatter.string(fromByteCount: Int64(clamping: bytes))
}

struct CyanideAppInfo: Identifiable, Hashable {
    let id: String
    let name: String
    let bundleID: String
    let bundlePath: String
    let dataPath: String?
    let executable: String
    let icon: UIImage?

    static func == (lhs: CyanideAppInfo, rhs: CyanideAppInfo) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

enum CyanideAppScanner {
    private static let bundleRoots = [
        "/private/var/containers/Bundle/Application",
        "/var/containers/Bundle/Application"
    ]
    private static let dataRoot = "/private/var/mobile/Containers/Data/Application"

    static func containerIdentifier(at path: String) -> String? {
        let metadata = path + "/.com.apple.mobile_container_manager.metadata.plist"
        guard let dict = NSDictionary(contentsOfFile: metadata) else { return nil }
        return dict["MCMMetadataIdentifier"] as? String
    }

    static func dataContainersByBundleID() -> [String: String] {
        var out: [String: String] = [:]
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dataRoot) else { return out }
        for uuid in entries {
            let path = dataRoot + "/" + uuid
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }
            if let bid = containerIdentifier(at: path) {
                out[bid] = path
            }
        }
        return out
    }

    static func icon(in appPath: String, info: [String: Any]) -> UIImage? {
        var names: [String] = []
        if let icons = info["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any] {
            if let files = primary["CFBundleIconFiles"] as? [String] {
                names.append(contentsOf: files)
            }
            if let name = primary["CFBundleIconName"] as? String {
                names.append(name)
            }
        }
        if let files = info["CFBundleIconFiles"] as? [String] {
            names.append(contentsOf: files)
        }
        if let file = info["CFBundleIconFile"] as? String {
            names.append(file)
        }
        for name in names.reversed() {
            let base = appPath + "/" + name
            for candidate in [base, base + "@2x.png", base + ".png", base + "@3x.png"] {
                if let img = UIImage(contentsOfFile: candidate) { return img }
            }
        }
        return nil
    }

    static func scanInstalledApps(includeIcons: Bool = true) -> [CyanideAppInfo] {
        let fm = FileManager.default
        var dataMap = dataContainersByBundleID()
        var apps: [String: CyanideAppInfo] = [:]
        var seenPaths = Set<String>()

        for root in bundleRoots {
            guard let containers = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for uuid in containers {
                let container = root + "/" + uuid
                guard let items = try? fm.contentsOfDirectory(atPath: container) else { continue }
                for item in items where item.hasSuffix(".app") {
                    let appPath = container + "/" + item
                    let canonical = appPath.hasPrefix("/private/") ? String(appPath.dropFirst(8)) : appPath
                    if seenPaths.contains(canonical) { continue }
                    seenPaths.insert(canonical)
                    guard let info = NSDictionary(contentsOfFile: appPath + "/Info.plist") as? [String: Any] else { continue }
                    guard let bid = info["CFBundleIdentifier"] as? String, !bid.isEmpty else { continue }
                    let name = (info["CFBundleDisplayName"] as? String)
                        ?? (info["CFBundleName"] as? String)
                        ?? (item as NSString).deletingPathExtension
                    let executable = info["CFBundleExecutable"] as? String ?? ""
                    if dataMap[bid] == nil {
                        if let data = dataContainersByBundleID()[bid] { dataMap[bid] = data }
                    }
                    let icon = includeIcons ? icon(in: appPath, info: info) : nil
                    let app = CyanideAppInfo(
                        id: bid + "|" + canonical,
                        name: name,
                        bundleID: bid,
                        bundlePath: appPath,
                        dataPath: dataMap[bid],
                        executable: executable,
                        icon: icon
                    )
                    if apps[bid] == nil { apps[bid] = app }
                }
            }
        }
        return apps.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func profileAllowsDebugging(appPath: String) -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: appPath + "/embedded.mobileprovision")) else { return false }
        let open = Data("<?xml".utf8)
        let close = Data("</plist>".utf8)
        guard let start = data.range(of: open) else { return false }
        guard let end = data.range(of: close, in: start.lowerBound..<data.endIndex) else { return false }
        let xml = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: xml, options: [], format: nil) as? [String: Any] else { return false }
        guard let entitlements = plist["Entitlements"] as? [String: Any] else { return false }
        if let value = entitlements["get-task-allow"] as? Bool { return value }
        if let value = entitlements["get-task-allow"] as? NSNumber { return value.boolValue }
        return false
    }

    static func runningProcessNames() -> Set<String>? {
        guard laramgr.shared.dsready else { return nil }
        var count: Int32 = 0
        guard let list = proclist(nil, &count), count > 0 else { return nil }
        defer { free_proclist(list) }
        var names = Set<String>()
        for i in 0..<Int(count) {
            let entry = list[i]
            let name = withUnsafePointer(to: entry.name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: 32) { String(cString: $0) }
            }
            if !name.isEmpty { names.insert(name) }
        }
        return names
    }

    static func directorySize(_ path: String, maxEntries: Int = 200000, maxSeconds: TimeInterval = 8.0) -> (bytes: UInt64, files: Int, complete: Bool) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return (0, 0, true) }
        let deadline = Date().addingTimeInterval(maxSeconds)
        var bytes: UInt64 = 0
        var files = 0
        var visited = 0
        var complete = true

        if !isDir.boolValue {
            if let attrs = try? fm.attributesOfItem(atPath: path),
               let size = attrs[.size] as? NSNumber {
                return (size.uint64Value, 1, true)
            }
            return (0, 0, true)
        }

        guard let enumerator = fm.enumerator(atPath: path) else { return (0, 0, false) }
        while let rel = enumerator.nextObject() as? String {
            visited += 1
            if visited > maxEntries || Date() > deadline {
                complete = false
                break
            }
            let full = path + "/" + rel
            var st = stat()
            if lstat(full, &st) != 0 { continue }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFLNK {
                enumerator.skipDescendants()
                continue
            }
            if mode == S_IFREG {
                bytes += UInt64(max(0, st.st_size))
                files += 1
            }
        }
        return (bytes, files, complete)
    }

    static func canonicalPath(_ path: String) -> String {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return resolved.isEmpty ? path : resolved
    }

    static func plistWriteBackup(path: String, data: Data) -> String? {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let dir = docs.appendingPathComponent("cyanide_backups", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970)
        let name = (path as NSString).lastPathComponent
        let backup = dir.appendingPathComponent("\(name).\(stamp).bak")
        do {
            try data.write(to: backup, options: .atomic)
            return backup.path
        } catch {
            return nil
        }
    }
}
