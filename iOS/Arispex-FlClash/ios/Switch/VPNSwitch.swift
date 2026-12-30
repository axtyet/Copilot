import Foundation
import NetworkExtension

enum VPNSwitch {
    /// What the app saved. Only the app creates one: the system asks for consent to it.
    static func saved() async throws -> NETunnelProviderManager? {
        #if targetEnvironment(simulator)
        return nil
        #else
        return try await NETunnelProviderManager.loadAllFromPreferences().first
        #endif
    }

    static func isOn(_ vpn: NETunnelProviderManager?) -> Bool {
        switch vpn?.connection.status {
        case .connecting, .connected, .reasserting: return true
        default: return false
        }
    }

    /// Without `on`, the other of what it is.
    static func set(_ on: Bool?) async throws {
        guard let vpn = try await saved() else { throw VPNSwitchError.notSetUp }
        if on ?? !isOn(vpn) {
            try await start(vpn)
            if vpn.onDemandRules?.isEmpty == false { try? await setOnDemand(vpn, true) }
        } else {
            try await setOnDemand(vpn, false)
            vpn.connection.stopVPNTunnel()
        }
    }

    private static func setOnDemand(_ vpn: NETunnelProviderManager, _ on: Bool) async throws {
        guard vpn.isOnDemandEnabled != on else { return }
        vpn.isOnDemandEnabled = on
        try await vpn.saveToPreferences()
    }

    /// Waits for the outcome, so that a tunnel that fails to start turns the toggle back off.
    private static func start(_ vpn: NETunnelProviderManager) async throws {
        if !vpn.isEnabled {
            vpn.isEnabled = true
            try await vpn.saveToPreferences()
            try await vpn.loadFromPreferences()
        }
        let connection = vpn.connection
        if connection.status == .connected { return }
        try connection.startVPNTunnel()
        var began = false
        for _ in 0..<200 {
            try await Task.sleep(nanoseconds: 100_000_000)
            switch connection.status {
            case .connected: return
            case .connecting: began = true
            case .disconnected where began: throw VPNSwitchError.failed(await lastError(connection))
            default: break
            }
        }
    }

    private static func lastError(_ connection: NEVPNConnection) async -> String {
        await withCheckedContinuation { continuation in
            connection.fetchLastDisconnectError { continuation.resume(returning: $0?.localizedDescription ?? "") }
        }
    }
}

enum VPNSwitchError: Error, CustomLocalizedStringResourceConvertible {
    case notSetUp
    case failed(String)

    /// Put into words here: Shortcuts, in a process of its own, does not find the table.
    var localizedStringResource: LocalizedStringResource { "\(text)" }

    private var text: String {
        switch self {
        case .notSetUp: String(localized: "Start the VPN in SwiftFlClash once first.", table: "VPNSwitch")
        case .failed(let reason): String(localized: "The VPN did not start: \(reason)", table: "VPNSwitch")
        }
    }
}
