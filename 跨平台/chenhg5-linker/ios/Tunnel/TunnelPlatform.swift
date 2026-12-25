import Foundation
import Linkerkit
import Network
import NetworkExtension

/// What the core asks of iOS (Linkerkit's Platform): the tunnel interface
/// and the default network. Android-only parts answer "no".
final class TunnelPlatform: NSObject, LinkerkitPlatformProtocol {
    private weak var provider: NEPacketTunnelProvider?
    private var monitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "dev.linker.ios.tunnel.path")

    init(provider: NEPacketTunnelProvider) {
        self.provider = provider
    }

    // MARK: Tunnel interface

    /// TunOptions from Linkerkit (see docs/ios-plan.md §3.1).
    private struct TunOptions: Decodable {
        var mtu: Int?
        var inet4_address: [String]?
        var inet6_address: [String]?
        var auto_route: Bool?
        var inet4_routes: [String]?
        var inet6_routes: [String]?
        var inet4_route_excludes: [String]?
        var inet6_route_excludes: [String]?
        var dns_servers: [String]?
    }

    func openTun(_ optionsJSON: String?, ret0_: UnsafeMutablePointer<Int32>?) throws {
        guard let provider else { throw TunnelError("the tunnel provider is gone") }
        let options = try JSONDecoder().decode(TunOptions.self, from: Data((optionsJSON ?? "{}").utf8))
        let settings = Self.networkSettings(options)

        let done = DispatchSemaphore(value: 0)
        var applyError: Error?
        provider.setTunnelNetworkSettings(settings) { error in
            applyError = error
            done.signal()
        }
        done.wait()
        if let applyError { throw applyError }

        var fd = provider.packetFlow.value(forKeyPath: "socket.fileDescriptor") as? Int32 ?? -1
        if fd < 0 {
            fd = LinkerkitUtunFileDescriptor()
        }
        if fd < 0 {
            throw TunnelError("no utun file descriptor")
        }
        ret0_?.pointee = fd
    }

    private static func networkSettings(_ o: TunOptions) -> NEPacketTunnelNetworkSettings {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        if let mtu = o.mtu, mtu > 0 {
            settings.mtu = NSNumber(value: mtu)
        }
        let autoRoute = o.auto_route ?? false

        let v4 = (o.inet4_address ?? []).compactMap(Prefix.init)
        if !v4.isEmpty {
            let ipv4 = NEIPv4Settings(addresses: v4.map(\.address), subnetMasks: v4.map(\.ipv4Mask))
            if autoRoute {
                let routes = (o.inet4_routes ?? []).compactMap(Prefix.init)
                ipv4.includedRoutes = routes.isEmpty
                    ? [NEIPv4Route.default()]
                    : routes.map { NEIPv4Route(destinationAddress: $0.address, subnetMask: $0.ipv4Mask) }
                ipv4.excludedRoutes = (o.inet4_route_excludes ?? []).compactMap(Prefix.init)
                    .map { NEIPv4Route(destinationAddress: $0.address, subnetMask: $0.ipv4Mask) }
            }
            settings.ipv4Settings = ipv4
        }

        let v6 = (o.inet6_address ?? []).compactMap(Prefix.init)
        if !v6.isEmpty {
            let ipv6 = NEIPv6Settings(addresses: v6.map(\.address), networkPrefixLengths: v6.map { NSNumber(value: $0.bits) })
            if autoRoute {
                let routes = (o.inet6_routes ?? []).compactMap(Prefix.init)
                ipv6.includedRoutes = routes.isEmpty
                    ? [NEIPv6Route.default()]
                    : routes.map { NEIPv6Route(destinationAddress: $0.address, networkPrefixLength: NSNumber(value: $0.bits)) }
                ipv6.excludedRoutes = (o.inet6_route_excludes ?? []).compactMap(Prefix.init)
                    .map { NEIPv6Route(destinationAddress: $0.address, networkPrefixLength: NSNumber(value: $0.bits)) }
            }
            settings.ipv6Settings = ipv6
        }

        if let dns = o.dns_servers, !dns.isEmpty {
            let dnsSettings = NEDNSSettings(servers: dns)
            // Every name: the core answers DNS (it hijacks the queries).
            dnsSettings.matchDomains = [""]
            settings.dnsSettings = dnsSettings
        }
        return settings
    }

    // MARK: Default network

    func startDefaultInterfaceMonitor(_ l: LinkerkitInterfaceListenerProtocol?) throws {
        guard let l else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            guard path.status == .satisfied,
                  let iface = path.availableInterfaces.first(where: { !$0.name.hasPrefix("utun") && !$0.name.hasPrefix("ipsec") })
            else {
                l.updateDefaultInterface("", expensive: false, constrained: false)
                return
            }
            l.updateDefaultInterface(iface.name, expensive: path.isExpensive, constrained: path.isConstrained)
        }
        monitor.start(queue: monitorQueue)
        self.monitor = monitor
    }

    func closeDefaultInterfaceMonitor(_ l: LinkerkitInterfaceListenerProtocol?) throws {
        stopMonitor()
    }

    func stopMonitor() {
        monitor?.cancel()
        monitor = nil
    }

    // MARK: Small answers

    func includeAllNetworks() -> Bool {
        (provider?.protocolConfiguration as? NETunnelProviderProtocol)?.includeAllNetworks ?? false
    }

    /// Reading the Wi-Fi name needs Location access and an entitlement;
    /// not yet (network policies by SSID come in v0.2).
    func wiFiJSON() -> String { "" }

    /// The extension's own sockets never enter its tunnel on iOS.
    func protectsSockets() -> Bool { false }
    func protect(_ fd: Int32) throws {}

    /// iOS does not say which app a connection belongs to.
    func findsConnectionOwners() -> Bool { false }
    /// gomobile returns a non-optional string here, so Swift sees the
    /// error as a pointer rather than `throws`.
    func connectionOwnerJSON(_ ipProtocol: Int32, srcAddr: String?, srcPort: Int32, dstAddr: String?, dstPort: Int32, error: NSErrorPointer) -> String {
        error?.pointee = TunnelError("not supported on iOS") as NSError
        return ""
    }
}

/// An address with a prefix length, e.g. 172.19.0.1/30.
private struct Prefix {
    let address: String
    let bits: Int

    init?(_ s: String) {
        let parts = s.split(separator: "/", maxSplits: 1)
        guard parts.count == 2, let bits = Int(parts[1]) else { return nil }
        address = String(parts[0])
        self.bits = bits
    }

    /// The IPv4 netmask for bits, e.g. 255.255.255.252 for 30.
    var ipv4Mask: String {
        let b = max(0, min(32, bits))
        let mask: UInt32 = b == 0 ? 0 : ~UInt32(0) << UInt32(32 - b)
        return [24, 16, 8, 0].map { String((mask >> UInt32($0)) & 0xff) }.joined(separator: ".")
    }
}

struct TunnelError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
