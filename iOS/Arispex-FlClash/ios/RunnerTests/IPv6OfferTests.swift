import Testing

@MainActor
struct IPv6OfferTests {
  private func network(refuses: Bool?) -> TunnelNetwork {
    TunnelNetwork(
      addresses: ["198.18.0.1/30", "fdfe::1/126"], dns: ["198.18.0.2", "fdfe::2"],
      routes: ["0.0.0.0/0", "::/0"], mtu: 4064, httpProxy: nil, refuseIpv6: refuses)
  }

  /// What the system is given, in order.
  private final class Given {
    var addresses: [[String]] = []
  }

  private func offer(to given: Given) -> IPv6Offer {
    IPv6Offer { network, _ in given.addresses.append(network.addresses) }
  }

  @Test func theNetworkWithoutIPv6HasNoneOfItsParts() {
    let network = network(refuses: true).withoutIPv6

    #expect(network.addresses == ["198.18.0.1/30"])
    #expect(network.dns == ["198.18.0.2"])
    #expect(network.routes == ["0.0.0.0/0"])
  }

  @Test func ipv6ThatIsToBeRefusedIsNotOffered() async throws {
    let given = Given()
    try await offer(to: given).setUp(network(refuses: true), port: 0)

    #expect(given.addresses == [["198.18.0.1/30"]])
  }

  @Test func ipv6TheCoreHasOffIsNotOffered() async throws {
    let given = Given()
    let offer = offer(to: given)
    offer.coreHasIPv6 = false
    try await offer.setUp(network(refuses: nil), port: 0)

    #expect(given.addresses == [["198.18.0.1/30"]])
  }
}
