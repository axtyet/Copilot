//
//  DaemonPlistStore.swift
//  lara
//
//  Reads launchd disabled.plist and applies batched changes through lara's
//  VFS overwrite primitive (ObjC helper cy_daemon_plist_apply_json).
//

import Foundation
import Combine

@_silgen_name("cy_daemon_plist_apply_json")
private func cy_daemon_plist_apply_json(_ json: UnsafePointer<CChar>) -> Bool

enum DaemonPlistStore {
    static let plistPath = "/private/var/db/com.apple.xpc.launchd/disabled.plist"

    static func readDisabled() -> [String: Bool]? {
        var data: Data?
        if let direct = try? Data(contentsOf: URL(fileURLWithPath: plistPath)) {
            data = direct
        } else if laramgr.shared.vfsready {
            data = laramgr.shared.vfsread(path: plistPath, maxSize: 1024 * 1024)
        }
        guard let data, !data.isEmpty else { return nil }
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = obj as? [String: Any] else { return nil }
        var out: [String: Bool] = [:]
        for (key, value) in dict {
            if let b = value as? Bool { out[key] = b }
            else if let n = value as? NSNumber { out[key] = n.boolValue }
        }
        return out
    }

    static func apply(_ changes: [String: Bool]) -> Bool {
        guard !changes.isEmpty else { return true }
        guard laramgr.shared.vfsready else {
            cyLog("Daemon Manager: VFS is not ready")
            return false
        }
        guard let jsonData = try? JSONSerialization.data(withJSONObject: changes, options: []),
              let json = String(data: jsonData, encoding: .utf8) else {
            return false
        }
        let ok = json.withCString { cy_daemon_plist_apply_json($0) }
        cyLog("Daemon Manager: applied \(changes.count) change(s): \(ok ? "ok" : "failed")")
        return ok
    }
}

final class DaemonManagerModel: ObservableObject {
    @Published var disabled: [String: Bool]?
    @Published var staged: [String: Bool] = [:]
    @Published var running: Set<String>?
    @Published var status: String?
    @Published var busy = false

    var snapshotValid: Bool { disabled != nil }

    func load() {
        guard !busy else { return }
        busy = true
        status = "Reading disabled daemons..."
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let plist = DaemonPlistStore.readDisabled()
            let running = CyanideAppScanner.runningProcessNames()
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if let plist {
                    self.disabled = plist
                    self.running = running
                    self.status = nil
                    if self.staged.isEmpty {
                        // keep staged changes only across reloads when still valid
                    }
                } else {
                    self.disabled = nil
                    self.running = nil
                    self.staged.removeAll()
                    self.status = "The list of disabled daemons could not be read. Check the log."
                }
            }
        }
    }

    func isDisabled(_ label: String) -> Bool {
        disabled?[label] ?? false
    }

    func willBeDisabled(_ label: String) -> Bool {
        staged[label] ?? isDisabled(label)
    }

    func isStagedChange(_ label: String) -> Bool {
        guard let value = staged[label] else { return false }
        return value != isDisabled(label)
    }

    func set(label: String, disable: Bool) {
        guard snapshotValid, !busy else { return }
        guard DaemonCatalog.changeIsAllowed(label: label, disable: disable) else {
            status = "This legacy entry can only be enabled."
            return
        }
        if disable == isDisabled(label) {
            staged.removeValue(forKey: label)
        } else {
            staged[label] = disable
        }
    }

    func discard() {
        staged.removeAll()
    }

    func isRunning(_ label: String) -> Bool? {
        guard let running else { return nil }
        let exe = DaemonCatalog.executableGuess(for: label)
        if running.contains(exe) { return true }
        let last = label.components(separatedBy: ".").last ?? label
        return running.contains(last)
    }

    func save(completion: @escaping (Bool, String) -> Void) {
        guard !busy, snapshotValid, !staged.isEmpty else {
            completion(false, "Nothing to save.")
            return
        }
        guard laramgr.shared.vfsready else {
            completion(false, "VFS is not ready. Initialize VFS first.")
            return
        }
        let changes = staged
        busy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ok = DaemonPlistStore.apply(changes)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if ok {
                    var updated = self.disabled ?? [:]
                    for (label, disable) in changes {
                        if disable { updated[label] = true } else { updated.removeValue(forKey: label) }
                    }
                    self.disabled = updated
                    for label in changes.keys where self.staged[label] == changes[label] {
                        self.staged.removeValue(forKey: label)
                    }
                    let message = "Saved. Restart the device to apply."
                    self.status = message
                    completion(true, message)
                } else {
                    let message = "disabled.plist could not be written. Check the log."
                    self.status = message
                    completion(false, message)
                }
            }
        }
    }
}
