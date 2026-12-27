import Foundation
import Linkerkit
import NetworkExtension

/// Linkerkit's Host: starts and stops the Packet Tunnel for the daemon.
/// Linkerkit calls it from a background thread (inside Manager.call), so it
/// may block while the system answers.
final class VPNController: NSObject, LinkerkitHostProtocol {
    func startVPN() throws {
        let manager = try loadOrCreate()
        if KillSwitch.apply(to: manager) {
            try save(manager)
        }
        try manager.connection.startVPNTunnel()
    }

    /// Turning Linker off lifts the kill switch: connect on demand goes off
    /// first, or iOS would bring the tunnel straight back.
    func stopVPN() throws {
        guard let manager = try load() else { return }
        if manager.isOnDemandEnabled {
            manager.isOnDemandEnabled = false
            try save(manager)
        }
        manager.connection.stopVPNTunnel()
    }

    /// The network for network policies and SUBNET rules; not known yet
    /// (needs Location access for the Wi-Fi name; v0.2).
    func networkJSON() -> String { "" }

    // MARK: Secrets (the Keychain; Keychain.swift)

    func secretGet(_ name: String?) -> String { Keychain.get(name ?? "") }

    func secretSet(_ name: String?, value: String?) throws { try Keychain.set(name ?? "", value ?? "") }

    func secretDelete(_ name: String?) throws { try Keychain.delete(name ?? "") }

    // MARK: VPN configuration

    private func load() throws -> NETunnelProviderManager? {
        let managers: [NETunnelProviderManager] = try blocking { done in
            NETunnelProviderManager.loadAllFromPreferences { managers, error in done(managers ?? [], error) }
        }
        return managers.first {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Shared.tunnelBundleID
        }
    }

    /// The saved VPN configuration, created (the system asks the person to
    /// allow it) the first time.
    private func loadOrCreate() throws -> NETunnelProviderManager {
        if let manager = try load() {
            if !manager.isEnabled {
                manager.isEnabled = true
                try save(manager)
            }
            return manager
        }
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = Shared.tunnelBundleID
        proto.serverAddress = "Linker"
        let manager = NETunnelProviderManager()
        manager.protocolConfiguration = proto
        manager.localizedDescription = "Linker"
        manager.isEnabled = true
        try save(manager)
        return manager
    }

    private func save(_ manager: NETunnelProviderManager) throws {
        do {
            let _: Void = try blocking { done in manager.saveToPreferences { done((), $0) } }
        } catch let error as NEVPNError where error.code == .configurationReadWriteFailed {
            // "permission denied": the person tapped Don't Allow. Linker says
            // so in their language (core.vpn_denied).
            throw NSError(domain: "Linker", code: 1, userInfo: [NSLocalizedDescriptionKey: LinkerkitVPNDenied])
        }
        // A configuration must be loaded again after saving before it starts.
        let _: Void = try blocking { done in manager.loadFromPreferences { done((), $0) } }
    }

    private func blocking<T>(_ body: (@escaping (T, Error?) -> Void) -> Void) throws -> T {
        let done = DispatchSemaphore(value: 0)
        var value: T?
        var failure: Error?
        body { v, e in
            value = v
            failure = e
            done.signal()
        }
        done.wait()
        if let failure { throw failure }
        return value!
    }
}

/// The kill switch (Settings): while Linker is on, iOS sends everything
/// through its tunnel (includeAllNetworks) and brings the tunnel back by
/// itself when it drops (connect on demand), so apps get no internet around
/// Linker. The local network stays reachable (excludeLocalNetworks). Some of
/// Apple's own services (push notifications, cellular services such as
/// calls and SMS) still go around it, as iOS decides. Turning Linker off
/// lifts it.
enum KillSwitch {
    static let key = "killSwitch"

    static var on: Bool { UserDefaults.standard.bool(forKey: key) }

    /// Sets the VPN configuration for the setting; true when it changed
    /// (the caller saves it).
    static func apply(to manager: NETunnelProviderManager, on: Bool = KillSwitch.on) -> Bool {
        guard let proto = manager.protocolConfiguration as? NETunnelProviderProtocol else { return false }
        let rules = manager.onDemandRules ?? []
        let ruled = rules.count == 1 && rules[0] is NEOnDemandRuleConnect
        if proto.includeAllNetworks == on, proto.excludeLocalNetworks, manager.isOnDemandEnabled == on, ruled == on {
            return false
        }
        proto.includeAllNetworks = on
        proto.excludeLocalNetworks = true
        manager.protocolConfiguration = proto
        if on {
            let connect = NEOnDemandRuleConnect()
            connect.interfaceTypeMatch = .any
            manager.onDemandRules = [connect]
        } else {
            manager.onDemandRules = nil
        }
        manager.isOnDemandEnabled = on
        return true
    }

    /// Saves the setting. While Linker is connected it applies at once: the
    /// configuration changes and the tunnel reconnects, since iOS reads
    /// includeAllNetworks when a connection starts. Otherwise the next start
    /// applies it (startVPN); connect on demand must not start Linker now.
    static func set(_ on: Bool) async throws {
        UserDefaults.standard.set(on, forKey: key)
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        guard let manager = managers.first(where: {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Shared.tunnelBundleID
        }) else { return }
        let status = manager.connection.status
        let up = status == .connected || status == .connecting || status == .reasserting
        if !up {
            if !on, apply(to: manager, on: false) {
                try await manager.saveToPreferences()
            }
            return
        }
        guard apply(to: manager, on: on) else { return }
        try await manager.saveToPreferences()
        try await manager.loadFromPreferences()
        manager.connection.stopVPNTunnel()
        try? await Task.sleep(for: .seconds(1))
        // With connect on demand iOS may already be reconnecting it.
        try? manager.connection.startVPNTunnel()
    }
}
