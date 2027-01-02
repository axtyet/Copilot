import Darwin
import Foundation
import Network
import os

private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "FlClash", category: "ipv6")

/// Gives the system the network of a run, with its IPv6 only while that leads somewhere: apps try IPv6
/// wherever there is some, and a few never go on over IPv4 once it is refused.
@MainActor
final class IPv6Offer {
  typealias Setter = @MainActor (_ network: TunnelNetwork, _ port: Int) async throws -> Void

  var coreHasIPv6 = true {
    didSet { refresh() }
  }

  private let set: Setter
  private let paths = NWPathMonitor(prohibitedInterfaceTypes: [.other, .loopback])
  private var onFirstPath: CheckedContinuation<Void, Never>?
  private var isRouted = false
  private var isOffered = false
  private var latest: (network: TunnelNetwork, port: Int)?
  private var last: Task<Void, Error>?

  init(_ set: @escaping Setter) {
    self.set = set
  }

  func setUp(_ network: TunnelNetwork, port: Int) async throws {
    if paths.pathUpdateHandler == nil {
      await watch()
    }
    latest = (network, port)
    try await apply()
  }

  private func watch() async {
    await withCheckedContinuation { first in
      onFirstPath = first
      paths.pathUpdateHandler = { [weak self] path in
        MainActor.assumeIsolated { self?.follow(path) }
      }
      paths.start(queue: .main)
    }
  }

  private func follow(_ path: NWPath) {
    let uplink = path.availableInterfaces.first { $0.type != .other }
    if path.status == .satisfied, let uplink {
      isRouted = routesIPv6(through: uplink.index)
      refresh()
    }
    onFirstPath?.resume()
    onFirstPath = nil
  }

  private func refresh() {
    guard let latest, latest.network.takesIPv6, isOffered != (coreHasIPv6 && isRouted) else {
      return
    }
    Task {
      do {
        try await apply()
      } catch {
        log.error("network settings: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  /// One after the other, each with what holds by then.
  private func apply() async throws {
    let task = Task { [previous = last] in
      _ = await previous?.result
      guard let latest else {
        return
      }
      isOffered = coreHasIPv6 && isRouted
      let isWhole = isOffered && latest.network.takesIPv6
      try await set(isWhole ? latest.network : latest.network.withoutIPv6, latest.port)
    }
    last = task
    try await task.value
  }
}

extension TunnelNetwork {
  /// Upstream has the tunnel take the IPv6 it does not want, to refuse it.
  var takesIPv6: Bool {
    refuseIpv6 != true && addresses.contains { $0.contains(":") }
  }

  var withoutIPv6: TunnelNetwork {
    let isIPv4 = { (text: String) in !text.contains(":") }
    return TunnelNetwork(
      addresses: addresses.filter(isIPv4), dns: dns.filter(isIPv4), routes: routes.filter(isIPv4),
      mtu: mtu, httpProxy: httpProxy)
  }
}

/// Connecting a UDP socket only looks the route up. A network may hand out local addresses and have none.
private func routesIPv6(through interface: Int) -> Bool {
  let socket = socket(AF_INET6, SOCK_DGRAM, 0)
  guard socket >= 0 else {
    return false
  }
  defer { close(socket) }
  var index = UInt32(interface)
  let size = socklen_t(MemoryLayout.size(ofValue: index))
  guard setsockopt(socket, IPPROTO_IPV6, IPV6_BOUND_IF, &index, size) == 0 else {
    return false
  }
  var target = sockaddr_in6()
  target.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
  target.sin6_family = sa_family_t(AF_INET6)
  target.sin6_port = in_port_t(443).bigEndian
  inet_pton(AF_INET6, "2606:4700:4700::1111", &target.sin6_addr)
  return withUnsafePointer(to: &target) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) == 0
    }
  }
}
