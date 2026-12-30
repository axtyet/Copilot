import AppIntents
import NetworkExtension

struct Shortcuts: AppShortcutsProvider {
    static let shortcutTileColor: ShortcutTileColor = .orange

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SwitchVPNIntent(),
            phrases: ["Switch \(.applicationName)", "\(\.$action) \(.applicationName) VPN"],
            shortTitle: "Switch VPN",
            systemImageName: "power")
        AppShortcut(
            intent: SetModeIntent(),
            phrases: ["Set \(.applicationName) mode", "Set \(.applicationName) to \(\.$mode)"],
            shortTitle: "Outbound Mode",
            systemImageName: "arrow.triangle.branch")
    }
}

enum VPNAction: String, AppEnum {
    case toggle, on, off

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Action"
    static let caseDisplayRepresentations: [VPNAction: DisplayRepresentation] = [
        .toggle: "Toggle", .on: "Turn On", .off: "Turn Off",
    ]
}

struct SwitchVPNIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch VPN"
    static let description = IntentDescription("Turns the VPN on or off.")

    @Parameter(
        title: "Action", default: .toggle,
        requestValueDialog: "\(String(localized: "Toggle the VPN, or turn it on or off?"))")
    var action: VPNAction

    static var parameterSummary: some ParameterSummary { Summary("\(\.$action) VPN") }

    func perform() async throws -> some IntentResult {
        try await VPNSwitch.set(action == .toggle ? nil : action == .on)
        return .result()
    }
}

/// The names of the Dart `Mode`, which the Core takes too.
enum OutboundMode: String, AppEnum {
    case rule, global, direct

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Outbound Mode"
    static let caseDisplayRepresentations: [OutboundMode: DisplayRepresentation] = [
        .rule: DisplayRepresentation(title: "Rule", image: .init(systemName: "arrow.triangle.branch")),
        .global: DisplayRepresentation(title: "Global", image: .init(systemName: "globe")),
        .direct: DisplayRepresentation(title: "Direct", image: .init(systemName: "arrow.up.right")),
    ]
}

struct SetModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Outbound Mode"
    static let description = IntentDescription("Switches between Rule, Global and Direct.")

    @Parameter(title: "Mode", requestValueDialog: "\(String(localized: "Which mode?"))")
    var mode: OutboundMode

    static var parameterSummary: some ParameterSummary { Summary("Set the outbound mode to \(\.$mode)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        try ModeWish.leave(mode.rawValue)
        if let vpn = try await VPNSwitch.saved(), await settled(vpn) == .connected {
            let reply = try await CorePlugin.ask(Shared.messageMode, vpn) as? [String: Any]
            if let error = reply?["error"] as? String {
                ModeWish.discard()
                throw CoreError(error)
            }
        }
        CorePlugin.current?.tellMode()
        return .result()
    }

    /// A tunnel on its way up may have looked for the mode already.
    private func settled(_ vpn: NETunnelProviderManager) async -> NEVPNStatus {
        for _ in 0..<200 where [.connecting, .reasserting, .disconnecting].contains(vpn.connection.status) {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return vpn.connection.status
    }
}
