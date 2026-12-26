import Darwin

/// Asks the heap for the pages it has freed. Before iOS 27 it keeps them, and they count toward the tunnel's limit.
final class HeapRelief {
    private static let least: UInt64 = 16 << 20
    private static let everySamples = 20

    private var samples = 0

    func sample(_ footprint: UInt64) {
        if #available(iOS 27, *) { return }
        samples += 1
        guard samples % Self.everySamples == 0, footprint >= Self.least else { return }
        malloc_zone_pressure_relief(nil, 0)
    }
}
