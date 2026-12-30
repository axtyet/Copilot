import AppIntents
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
            VPNSwitch.isOn(try await VPNSwitch.saved())
        }
    }
}

struct SetVPNIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Set VPN"
    static let isDiscoverable = false

    @Parameter(title: "On")
    var value: Bool

    func perform() async throws -> some IntentResult {
        try await VPNSwitch.set(value)
        return .result()
    }
}
