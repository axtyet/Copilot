import Foundation
import Network

struct Uplink {
    let name: String
    let gateways: Set<String>
    let routesIPv6: Bool

    init?(_ path: Network.NWPath) {
        guard path.status == .satisfied, let interface = path.availableInterfaces.first(where: { $0.type != .other })
        else { return nil }
        name = interface.name
        gateways = Set(path.gateways.map { "\($0)" })
        routesIPv6 = Self.routesIPv6(through: interface.index)
    }

    static func monitor() -> NWPathMonitor {
        NWPathMonitor(prohibitedInterfaceTypes: [.other, .loopback])
    }

    static func current() async -> Uplink? {
        let monitor = monitor()
        defer { monitor.cancel() }
        let uplinks = AsyncStream { found in
            monitor.pathUpdateHandler = { found.yield(Uplink($0)) }
            monitor.start(queue: DispatchQueue(label: "tunnel.uplink"))
        }
        for await uplink in uplinks { return uplink }
        return nil
    }

    /// Two Wi-Fi networks share an interface, and one network's gateways may arrive one by one.
    func replaces(_ last: Uplink) -> Bool {
        name != last.name || (!gateways.isEmpty && !last.gateways.isEmpty && gateways.isDisjoint(with: last.gateways))
    }

    /// Connecting a UDP socket only looks the route up. A network may hand out local addresses and have none.
    private static func routesIPv6(through interface: Int) -> Bool {
        let fd = socket(AF_INET6, SOCK_DGRAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var index = UInt32(interface)
        guard setsockopt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, &index, socklen_t(MemoryLayout.size(ofValue: index))) == 0
        else { return false }
        var target = sockaddr_in6()
        target.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        target.sin6_family = sa_family_t(AF_INET6)
        target.sin6_port = UInt16(443).bigEndian
        inet_pton(AF_INET6, "2606:4700:4700::1111", &target.sin6_addr)
        return withUnsafePointer(to: &target) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) == 0
            }
        }
    }
}
