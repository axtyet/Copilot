import Foundation
import Linkerkit
import NetworkExtension

/// Linkerkit's Host: starts and stops the Packet Tunnel for the daemon.
/// Linkerkit calls it from a background thread (inside Manager.call), so it
/// may block while the system answers.
final class VPNController: NSObject, LinkerkitHostProtocol {
    func startVPN() throws {
        let manager = try loadOrCreate()
        if OnDemand.apply(to: manager, armed: true) {
            try save(manager)
        }
        try manager.connection.startVPNTunnel()
        // The person may be on one of the Wi-Fi networks where Linker is off.
        if !WiFiOff.names.isEmpty, stoppedByIOS(manager.connection) {
            throw NSError(domain: "Linker", code: 2, userInfo: [NSLocalizedDescriptionKey: LinkerkitVPNHeld])
        }
    }

    /// Whether iOS did not start the tunnel, or stopped it again at once.
    /// Waits until it is known, at most 5 seconds.
    private func stoppedByIOS(_ connection: NEVPNConnection) -> Bool {
        var started = false
        for _ in 0..<25 {
            switch connection.status {
            case .connected: return false
            case .connecting, .reasserting: started = true
            default: if started { return true }
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return !started
    }

    /// Turning Linker off lifts the kill switch and stops waiting to leave a
    /// Wi-Fi network: connect on demand goes off first, or iOS would bring
    /// the tunnel straight back.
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
/// itself when it drops (OnDemand), so apps get no internet around Linker.
/// The local network stays reachable (excludeLocalNetworks). Some of
/// Apple's own services (push notifications, cellular services such as
/// calls and SMS) still go around it, as iOS decides. Turning Linker off
/// lifts it, and so does a Wi-Fi network where Linker is off (WiFiOff).
enum KillSwitch {
    static let key = "killSwitch"

    static var on: Bool { UserDefaults.standard.bool(forKey: key) }

    static func set(_ on: Bool) async throws {
        UserDefaults.standard.set(on, forKey: key)
        try await OnDemand.settingsChanged()
    }
}

/// "Always on" (Settings): while Linker is on, iOS connects the tunnel again
/// by itself (OnDemand) when it drops and after the phone restarts. Unlike
/// the kill switch, which includes it, it does not send everything through
/// the tunnel: while the tunnel is down, apps go around it. Turning Linker
/// off stops it.
enum AlwaysOn {
    static let key = "alwaysOn"

    static var on: Bool { UserDefaults.standard.bool(forKey: key) }

    static func set(_ on: Bool) async throws {
        UserDefaults.standard.set(on, forKey: key)
        try await OnDemand.settingsChanged()
    }
}

/// What iOS does with the tunnel by itself (connect on demand), for "Always
/// on", the kill switch and the Wi-Fi networks where Linker is off. It is
/// "armed" (isOnDemandEnabled) from the moment Linker is turned on until it
/// is turned off, also while iOS keeps the tunnel off on such a network.
/// The rules stay in the configuration while Linker is off, so the widget
/// (Widgets/TunnelSwitch.swift) can arm them without knowing the settings.
enum OnDemand {
    /// Puts the settings into the VPN configuration; true when it changed
    /// (the caller saves it).
    static func apply(to manager: NETunnelProviderManager, armed: Bool) -> Bool {
        guard let proto = manager.protocolConfiguration as? NETunnelProviderProtocol else { return false }
        let rules = WiFiOff.rules(off: WiFiOff.names, alwaysOn: AlwaysOn.on, killSwitch: KillSwitch.on)
        let armed = armed && !rules.isEmpty
        if proto.includeAllNetworks == KillSwitch.on, proto.excludeLocalNetworks,
           manager.isOnDemandEnabled == armed, read(manager.onDemandRules ?? []) == rules {
            return false
        }
        proto.includeAllNetworks = KillSwitch.on
        proto.excludeLocalNetworks = true
        manager.protocolConfiguration = proto
        manager.onDemandRules = rules.isEmpty ? nil : rules.map(write)
        manager.isOnDemandEnabled = armed
        return true
    }

    private static func write(_ rule: WiFiOff.Rule) -> NEOnDemandRule {
        switch rule {
        case .disconnect(let names):
            let r = NEOnDemandRuleDisconnect()
            r.interfaceTypeMatch = .wiFi
            r.ssidMatch = names
            return r
        case .connect:
            let r = NEOnDemandRuleConnect()
            r.interfaceTypeMatch = .any
            return r
        }
    }

    /// The rules of a saved configuration; nil when Linker did not write them.
    private static func read(_ rules: [NEOnDemandRule]) -> [WiFiOff.Rule]? {
        var out: [WiFiOff.Rule] = []
        for r in rules {
            if r is NEOnDemandRuleConnect {
                out.append(.connect)
            } else if r is NEOnDemandRuleDisconnect, let names = r.ssidMatch {
                out.append(.disconnect(names))
            } else {
                return nil
            }
        }
        return out
    }

    /// Applies a changed setting to the saved configuration. While Linker is
    /// off it only waits there for the next start. While Linker is on it
    /// applies at once; the kill switch also reconnects the tunnel, since
    /// iOS reads includeAllNetworks when a connection starts.
    static func settingsChanged() async throws {
        guard let manager = try await saved() else { return }
        let up = isUp(manager)
        let waiting = !up && manager.isOnDemandEnabled
        let everything = (manager.protocolConfiguration as? NETunnelProviderProtocol)?.includeAllNetworks ?? false
        guard apply(to: manager, armed: up || waiting) else { return }
        try await manager.saveToPreferences()
        try await manager.loadFromPreferences()
        if up, everything != KillSwitch.on {
            manager.connection.stopVPNTunnel()
            try? await Task.sleep(for: .seconds(1))
            // With connect on demand iOS may already be reconnecting it.
            try? manager.connection.startVPNTunnel()
        } else if waiting, !manager.isOnDemandEnabled {
            // Always on went off, or the last network left the list: nothing
            // would bring Linker back.
            try manager.connection.startVPNTunnel()
        }
    }

    /// Whether Linker is on but iOS keeps the tunnel off for now, as on a
    /// Wi-Fi network of the list.
    static func waiting() async -> Bool {
        guard !WiFiOff.names.isEmpty, let manager = try? await saved() else { return false }
        return manager.isOnDemandEnabled && !isUp(manager)
    }

    private static func isUp(_ manager: NETunnelProviderManager) -> Bool {
        let status = manager.connection.status
        return status == .connected || status == .connecting || status == .reasserting
    }

    private static func saved() async throws -> NETunnelProviderManager? {
        try await NETunnelProviderManager.loadAllFromPreferences().first {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Shared.tunnelBundleID
        }
    }
}
