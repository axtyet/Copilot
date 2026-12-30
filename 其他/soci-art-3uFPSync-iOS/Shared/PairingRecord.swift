import Foundation

enum PairingKind: String {
    case rppairing = "远程配对"
    case lockdown = "传统配对"
    case composite = "复合配对"

    /// Localized display name; `rawValue` stays the zh-Hans source string.
    var displayName: String {
        switch self {
        case .rppairing: return L("远程配对")
        case .lockdown: return L("传统配对")
        case .composite: return L("远程配对") + " + " + L("传统配对")
        }
    }

    /// Whether the file includes the classic lockdown half needed by the
    /// VPN-free direct route.
    var hasLockdown: Bool { self == .lockdown || self == .composite }

    /// Whether the file includes the RPPairing half used by the loopback RSD
    /// fallback.
    var hasRPPairing: Bool { self == .rppairing || self == .composite }
}

/// Recognises pairing files from their plist keys. Kept Foundation-only so it
/// can be exercised by the protocol tests without the device FFI.
enum PairingRecord {
    static func detectKind(data: Data) -> PairingKind? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = plist as? [String: Any] else { return nil }
        let hasRPPairing = dict["private_key"] != nil
            && dict["public_key"] != nil
            && dict["identifier"] != nil
        let lockdownKeys = ["WiFiMACAddress", "SystemBUID", "RootPrivateKey", "HostPrivateKey",
                            "HostID", "RootCertificate", "UDID", "EscrowBag",
                            "HostCertificate", "DeviceCertificate"]
        let hasLockdown = lockdownKeys.allSatisfy { dict[$0] != nil }
        if hasRPPairing && hasLockdown { return .composite }
        if hasRPPairing { return .rppairing }
        if hasLockdown { return .lockdown }
        return nil
    }
}

import Foundation

enum LegacySupport {
    static let classicKeys: Set<String> = [
        "HostID", "SystemBUID", "HostCertificate", "HostPrivateKey",
        "RootCertificate", "RootPrivateKey", "DeviceCertificate",
        "EscrowBag", "WiFiMACAddress", "UDID"
    ]

    enum ATCTransport: String { case plain, tls }
    static func atcTransport(usesTLS: Bool) -> ATCTransport { usesTLS ? .tls : .plain }

    static func normalizeProgress(percent: UInt64) -> Double {
        min(max(Double(percent) / 100.0, 0), 1)
    }

    static func isMixedSelectorSet(_ selectors: Set<String>) -> Bool {
        selectors.contains("c1f2") && selectors.contains("a775")
    }

    enum StagingCleanup: String { case removed, systemRemoved, failed }
    static func stagingCleanup(removeSucceeded: Bool, stillExists: Bool) -> StagingCleanup {
        if removeSucceeded { return .removed }
        return stillExists ? .failed : .systemRemoved
    }

    static func keychainAccount(provider: String) -> String {
        provider == "threeu" ? "device-authorization" : "device-authorization-\(provider)"
    }

    static func isLegacyOS(major: Int) -> Bool {
        major == 15 || major == 16
    }

    /// The VPN-free direct route (ldprobe lo0-bound socket to the device's own
    /// lockdownd + CoreDeviceProxy/RSD) is only known to work on iOS 26.4+.
    static func supportsDirectTunnel(major: Int, minor: Int) -> Bool {
        major > 26 || (major == 26 && minor >= 4)
    }

    static var isDirectTunnelSupported: Bool {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return supportsDirectTunnel(major: version.majorVersion, minor: version.minorVersion)
    }

    /// Installation errors that mean the device keybag does not match this
    /// IPA (stale or missing FairPlay authorization): run the online
    /// authorization sync once and retry.
    static func isKeybagMismatchMessage(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("keybag") || lower.contains("matching key")
            || lower.contains("fairplay") || lower.contains("e8008018")
            || lower.contains("applicationverificationfailed")
            || lower.contains("verification")
            || lower.contains("code signature")
    }

    static func classicPairingData(from data: Data) -> Data {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = plist as? [String: Any] else { return data }
        let filtered = dict.filter { classicKeys.contains($0.key) }
        guard filtered.count == classicKeys.count,
              let merged = try? PropertyListSerialization.data(fromPropertyList: filtered, format: .xml, options: 0) else { return data }
        return merged
    }
}

import Foundation

/// Cross-thread cancellation flag shared between the UI and the install engine.
/// A tiny object is simpler and safer to pass through escaping contexts than
/// an `@escaping () -> Bool` closure (the closure path crashed in Release).
final class CancelToken {
    private let lock = NSLock()
    private var cancelled = false
    private var abortHandler: (() -> Void)?

    /// Registers a one-shot abort action used to close the active transport so a
    /// blocking FFI call returns immediately when the user cancels.
    func setAbortHandler(_ handler: @escaping () -> Void) {
        lock.lock()
        if cancelled {
            lock.unlock()
            handler()
            return
        }
        abortHandler = handler
        lock.unlock()
    }

    func clearAbortHandler() {
        lock.lock()
        abortHandler = nil
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let handler = abortHandler
        abortHandler = nil
        lock.unlock()
        handler?()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}
