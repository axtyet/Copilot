import NetworkExtension
import os

/// Always on. The rules hold the wish, for the Control Center toggle too, and count only while the VPN is on.
@MainActor
enum OnDemand {
    private static let key = "alwaysOn"
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app", category: "on-demand")

    static var isWanted: Bool { UserDefaults.standard.bool(forKey: key) }

    static var rules: [NEOnDemandRule]? { isWanted ? [NEOnDemandRuleConnect()] : nil }

    static func want(_ on: Bool, _ manager: NETunnelProviderManager?) async throws {
        if let manager {
            try await manager.loadFromPreferences()
            manager.onDemandRules = on ? [NEOnDemandRuleConnect()] : nil
            manager.isOnDemandEnabled = on && [.connecting, .connected, .reasserting].contains(manager.connection.status)
            try await manager.saveToPreferences()
        }
        UserDefaults.standard.set(on, forKey: key)
    }

    static func resume(_ manager: NETunnelProviderManager) async {
        guard isWanted, !manager.isOnDemandEnabled else { return }
        manager.onDemandRules = rules
        manager.isOnDemandEnabled = true
        do { try await manager.saveToPreferences() } catch {
            log.error("always on: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func pause(_ manager: NETunnelProviderManager) async throws {
        guard manager.isOnDemandEnabled else { return }
        manager.isOnDemandEnabled = false
        try await manager.saveToPreferences()
    }
}
