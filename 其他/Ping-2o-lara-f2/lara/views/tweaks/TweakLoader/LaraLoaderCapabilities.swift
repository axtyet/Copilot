import SwiftUI
import TweakCore

struct LaraLoaderCapabilities: View {
    @ObservedObject var session: LoaderSession
    @ObservedObject private var mgr = laramgr.shared
    let copyIcons: (IconTheme) async throws -> String
    @State private var copying = false
    @State private var receipt: String?
    @State private var failure: String?

    private var selectionName: String {
        var name = cyCStringBuffer()
        cy_sbl_selected_name(&name, name.count)
        let selected = cyString(from: name)
        return selected.isEmpty ? "None" : selected
    }

    var body: some View {
        let host = session.host as? LaraTweakHost
        let linked = session.configuration.deviceThemeID != nil
        let broken = mgr.sbProc?.isBroken ?? false
        let ready = mgr.rcready && mgr.sbProc != nil && !broken
        Section {
            HStack(spacing: 10) {
                Circle()
                    .fill(ready ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(broken ? "SpringBoard session faulted" : ready ? "SpringBoard connected" : "SpringBoard unavailable")
                    .font(.body.weight(.semibold))
            }
            if mgr.sceneTransitioning || mgr.rcrunning {
                ProgressView("Reconnecting…")
            } else if broken {
                Text("Open Lara’s first tab (wrench icon), tap Respring, then Initialize RemoteCall before applying again.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if !ready {
                Text("Initialize SpringBoard RemoteCall on Lara’s first tab (wrench icon), then apply or reapply your configuration.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if host?.needsRecovery == true {
                Label("Rollback incomplete. Check the device and Lara’s log.", systemImage: "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.red)
            }
        }

        Section("Home Layout") {
            setting(.scale, "Home icon scale", range: "50–150%")
            setting(.columns, "Home columns", range: "3–6")
            setting(.hideLabels, "Home labels")
        }

        Section {
            effect("Gravity Lite", enabled: host?.gravity != nil)
            effect("Snow", enabled: host?.plugins.snow != nil)
            effect("IconBounce", enabled: host?.plugins.lift != nil)
            effect("Cylinder (static)", enabled: host?.plugins.cylinder != nil)
        } header: {
            Text("Device Effects")
        } footer: {
            Text("IconBounce runs continuously on Home. Cylinder curves icons on each page. Gravity maps drop and tilt to force and angle.")
        }

        Section {
            let theme = session.configuration.icons
            LabeledContent(theme.name, value: "\(theme.images.count) icons")
            if let receipt {
                Label(receipt, systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
            } else if copying {
                ProgressView("Copying icons…")
            } else if !linked && !session.applying {
                Button {
                    copying = true
                    failure = nil
                    Task {
                        defer { copying = false }
                        do { receipt = try await copyIcons(theme) }
                        catch { failure = error.localizedDescription }
                    }
                } label: {
                    Label("Copy and select theme", systemImage: "square.on.square")
                        .frame(minHeight: 44, alignment: .leading)
                }
            }
            LabeledContent("Selected theme", value: selectionName)
            if let host {
                if host.status[.theme] == .editedElsewhere {
                    Text("Manual SnowBoard Lite change kept.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Button {
                    failure = nil
                    Task {
                        do {
                            let selection = host.selectedTheme
                            guard linked || selection != nil else { throw LoaderError("Select a theme first.") }
                            try await session.update { $0.deviceThemeID = linked ? nil : selection }
                        } catch { failure = error.localizedDescription }
                    }
                } label: {
                    if session.applying {
                        ProgressView("Updating icons…")
                    } else {
                        Label(linked ? "Stop managing theme" : "Apply selected theme",
                              systemImage: linked ? "stop.circle" : "checkmark.circle")
                            .frame(minHeight: 44, alignment: .leading)
                    }
                }
                .disabled(copying || session.applying || !ready || (!linked && host.selectedTheme == nil))
            }
            if let failure {
                Text(failure)
                    .font(.subheadline)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("SnowBoard Lite")
        } footer: {
            Text("Copy selects a local theme. Stop restores stock icons while the loader manages the selection.")
        }

        Section("Preview Only") {
            Text("Tap-triggered bounce, swipe transitions, corners, icon tint, grayscale, compact spacing, and wallpaper.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func effect(_ name: String, enabled: Bool) -> some View {
        let host = session.host as? LaraTweakHost
        let unknown = host?.needsRecovery == true || (enabled && host?.confirmed != true)
        return LabeledContent(name) {
            Text(unknown ? "Unconfirmed" : enabled ? "On" : "Off")
                .font(.subheadline.weight(enabled || unknown ? .semibold : .regular))
                .foregroundStyle(unknown ? Color.orange : enabled ? Color.green : Color.secondary)
        }
    }

    private func setting(_ key: LaraTweakHost.Preference, _ title: String, range: String = "") -> some View {
        let host = session.host as? LaraTweakHost
        let value: String
        let active: Bool
        switch host?.status[key] ?? .inactive {
        case .saved(let number) where host?.confirmed == true:
            active = true
            switch key {
            case .scale: value = "\(number.intValue)% applied"
            case .columns: value = "\(number.intValue) applied"
            case .hideLabels: value = number.boolValue ? "Hidden" : "Default"
            case .theme: value = "Applied"
            }
        case .saved: value = "Unconfirmed"; active = true
        case .inactive: value = "Unchanged"; active = false
        case .outsideRange: value = "Preview only (\(range))"; active = false
        case .editedElsewhere: value = "Manual edit kept"; active = false
        }
        return LabeledContent(title) {
            Text(value)
                .font(.subheadline.weight(active ? .semibold : .regular))
                .foregroundStyle(active ? .primary : .secondary)
        }
    }
}
