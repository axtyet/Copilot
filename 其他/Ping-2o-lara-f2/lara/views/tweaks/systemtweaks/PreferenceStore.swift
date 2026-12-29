//
//  PreferenceStore.swift
//  lara
//
//  Direct preference-domain edits with per-key backups, cfprefsd flushes and
//  Darwin reload notifications. Used by System Tweaks and Camera Tweaks.
//
//  Key names in the catalogs are based on leminlimez/Nugget and the
//  Samae/Facet preference catalogs (GPL-3.0). This file is original lara code.
//

import Foundation
import CoreFoundation
import Darwin

enum PrefDomain: String, CaseIterable, Hashable {
    case globalPreferences = ".GlobalPreferences"
    case springboard = "com.apple.springboard"
    case camera = "com.apple.camera"
    case coreAnimation = "com.apple.coreanimation"
    case pasteboard = "com.apple.Pasteboard"
    case accessibility = "com.apple.Accessibility"
    case safari = "com.apple.mobilesafari"
    case coreMotion = "com.apple.CoreMotion"
    case sharingd = "com.apple.sharingd"
    case chronod = "com.apple.chronod"
    case backboardd = "com.apple.backboardd"
    case appStore = "com.apple.AppStore"
    case uiKit = "com.apple.UIKit"
    case featureFlagsSpringBoard = "FeatureFlags.SpringBoard"
    case featureFlagsUIKit = "FeatureFlags.UIKit"

    var fileName: String {
        switch self {
        case .featureFlagsSpringBoard: return "SpringBoard.plist"
        case .featureFlagsUIKit: return "UIKit.plist"
        default: return rawValue + ".plist"
        }
    }

    var isFeatureFlags: Bool {
        self == .featureFlagsSpringBoard || self == .featureFlagsUIKit
    }

    /// On iOS the real preferences live in Library/Preferences. Older lara
    /// builds used the Managed Preferences path, so prefer whichever exists.
    /// Feature-flag overrides live in their own system directory and are
    /// cached at boot (see pdfu's FeatureFlags/Domain/SpringBoard.plist note).
    var path: String {
        switch self {
        case .featureFlagsSpringBoard:
            return "/private/var/preferences/FeatureFlags/Domain/SpringBoard.plist"
        case .featureFlagsUIKit:
            return "/private/var/preferences/FeatureFlags/Domain/UIKit.plist"
        case .globalPreferences:
            return Self.resolve(
                standard: "/private/var/mobile/Library/Preferences/.GlobalPreferences.plist",
                managed: "/var/Managed Preferences/mobile/.GlobalPreferences.plist"
            )
        case .uiKit:
            let standard = "/private/var/mobile/Library/Preferences/" + fileName
            let managed = "/var/Managed Preferences/mobile/" + fileName
            if FileManager.default.fileExists(atPath: standard) { return standard }
            if FileManager.default.fileExists(atPath: managed) { return managed }
            // Older TrollStore UI-speed tweaks create this path, and UIKit
            // reads the drag coefficient from it.
            if FileManager.default.fileExists(atPath: "/var/Managed Preferences/mobile") { return managed }
            return standard
        default:
            return Self.resolve(
                standard: "/private/var/mobile/Library/Preferences/" + fileName,
                managed: "/var/Managed Preferences/mobile/" + fileName
            )
        }
    }

    private static func resolve(standard: String, managed: String) -> String {
        if FileManager.default.fileExists(atPath: standard) { return standard }
        if FileManager.default.fileExists(atPath: managed) { return managed }
        return standard
    }

    var needsRespring: Bool {
        switch self {
        case .globalPreferences, .springboard, .coreAnimation, .backboardd, .appStore:
            return true
        case .camera, .pasteboard, .accessibility, .safari, .coreMotion, .sharingd, .chronod,
             .uiKit, .featureFlagsSpringBoard, .featureFlagsUIKit:
            return false
        }
    }

    /// Feature flags and UIKit's UIAnimationDragCoefficient feature flag are
    /// cached when a process boots, so these changes need a reboot.
    var requiresReboot: Bool {
        switch self {
        case .uiKit, .featureFlagsSpringBoard, .featureFlagsUIKit:
            return true
        default:
            return false
        }
    }

    /// Notifications posted after a write so daemons that watch their domain
    /// reload immediately instead of waiting for a restart.
    var darwinNotifications: [String] {
        switch self {
        case .sharingd:
            return ["com.apple.Sharing.prefsChanged"]
        case .accessibility:
            return [
                "com.apple.accessibility.cache.ax",
                "com.apple.accessibility.cache.ast",
                "com.apple.accessibility.cache.back.tap.enabled",
            ]
        default:
            return []
        }
    }
}

struct PreferenceWriteResult {
    let ok: Bool
    let message: String
}

struct PreferenceRestoreResult {
    let ok: Bool
    let message: String
    let touchedDomains: Set<PrefDomain>
}

final class PreferenceStore {
    static let shared = PreferenceStore()

    private let paddingKey = "laraPrefsPadding"
    private let backupFolderName = "LaraPreferenceBackups"

    private init() {}

    // MARK: - cfprefsd

    private typealias CFPreferencesFlushFn = @convention(c) (CFString, CFString) -> Void

    private static let cfPrefsFlushFn: CFPreferencesFlushFn? = {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let sym = dlsym(rtldDefault, "_CFPreferencesFlushCachesForIdentifier") else {
            return nil
        }
        return unsafeBitCast(sym, to: CFPreferencesFlushFn.self)
    }()

    /// Asks cfprefsd to commit pending writes and drop its cached copy, so a
    /// direct plist edit is neither clobbered nor hidden behind stale values.
    func flushPreferencesDaemon(for domain: PrefDomain) {
        guard !domain.isFeatureFlags else { return }
        guard let flush = Self.cfPrefsFlushFn else { return }
        if domain == .globalPreferences {
            flush(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser)
        } else {
            flush(domain.rawValue as CFString, kCFPreferencesCurrentUser)
        }
    }

    private func postDarwinNotifications(for domain: PrefDomain) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        for name in domain.darwinNotifications {
            CFNotificationCenterPostNotification(
                center,
                CFNotificationName(name as CFString),
                nil,
                nil,
                true
            )
        }
    }

    // MARK: - Paths and backups

    private var backupDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(backupFolderName, isDirectory: true)
    }

    private func snapshotURL(for domain: PrefDomain) -> URL {
        backupDirectory.appendingPathComponent(domain.fileName)
    }

    func hasBackup(domains: Set<PrefDomain>) -> Bool {
        domains.contains { FileManager.default.fileExists(atPath: snapshotURL(for: $0).path) }
    }

    private func loadSnapshot(for domain: PrefDomain) -> [String: [Any]] {
        let url = snapshotURL(for: domain)
        guard let data = try? Data(contentsOf: url),
              let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let saved = obj as? [String: Any] else {
            return [:]
        }
        var result: [String: [Any]] = [:]
        for (key, value) in saved {
            if let arr = value as? [Any] {
                result[key] = arr
            }
        }
        return result
    }

    private func captureOriginals(domain: PrefDomain, keys: [String], current: [String: Any]) throws {
        var saved = loadSnapshot(for: domain)
        var added = false
        for key in keys where saved[key] == nil {
            if let value = current[key] {
                saved[key] = [value]
            } else {
                saved[key] = []
            }
            added = true
        }
        guard added || !saved.isEmpty else { return }
        try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: saved, format: .binary, options: 0)
        try data.write(to: snapshotURL(for: domain), options: .atomic)
    }

    // MARK: - Reading

    private func readData(at path: String, mgr: laramgr) -> Data? {
        if let data = FileManager.default.contents(atPath: path) {
            return data
        }
        if mgr.vfsready, let data = mgr.vfsread(path: path) {
            return data
        }
        return nil
    }

    private func fileExists(at path: String, mgr: laramgr) -> Bool {
        if FileManager.default.fileExists(atPath: path) {
            return true
        }
        if mgr.vfsready, mgr.vfssize(path: path) > 0 {
            return true
        }
        return false
    }

    private func parse(_ data: Data) -> [String: Any]? {
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
            return nil
        }
        return obj as? [String: Any]
    }

    func dictionary(for domain: PrefDomain, mgr: laramgr) -> [String: Any] {
        flushPreferencesDaemon(for: domain)
        let path = domain.path
        guard let data = readData(at: path, mgr: mgr), let dict = parse(data) else {
            return [:]
        }
        return dict
    }

    // MARK: - Writing

    private func valuesEqual(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil):
            return true
        case (let left?, let right?):
            if let ln = left as? NSObject, let rn = right as? NSObject {
                return ln.isEqual(rn)
            }
            return false
        default:
            return false
        }
    }

    /// Builds a binary plist of exactly `targetSize` bytes by resizing a
    /// padding string. The VFS fallback cannot change a file's length, and a
    /// binary plist's trailer must sit at the exact end of the file.
    private func fitBinaryPlist(_ dict: [String: Any], to targetSize: Int) -> Data? {
        guard var data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0) else {
            return nil
        }
        if data.count == targetSize { return data }

        var best: Data? = data.count <= targetSize ? data : nil
        let existingPad = dict[paddingKey] as? String
        if data.count > targetSize && existingPad == nil { return nil }

        // First try growing/shrinking an existing padding string. This gives
        // one-byte granularity, which is needed when only a few bytes differ.
        if let existingPad {
            let current = existingPad.count
            let lower = max(0, current - 256)
            let upper = current + 512
            for length in lower...upper {
                var candidateDict = dict
                candidateDict[paddingKey] = String(repeating: "#", count: length)
                guard let candidate = try? PropertyListSerialization.data(
                    fromPropertyList: candidateDict,
                    format: .binary,
                    options: 0
                ) else { continue }
                if candidate.count == targetSize { return candidate }
                if candidate.count <= targetSize {
                    if let current = best {
                        if candidate.count > current.count { best = candidate }
                    } else {
                        best = candidate
                    }
                }
                if candidate.count > targetSize && length > current { break }
            }
        }

        // No usable padding key yet: add one and search for a fitting length.
        let deficit = targetSize - data.count
        let maxLength = max(deficit + 96, 16)
        for length in 0...maxLength {
            var candidateDict = dict
            candidateDict[paddingKey] = String(repeating: "#", count: length)
            guard let candidate = try? PropertyListSerialization.data(
                fromPropertyList: candidateDict,
                format: .binary,
                options: 0
            ) else { continue }
            if candidate.count == targetSize { return candidate }
            if candidate.count <= targetSize {
                if let current = best {
                    if candidate.count > current.count { best = candidate }
                } else {
                    best = candidate
                }
            }
            if candidate.count > targetSize && length > deficit { break }
        }

        data = best ?? data
        return data.count == targetSize ? data : nil
    }

    func write(
        changes: [String: Any?],
        to domain: PrefDomain,
        mgr: laramgr,
        saveOriginals: Bool
    ) -> PreferenceWriteResult {
        guard !changes.isEmpty else { return PreferenceWriteResult(ok: true, message: "no changes") }

        flushPreferencesDaemon(for: domain)
        let path = domain.path
        let parent = (path as NSString).deletingLastPathComponent
        if !FileManager.default.fileExists(atPath: parent) {
            try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        }
        let exists = fileExists(at: path, mgr: mgr)
        let originalData = exists ? readData(at: path, mgr: mgr) : nil

        var dict: [String: Any] = [:]
        if exists {
            guard let originalData, let parsed = parse(originalData) else {
                return PreferenceWriteResult(ok: false, message: "could not read \(domain.fileName)")
            }
            dict = parsed
        }

        if saveOriginals {
            do {
                try captureOriginals(domain: domain, keys: Array(changes.keys), current: dict)
            } catch {
                return PreferenceWriteResult(ok: false, message: "backup failed: \(error.localizedDescription)")
            }
        }

        for (key, value) in changes {
            if let value {
                dict[key] = value
            } else {
                dict.removeValue(forKey: key)
            }
        }

        var data: Data
        var allowVFSFallback = !mgr.sbxready
        if mgr.sbxready {
            guard let encoded = try? PropertyListSerialization.data(
                fromPropertyList: dict,
                format: .binary,
                options: 0
            ) else {
                return PreferenceWriteResult(ok: false, message: "could not encode \(domain.fileName)")
            }
            data = encoded
            if let originalData {
                if data.count == originalData.count {
                    allowVFSFallback = true
                } else if data.count < originalData.count,
                          let fitted = fitBinaryPlist(dict, to: originalData.count) {
                    data = fitted
                    allowVFSFallback = true
                } else if data.count > originalData.count {
                    // A larger plist makes the VFS fallback refuse cleanly
                    // rather than zero trailing bytes and corrupt the plist.
                    allowVFSFallback = true
                }
            }
        } else {
            guard exists, let originalData else {
                return PreferenceWriteResult(ok: false, message: "\(domain.fileName) does not exist; Sandbox escape is needed to create it")
            }
            guard let fitted = fitBinaryPlist(dict, to: originalData.count) else {
                return PreferenceWriteResult(
                    ok: false,
                    message: "updated \(domain.fileName) does not fit the current file size; run Sandbox escape and retry"
                )
            }
            data = fitted
        }

        let result = mgr.lara_overwritefile(target: path, data: data, fallback_vfs: allowVFSFallback)
        guard result.ok else {
            return PreferenceWriteResult(ok: false, message: "write failed: \(result.message)")
        }

        flushPreferencesDaemon(for: domain)

        guard let verifyData = readData(at: path, mgr: mgr), let verify = parse(verifyData) else {
            return PreferenceWriteResult(ok: false, message: "written, but could not verify \(domain.fileName)")
        }
        for (key, value) in changes {
            if let value {
                guard valuesEqual(verify[key], value) else {
                    return PreferenceWriteResult(ok: false, message: "write did not stick for \(key)")
                }
            } else {
                guard verify[key] == nil else {
                    return PreferenceWriteResult(ok: false, message: "removal did not stick for \(key)")
                }
            }
        }

        postDarwinNotifications(for: domain)
        return PreferenceWriteResult(ok: true, message: "wrote \(changes.count) key(s) to \(domain.fileName)")
    }

    // MARK: - Restore

    func restore(domains: Set<PrefDomain>, mgr: laramgr) -> PreferenceRestoreResult {
        var failures: [String] = []
        var touched = Set<PrefDomain>()
        for domain in domains.sorted(by: { $0.rawValue < $1.rawValue }) {
            let saved = loadSnapshot(for: domain)
            guard !saved.isEmpty else { continue }
            var changes: [String: Any?] = [:]
            for (key, values) in saved {
                changes.updateValue(values.first, forKey: key)
            }
            let result = write(changes: changes, to: domain, mgr: mgr, saveOriginals: false)
            if result.ok {
                touched.insert(domain)
                try? FileManager.default.removeItem(at: snapshotURL(for: domain))
            } else {
                failures.append("\(domain.rawValue): \(result.message)")
            }
        }
        if failures.isEmpty {
            return PreferenceRestoreResult(
                ok: !touched.isEmpty,
                message: touched.isEmpty ? "No saved preferences to restore." : "Original preferences restored.",
                touchedDomains: touched
            )
        }
        return PreferenceRestoreResult(
            ok: false,
            message: "Restore failed:\n" + failures.joined(separator: "\n"),
            touchedDomains: touched
        )
    }

    // MARK: - Feature flag flipper

    static let featureFlagDirectory = "/private/var/preferences/FeatureFlags/Domain"

    private var featureFlagBackupDirectory: URL {
        backupDirectory.appendingPathComponent("FeatureFlags", isDirectory: true)
    }

    private func sanitizedFeatureFlagDomain(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasSuffix(".plist") ? String(trimmed.dropLast(6)) : trimmed
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard !stripped.isEmpty,
              stripped.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              !stripped.contains("..") else {
            return ""
        }
        return stripped
    }

    func featureFlagPath(for domainName: String) -> String? {
        let clean = sanitizedFeatureFlagDomain(domainName)
        guard !clean.isEmpty else { return nil }
        return Self.featureFlagDirectory + "/" + clean + ".plist"
    }

    private func featureFlagSnapshotURL(for domainName: String) -> URL {
        featureFlagBackupDirectory.appendingPathComponent(sanitizedFeatureFlagDomain(domainName) + ".plist")
    }

    private func loadFeatureFlagSnapshot(for domainName: String) -> [String: [Any]] {
        let url = featureFlagSnapshotURL(for: domainName)
        guard let data = try? Data(contentsOf: url),
              let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let saved = obj as? [String: Any] else {
            return [:]
        }
        var result: [String: [Any]] = [:]
        for (key, value) in saved {
            if let arr = value as? [Any] {
                result[key] = arr
            }
        }
        return result
    }

    private func captureFeatureFlagOriginals(
        domainName: String,
        keys: [String],
        current: [String: Any]
    ) throws {
        var saved = loadFeatureFlagSnapshot(for: domainName)
        var added = false
        for key in keys where saved[key] == nil {
            if let value = current[key] {
                saved[key] = [value]
            } else {
                saved[key] = []
            }
            added = true
        }
        guard added || !saved.isEmpty else { return }
        try FileManager.default.createDirectory(at: featureFlagBackupDirectory, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: saved, format: .binary, options: 0)
        try data.write(to: featureFlagSnapshotURL(for: domainName), options: .atomic)
    }

    func listFeatureFlagDomains(mgr: laramgr) -> [String] {
        var names = Set<String>()
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: Self.featureFlagDirectory) {
            for entry in entries where entry.hasSuffix(".plist") {
                let clean = sanitizedFeatureFlagDomain(entry)
                if !clean.isEmpty { names.insert(clean) }
            }
        }
        if names.isEmpty, mgr.vfsready, let entries = mgr.vfslistdir(path: Self.featureFlagDirectory) {
            for entry in entries where !entry.isDir && entry.name.hasSuffix(".plist") {
                let clean = sanitizedFeatureFlagDomain(entry.name)
                if !clean.isEmpty { names.insert(clean) }
            }
        }
        return names.sorted()
    }

    func readFeatureFlags(domainName: String, mgr: laramgr) -> [String: Bool] {
        guard let path = featureFlagPath(for: domainName),
              let data = readData(at: path, mgr: mgr),
              let dict = parse(data) else {
            return [:]
        }
        var result: [String: Bool] = [:]
        for (key, value) in dict where key != paddingKey {
            if let valueDict = value as? [String: Any] {
                result[key] = (valueDict["Enabled"] as? Bool) ?? true
            } else if let boolValue = value as? Bool {
                result[key] = boolValue
            } else {
                result[key] = true
            }
        }
        return result
    }

    func hasFeatureFlagBackup(domainName: String) -> Bool {
        FileManager.default.fileExists(atPath: featureFlagSnapshotURL(for: domainName).path)
    }

    var hasAnyFeatureFlagBackup: Bool {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: featureFlagBackupDirectory.path) else {
            return false
        }
        return entries.contains { $0.hasSuffix(".plist") }
    }

    private func writeFeatureFlagChanges(
        domainName: String,
        changes: [String: Any?],
        mgr: laramgr,
        saveOriginals: Bool
    ) -> PreferenceWriteResult {
        guard !changes.isEmpty else { return PreferenceWriteResult(ok: true, message: "no changes") }
        guard let path = featureFlagPath(for: domainName) else {
            return PreferenceWriteResult(ok: false, message: "invalid feature flag domain name")
        }
        let cleanDomain = sanitizedFeatureFlagDomain(domainName)

        let parent = (path as NSString).deletingLastPathComponent
        if !FileManager.default.fileExists(atPath: parent) {
            try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        }

        let exists = fileExists(at: path, mgr: mgr)
        let originalData = exists ? readData(at: path, mgr: mgr) : nil
        var dict: [String: Any] = [:]
        if exists {
            guard let originalData, let parsed = parse(originalData) else {
                return PreferenceWriteResult(ok: false, message: "could not read \(cleanDomain).plist")
            }
            dict = parsed
        }

        if saveOriginals {
            do {
                try captureFeatureFlagOriginals(domainName: cleanDomain, keys: Array(changes.keys), current: dict)
            } catch {
                return PreferenceWriteResult(ok: false, message: "backup failed: \(error.localizedDescription)")
            }
        }

        for (key, value) in changes {
            if let value {
                dict[key] = value
            } else {
                dict.removeValue(forKey: key)
            }
        }

        var data: Data
        var allowVFSFallback = !mgr.sbxready
        if mgr.sbxready {
            guard let encoded = try? PropertyListSerialization.data(
                fromPropertyList: dict,
                format: .binary,
                options: 0
            ) else {
                return PreferenceWriteResult(ok: false, message: "could not encode \(cleanDomain).plist")
            }
            data = encoded
            if let originalData {
                if data.count == originalData.count {
                    allowVFSFallback = true
                } else if data.count < originalData.count,
                          let fitted = fitBinaryPlist(dict, to: originalData.count) {
                    data = fitted
                    allowVFSFallback = true
                } else if data.count > originalData.count {
                    allowVFSFallback = true
                }
            }
        } else {
            guard exists, let originalData else {
                return PreferenceWriteResult(ok: false, message: "\(cleanDomain).plist does not exist; Sandbox escape is needed to create it")
            }
            guard let fitted = fitBinaryPlist(dict, to: originalData.count) else {
                return PreferenceWriteResult(
                    ok: false,
                    message: "updated \(cleanDomain).plist does not fit the current file size; run Sandbox escape and retry"
                )
            }
            data = fitted
        }

        let result = mgr.lara_overwritefile(target: path, data: data, fallback_vfs: allowVFSFallback)
        guard result.ok else {
            return PreferenceWriteResult(ok: false, message: "write failed: \(result.message)")
        }

        guard let verifyData = readData(at: path, mgr: mgr), let verify = parse(verifyData) else {
            return PreferenceWriteResult(ok: false, message: "written, but could not verify \(cleanDomain).plist")
        }
        for (key, value) in changes {
            if let value {
                guard valuesEqual(verify[key], value) else {
                    return PreferenceWriteResult(ok: false, message: "write did not stick for \(key)")
                }
            } else {
                guard verify[key] == nil else {
                    return PreferenceWriteResult(ok: false, message: "removal did not stick for \(key)")
                }
            }
        }

        return PreferenceWriteResult(ok: true, message: "wrote \(changes.count) flag(s) to \(cleanDomain).plist")
    }

    func writeFeatureFlag(domainName: String, flag: String, enabled: Bool, mgr: laramgr) -> PreferenceWriteResult {
        let trimmedFlag = flag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFlag.isEmpty else {
            return PreferenceWriteResult(ok: false, message: "flag name is empty")
        }
        return writeFeatureFlagChanges(
            domainName: domainName,
            changes: [trimmedFlag: ["Enabled": enabled]],
            mgr: mgr,
            saveOriginals: true
        )
    }

    func restoreFeatureFlags(mgr: laramgr) -> PreferenceRestoreResult {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: featureFlagBackupDirectory,
            includingPropertiesForKeys: nil
        ) else {
            return PreferenceRestoreResult(
                ok: false,
                message: "No saved feature flags to restore.",
                touchedDomains: []
            )
        }

        var failures: [String] = []
        var restored = 0
        for url in files where url.pathExtension == "plist" {
            let domain = url.deletingPathExtension().lastPathComponent
            let saved = loadFeatureFlagSnapshot(for: domain)
            guard !saved.isEmpty else { continue }
            var changes: [String: Any?] = [:]
            for (key, values) in saved {
                changes.updateValue(values.first, forKey: key)
            }
            let result = writeFeatureFlagChanges(domainName: domain, changes: changes, mgr: mgr, saveOriginals: false)
            if result.ok {
                restored += 1
                try? fm.removeItem(at: url)
            } else {
                failures.append("\(domain): \(result.message)")
            }
        }

        if failures.isEmpty {
            return PreferenceRestoreResult(
                ok: restored > 0,
                message: restored > 0 ? "Original feature flags restored. Reboot to apply." : "No saved feature flags to restore.",
                touchedDomains: []
            )
        }
        return PreferenceRestoreResult(
            ok: false,
            message: "Restore failed:\n" + failures.joined(separator: "\n"),
            touchedDomains: []
        )
    }
}
