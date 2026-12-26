import AppIntents
import NetworkExtension
import SwiftUI
import WidgetKit

@main
struct Controls: WidgetBundle {
    var body: some Widget { VPNControl() }
}

struct VPNControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "vpn", provider: Provider()) { isOn in
            ControlWidgetToggle("SwiftFlClash", isOn: isOn, action: SetVPNIntent()) { isOn in
                Label(isOn ? "On" : "Off", image: "Logo")
            }
            .tint(.orange)
        }
        .displayName("SwiftFlClash")
        .description("Turns the VPN on or off.")
    }

    struct Provider: ControlValueProvider {
        let previewValue = false

        func currentValue() async throws -> Bool {
            switch try await savedVPN()?.connection.status {
            case .connecting, .connected, .reasserting: return true
            default: return false
            }
        }
    }
}

struct SetVPNIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Set VPN"
    static let isDiscoverable = false

    @Parameter(title: "On")
    var value: Bool

    func perform() async throws -> some IntentResult {
        guard let vpn = try await savedVPN() else { throw ControlError.notSetUp }
        if value {
            try await start(vpn)
            if vpn.onDemandRules?.isEmpty == false { try? await setOnDemand(vpn, true) }
        } else {
            try await setOnDemand(vpn, false)
            vpn.connection.stopVPNTunnel()
        }
        return .result()
    }

    private func setOnDemand(_ vpn: NETunnelProviderManager, _ on: Bool) async throws {
        guard vpn.isOnDemandEnabled != on else { return }
        vpn.isOnDemandEnabled = on
        try await vpn.saveToPreferences()
    }

    /// Waits for the outcome, so that a tunnel that fails to start turns the toggle back off.
    private func start(_ vpn: NETunnelProviderManager) async throws {
        if !vpn.isEnabled {
            vpn.isEnabled = true
            try await vpn.saveToPreferences()
            try await vpn.loadFromPreferences()
        }
        let connection = vpn.connection
        if connection.status == .connected { return }
        try connection.startVPNTunnel()
        var began = false
        for _ in 0..<200 {
            try await Task.sleep(for: .milliseconds(100))
            switch connection.status {
            case .connected: return
            case .connecting: began = true
            case .disconnected where began: throw ControlError.failed(await lastError(connection))
            default: break
            }
        }
    }

    private func lastError(_ connection: NEVPNConnection) async -> String {
        await withCheckedContinuation { continuation in
            connection.fetchLastDisconnectError { continuation.resume(returning: $0?.localizedDescription ?? "") }
        }
    }
}

enum ControlError: Error, CustomLocalizedStringResourceConvertible {
    case notSetUp
    case failed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notSetUp: "Start the VPN in SwiftFlClash once first."
        case .failed(let reason): "The VPN did not start: \(reason)"
        }
    }
}

/// What the app saved, with the options the tunnel starts with. The system asks for consent to a first one, in the app.
private func savedVPN() async throws -> NETunnelProviderManager? {
    try await NETunnelProviderManager.loadAllFromPreferences().first
}
