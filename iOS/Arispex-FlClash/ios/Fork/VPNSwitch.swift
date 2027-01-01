import Foundation
@preconcurrency import NetworkExtension

/// `TunnelSwitch`, with an outcome a shortcut can tell.
@available(iOS 16, *)
@MainActor
enum VPNSwitch {
  /// Without `on`, the other of what it is.
  static func set(_ on: Bool?) async throws {
    let tunnel = await TunnelSwitch.load()
    guard tunnel.state != .notSetUp else {
      throw VPNSwitchError.notSetUp
    }
    let turnsOn = on ?? (tunnel.state == .off)
    if turnsOn, tunnel.state == .on {
      return
    }
    try await tunnel.turn(on: turnsOn)
    if turnsOn {
      try await started()
    }
  }

  static func connection() async -> NETunnelProviderSession? {
    let saved = try? await NETunnelProviderManager.loadAllFromPreferences().first
    return saved?.connection as? NETunnelProviderSession
  }

  /// Waits until the connection rests, for 20 seconds at most.
  static func settled(_ connection: NEVPNConnection) async -> NEVPNStatus {
    for _ in 0..<200
    where [.connecting, .reasserting, .disconnecting].contains(connection.status) {
      try? await Task.sleep(nanoseconds: 100_000_000)
    }
    return connection.status
  }

  private static func started() async throws {
    guard let connection = await connection() else {
      return
    }
    // The system takes a moment to begin.
    for _ in 0..<20 where [.disconnected, .invalid].contains(connection.status) {
      try? await Task.sleep(nanoseconds: 100_000_000)
    }
    if await settled(connection) == .disconnected {
      throw VPNSwitchError.failed(await lastError(connection))
    }
  }

  private static func lastError(_ connection: NEVPNConnection) async -> String {
    await withCheckedContinuation { continuation in
      connection.fetchLastDisconnectError {
        continuation.resume(returning: $0?.localizedDescription ?? "")
      }
    }
  }
}

@available(iOS 16, *)
enum VPNSwitchError: Error, CustomLocalizedStringResourceConvertible {
  case notSetUp
  case failed(String)

  /// Put into words here: Shortcuts, in a process of its own, does not find the table.
  var localizedStringResource: LocalizedStringResource { "\(text)" }

  private var text: String {
    switch self {
    case .notSetUp:
      String(localized: "Start the VPN in SwiftFlClash once first.", table: "VPNSwitch")
    case .failed(let reason):
      String(localized: "The VPN did not start: \(reason)", table: "VPNSwitch")
    }
  }
}
