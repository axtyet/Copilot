//
//  CacheCleanerLogic.swift
//  lara
//
//  Scan/clean logic for the Cache Cleaner (ported from Cyanide
//  CleanerViewController.m, adapted to lara's Swift + sandbox escape).
//

import Foundation

enum CleanerItemKind {
    case appCaches
    case customTarget
    case crashLogs
}

struct CleanerItem: Identifiable, Hashable {
    let id: String
    let kind: CleanerItemKind
    let containerPath: String?
    let bundleID: String
    let appName: String
    let executable: String
    let cacheBytes: UInt64
    let tempBytes: UInt64
    let fileCount: Int
    let active: Bool
    let systemApp: Bool
    let incomplete: Bool
    var selected: Bool
    let customRelative: String?
    let customIsFile: Bool
    let customAutoSelect: Bool
    let logRoots: [String]

    var totalBytes: UInt64 { cacheBytes + tempBytes }
    var canSelect: Bool { !active && !incomplete && !systemApp }
}

struct CleanerScanResult {
    var apps: [CleanerItem] = []
    var custom: [CleanerItem] = []
    var crashLogs: CleanerItem?
}

enum CacheCleanerLogic {
    static let appDataPrefix = "/private/var/mobile/Containers/Data/Application/"
    static let largeCacheThreshold: UInt64 = 50 * 1024 * 1024
    static let crashLogRoots = [
        "/private/var/mobile/Library/Logs/CrashReporter",
        "/private/var/logs/CrashReporter",
        "/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.osanalytics/Library/Logs/CrashReporter"
    ]

    static func canonical(_ path: String) -> String {
        CyanideAppScanner.canonicalPath(path)
    }

    static func validContainerPath(_ path: String) -> String? {
        let canon = canonical(path)
        guard canon.hasPrefix(appDataPrefix) else { return nil }
        let rel = String(canon.dropFirst(appDataPrefix.count))
        let parts = rel.split(separator: "/")
        guard parts.count == 1, UUID(uuidString: String(parts[0])) != nil else { return nil }
        return canon
    }

    static func validDisposableRoot(_ path: String) -> String? {
        let canon = canonical(path)
        guard canon.hasPrefix(appDataPrefix) else { return nil }
        let rel = String(canon.dropFirst(appDataPrefix.count))
        let parts = rel.split(separator: "/")
        guard parts.count >= 2, UUID(uuidString: String(parts[0])) != nil else { return nil }
        if parts.count == 2 && parts[1] == "tmp" { return canon }
        if parts.count == 3 && parts[1] == "Library" && parts[2] == "Caches" { return canon }
        return nil
    }

    static func scan(customTargets: [CleanerCustomTarget]) -> CleanerScanResult {
        let fm = FileManager.default
        var result = CleanerScanResult()
        let apps = CyanideAppScanner.scanInstalledApps(includeIcons: false)
        var appByBundle: [String: CyanideAppInfo] = [:]
        for app in apps { appByBundle[app.bundleID] = app }
        let containers = CyanideAppScanner.dataContainersByBundleID()
        let activeNames = CyanideAppScanner.runningProcessNames()

        let dataRoot = String(appDataPrefix.dropLast())
        let uuids = (try? fm.contentsOfDirectory(atPath: dataRoot)) ?? []
        for uuid in uuids {
            let container = dataRoot + "/" + uuid
            guard let canonContainer = validContainerPath(container) else { continue }
            guard let bundleID = CyanideAppScanner.containerIdentifier(at: canonContainer) else { continue }
            let info = appByBundle[bundleID]
            let name = info?.name ?? bundleID
            let executable = info?.executable ?? ""
            let active = activeNames.map { names in
                if !executable.isEmpty && names.contains(executable) { return true }
                return names.contains(name)
            } ?? false
            let systemApp = bundleID.hasPrefix("com.apple.")

            let caches = canonContainer + "/Library/Caches"
            let tmp = canonContainer + "/tmp"
            let cacheSize = CyanideAppScanner.directorySize(caches)
            let tmpSize = CyanideAppScanner.directorySize(tmp)
            let total = cacheSize.bytes + tmpSize.bytes
            let incomplete = !cacheSize.complete || !tmpSize.complete
            if total == 0 && !incomplete { continue }
            let selectable = activeNames != nil && !active && !systemApp && !incomplete
            let item = CleanerItem(
                id: "app#" + canonContainer,
                kind: .appCaches,
                containerPath: canonContainer,
                bundleID: bundleID,
                appName: name,
                executable: executable,
                cacheBytes: cacheSize.bytes,
                tempBytes: tmpSize.bytes,
                fileCount: cacheSize.files + tmpSize.files,
                active: active,
                systemApp: systemApp,
                incomplete: incomplete,
                selected: selectable && total > 0,
                customRelative: nil,
                customIsFile: false,
                customAutoSelect: false,
                logRoots: []
            )
            result.apps.append(item)
        }

        for target in customTargets {
            guard let container = containers[target.bundleID] else { continue }
            guard let canonContainer = validContainerPath(container) else { continue }
            let info = appByBundle[target.bundleID]
            let name = info?.name ?? target.appName
            let executable = info?.executable ?? ""
            let active = activeNames.map { names in
                if !executable.isEmpty && names.contains(executable) { return true }
                return names.contains(name)
            } ?? false
            let targetPath = canonContainer + "/" + target.relativePath
            let size = CyanideAppScanner.directorySize(targetPath)
            if size.bytes == 0 && size.files == 0 { continue }
            let incomplete = !size.complete
            let selectable = activeNames != nil && !active && !incomplete
            let item = CleanerItem(
                id: "custom#" + target.bundleID + "#" + target.relativePath,
                kind: .customTarget,
                containerPath: canonContainer,
                bundleID: target.bundleID,
                appName: name,
                executable: executable,
                cacheBytes: size.bytes,
                tempBytes: 0,
                fileCount: size.files,
                active: active,
                systemApp: target.bundleID.hasPrefix("com.apple."),
                incomplete: incomplete,
                selected: target.autoSelect && selectable && size.bytes > 0,
                customRelative: target.relativePath,
                customIsFile: target.isFile,
                customAutoSelect: target.autoSelect,
                logRoots: []
            )
            result.custom.append(item)
        }

        var logBytes: UInt64 = 0
        var logFiles = 0
        var logRoots: [String] = []
        var logsComplete = true
        for root in crashLogRoots {
            let canonRoot = canonical(root)
            guard canonRoot == root else { continue }
            let size = CyanideAppScanner.directorySize(root)
            if size.bytes > 0 {
                logBytes += size.bytes
                logFiles += size.files
                logRoots.append(root)
            }
            if !size.complete { logsComplete = false }
        }
        if logBytes > 0 {
            result.crashLogs = CleanerItem(
                id: "crashlogs",
                kind: .crashLogs,
                containerPath: nil,
                bundleID: "",
                appName: "Crash Logs",
                executable: "",
                cacheBytes: logBytes,
                tempBytes: 0,
                fileCount: logFiles,
                active: false,
                systemApp: false,
                incomplete: !logsComplete,
                selected: false,
                customRelative: nil,
                customIsFile: false,
                customAutoSelect: false,
                logRoots: logRoots
            )
        }

        result.apps.sort { $0.totalBytes > $1.totalBytes }
        result.custom.sort { $0.totalBytes > $1.totalBytes }
        return result
    }

    private static func clearDirectory(_ dir: String, errors: inout [String]) -> UInt64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else { return 0 }
        guard let children = try? fm.contentsOfDirectory(atPath: dir) else { return 0 }
        var freed: UInt64 = 0
        for child in children {
            let full = dir + "/" + child
            let size = CyanideAppScanner.directorySize(full, maxEntries: 50000, maxSeconds: 3.0).bytes
            do {
                try fm.removeItem(atPath: full)
                freed += size
            } catch {
                errors.append("\(full): \(error.localizedDescription)")
            }
        }
        return freed
    }

    static func clean(_ item: CleanerItem) -> (freed: UInt64, errors: [String]) {
        var errors: [String] = []
        var freed: UInt64 = 0
        let fm = FileManager.default
        switch item.kind {
        case .appCaches:
            guard let container = item.containerPath, let canon = validContainerPath(container) else {
                return (0, ["invalid app container path"])
            }
            for root in [canon + "/Library/Caches", canon + "/tmp"] {
                guard let valid = validDisposableRoot(root) else {
                    errors.append("refused non-disposable root: \(root)")
                    continue
                }
                freed += clearDirectory(valid, errors: &errors)
            }
        case .customTarget:
            guard let container = item.containerPath, let canon = validContainerPath(container),
                  let relative = item.customRelative, CleanerCustomTargetsStore.validRelativePath(relative) else {
                return (0, ["invalid custom target path"])
            }
            let target = canon + "/" + relative
            if item.customIsFile {
                let size = CyanideAppScanner.directorySize(target).bytes
                do {
                    if fm.fileExists(atPath: target) { try fm.removeItem(atPath: target) }
                    freed += size
                } catch {
                    errors.append("\(target): \(error.localizedDescription)")
                }
            } else {
                freed += clearDirectory(target, errors: &errors)
            }
        case .crashLogs:
            for root in item.logRoots {
                let canonRoot = canonical(root)
                guard crashLogRoots.contains(canonRoot) else {
                    errors.append("refused non-crash-log root: \(root)")
                    continue
                }
                freed += clearDirectory(canonRoot, errors: &errors)
            }
        }
        return (freed, errors)
    }
}
