import Darwin
import Foundation

/// Reaching the loopback peer (`10.7.0.1`) through a utun.
///
/// A loopback VPN (the built-in FPSyncTunnel or an external LocalDevVPN) parks
/// the peer on a point-to-point utun and reflects packets sent to it back to
/// this device. With LocalDevVPN 1.3's defaults (tunnel `10.7.1.1/32`, peer
/// `10.7.0.1/32`) iOS 15/16's configd also installs a global gateway route for
/// the peer through the Wi-Fi router, so an unbound socket leaves via Wi-Fi and
/// never reaches the tunnel. Binding the socket to the utun (`IP_BOUND_IF`)
/// picks the ifscope tunnel route instead.
enum LoopbackRoute {
    struct Interface {
        let name: String
        let index: UInt32
        let address: String
    }

    private static let cacheLock = NSLock()
    private static var cachedIndex: UInt32?
    private static var cacheDate = Date.distantPast
    private static let cacheTTL: TimeInterval = 5

    /// Every `utun*` interface that currently carries an IPv4 address.
    static func utunInterfaces() -> [Interface] {
        var result: [Interface] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let pointer = cursor {
            let entry = pointer.pointee
            defer { cursor = entry.ifa_next }
            guard let addr = entry.ifa_addr,
                  addr.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let name = String(cString: entry.ifa_name)
            guard name.hasPrefix("utun") else { continue }
            guard entry.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var sin = sockaddr_in()
            withUnsafeMutableBytes(of: &sin) { dst in
                let length = min(Int(addr.pointee.sa_len), dst.count)
                dst.copyBytes(from: UnsafeRawBufferPointer(start: UnsafeRawPointer(addr), count: length))
            }
            var raw = sin.sin_addr
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &raw, &text, socklen_t(text.count)) != nil else { continue }
            let index = if_nametoindex(name)
            guard index != 0 else { continue }
            result.append(Interface(name: name, index: index, address: String(cString: text)))
        }
        return result
    }

    @discardableResult
    static func bind(fd: Int32, to interface: Interface) -> Bool {
        var index = interface.index
        return setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index,
                          socklen_t(MemoryLayout<UInt32>.size)) == 0
    }

    /// The utun that reached the peer last time, if it is still up.
    static func preferredInterface() -> Interface? {
        cacheLock.lock()
        let index = cachedIndex
        let date = cacheDate
        cacheLock.unlock()
        guard let cached = index, Date().timeIntervalSince(date) < cacheTTL else { return nil }
        return utunInterfaces().first { $0.index == cached }
    }

    static func remember(_ interface: Interface) {
        cacheLock.lock()
        cachedIndex = interface.index
        cacheDate = Date()
        cacheLock.unlock()
    }

    private static func makeSocket(boundTo interface: Interface?) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        if let interface, !bind(fd: fd, to: interface) {
            close(fd)
            return nil
        }
        return fd
    }

    /// Non-blocking TCP connect with a poll timeout. The descriptor's flags
    /// are restored afterwards.
    static func connectIPv4(fd: Int32, host: String, port: UInt16, timeout: TimeInterval) -> Bool {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return false }
        let flags = fcntl(fd, F_GETFL, 0)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return false }
        defer { _ = fcntl(fd, F_SETFL, flags) }
        let result = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sock in
                Darwin.connect(fd, sock, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let ready = poll(&descriptor, 1, Int32(max(1, timeout * 1000)))
        guard ready > 0 else { return false }
        var soError: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        _ = getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &length)
        return soError == 0
    }

    /// Opens a connected TCP socket to `host:port`: the utun that worked
    /// before, then an unbound socket, then a socket bound to each utun.
    /// Returns the connected descriptor and the interface used (nil when
    /// unbound).
    static func openConnection(host: String, port: UInt16,
                               timeout: TimeInterval) -> (fd: Int32, interface: Interface?)? {
        var tried = Set<UInt32>()
        if let preferred = preferredInterface() {
            tried.insert(preferred.index)
            if let fd = makeSocket(boundTo: preferred) {
                if connectIPv4(fd: fd, host: host, port: port, timeout: timeout) {
                    remember(preferred)
                    return (fd, preferred)
                }
                close(fd)
            }
        }
        if tried.isEmpty, let fd = makeSocket(boundTo: nil) {
            if connectIPv4(fd: fd, host: host, port: port, timeout: timeout) {
                return (fd, nil)
            }
            close(fd)
        }
        for interface in utunInterfaces() where !tried.contains(interface.index) {
            tried.insert(interface.index)
            guard let fd = makeSocket(boundTo: interface) else { continue }
            if connectIPv4(fd: fd, host: host, port: port, timeout: timeout) {
                remember(interface)
                return (fd, interface)
            }
            close(fd)
        }
        return nil
    }
}
