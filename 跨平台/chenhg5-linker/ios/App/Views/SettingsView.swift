import SwiftUI

/// Settings: subscriptions first, as on Android; then appearance, the
/// guide, Always on, the kill switch, the Wi-Fi networks where Linker is
/// off, the Advanced pages and about.
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(OnboardingView.key) private var guide = ""
    @AppStorage(ThemeChoice.key) private var theme = ThemeChoice.system.rawValue
    @AppStorage(KillSwitch.key) private var killSwitch = false
    @State private var killSwitchError = ""
    @AppStorage(AlwaysOn.key) private var alwaysOn = false
    @State private var alwaysOnError = ""
    @State private var wifiOff = 0

    var body: some View {
        NavigationStack {
            Form {
                // What people come back for: update, add, see what is left.
                Section {
                    NavigationLink {
                        SubscriptionsView()
                    } label: {
                        subscriptionsLabel
                    }
                }
                .panelRows()

                Section {
                    LinkerSegmented(
                        options: ThemeChoice.allCases.map { SegmentOption(value: $0.rawValue, label: $0.name) },
                        selection: ThemeChoice(rawValue: theme)?.rawValue ?? ThemeChoice.system.rawValue
                    ) { theme = $0 }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(Words.ui("set.theme"))
                    .listRowInsets(EdgeInsets(top: Space.m, leading: Space.l, bottom: Space.m, trailing: Space.l))
                    AccentPicker(selection: model.accent) { model.setAccent($0) }
                        .disabled(model.status == nil)
                } header: {
                    Text(Words.ui("set.theme"))
                }
                .panelRows()

                Section {
                    // A row that opens the guide on Home, like the rows that
                    // open pages: icon, title and a chevron.
                    Button {
                        guide = "active"
                        model.tab = .home
                    } label: {
                        HStack {
                            SettingsLabel(Words.ui("onb.reopenButton"), icon: "map")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Palette.soft)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(guide == "active")
                } header: {
                    Text(Words.ui("onb.reopen"))
                } footer: {
                    Text(Words.ui("onb.reopenHint"))
                }
                .panelRows()

                // Always on (VPNController.swift, AlwaysOn); the kill switch
                // includes it.
                Section {
                    Toggle(isOn: Binding(get: { alwaysOn || killSwitch }, set: { on in
                        alwaysOn = on
                        alwaysOnError = ""
                        Task {
                            do {
                                try await AlwaysOn.set(on)
                            } catch {
                                alwaysOnError = Words.ui("phone.alwaysOn.error", ["err": error.localizedDescription])
                            }
                        }
                    })) {
                        SettingsLabel(Words.ui("phone.alwaysOn"), icon: "arrow.triangle.2.circlepath")
                    }
                    .disabled(killSwitch)
                } footer: {
                    if !alwaysOnError.isEmpty {
                        Text(alwaysOnError).foregroundStyle(Palette.warn)
                    } else {
                        Text(Words.ui(killSwitch ? "phone.alwaysOn.byKillSwitch" : "phone.alwaysOn.hint"))
                    }
                }
                .panelRows()

                // The kill switch (VPNController.swift, KillSwitch).
                Section {
                    Toggle(isOn: Binding(get: { killSwitch }, set: { on in
                        killSwitch = on
                        killSwitchError = ""
                        Task {
                            do {
                                try await KillSwitch.set(on)
                            } catch {
                                killSwitchError = Words.ui("phone.killSwitch.error", ["err": error.localizedDescription])
                            }
                        }
                    })) {
                        SettingsLabel(Words.ui("phone.killSwitch"), icon: "lock.shield")
                    }
                } footer: {
                    if killSwitchError.isEmpty {
                        Text(Words.ui("phone.killSwitch.hint"))
                    } else {
                        Text(killSwitchError).foregroundStyle(Palette.warn)
                    }
                }
                .panelRows()

                Section {
                    NavigationLink {
                        WiFiOffView()
                    } label: {
                        HStack {
                            SettingsLabel(Words.ui("phone.wifiOff"), icon: "wifi.slash")
                            Spacer(minLength: Space.s)
                            if wifiOff > 0 {
                                Text(verbatim: String(wifiOff)).foregroundStyle(Palette.muted)
                            }
                        }
                    }
                }
                .panelRows()
                .onAppear { wifiOff = WiFiOff.names.count }

                // The desktop's AI assistant page, as a row (docs/assistant.md).
                Section {
                    NavigationLink {
                        DataUsageView()
                    } label: {
                        SettingsLabel(Words.ui("nav.stats"), icon: "chart.bar")
                    }
                    NavigationLink {
                        LinkerCheckView()
                    } label: {
                        SettingsLabel(Words.ui("phone.check"), icon: "gauge.with.dots.needle.33percent")
                    }
                    NavigationLink {
                        AssistantView()
                    } label: {
                        SettingsLabel(Words.ui("ag.title"), icon: "sparkles")
                    }
                }
                .panelRows()

                // The desktop's Advanced pages (ui-standard.md §5.2, §5.5).
                Section {
                    NavigationLink {
                        RequestsView()
                    } label: {
                        SettingsLabel(Words.ui("nav.requests"), icon: "dot.radiowaves.left.and.right")
                    }
                    NavigationLink {
                        PolicyGroupsView()
                    } label: {
                        SettingsLabel(Words.ui("nav.policies"), icon: "square.3.layers.3d")
                    }
                    NavigationLink {
                        RulesView()
                    } label: {
                        SettingsLabel(Words.ui("nav.rules"), icon: "list.number")
                    }
                    NavigationLink {
                        ModulesView()
                    } label: {
                        SettingsLabel(Words.ui("mod.title"), icon: "puzzlepiece.extension")
                    }
                } header: {
                    Text(Words.ui("nav.advanced"))
                }
                .panelRows()

                Section {
                    // The app has its own version; the Linker core inside it
                    // is versioned with the desktop's.
                    LabeledContent(Words.ui("phone.appVersion"), value: AppVersion.text)
                    if let v = model.status?.version, !v.isEmpty {
                        LabeledContent(Words.ui("phone.coreVersion"), value: v)
                    }
                    LabeledContent(Words.ui("phone.lineCount"), value: "\(model.status?.nodes ?? 0)")
                    #if targetEnvironment(simulator)
                    LabeledContent("Simulator", value: "proxy on 127.0.0.1:\(Shared.simulatorProxyPort)")
                    #endif
                    Link(Words.ui("phone.source"), destination: URL(string: "https://github.com/chenhg5/linker")!)
                    ShareLink(Words.ui("phone.report"), item: ProblemReport(), preview: SharePreview(Words.ui("phone.report")))
                } header: {
                    Text(Words.ui("phone.about"))
                } footer: {
                    Text(Words.ui("phone.report.hint"))
                }
                .panelRows()
            }
            .linkerList()
            .contentMargins(.bottom, tabBarClearance, for: .scrollContent)
            .navigationTitle(Words.ui("nav.settings"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// The app's own version and build, as TestFlight shows them: "0.2.0 (12)".
enum AppVersion {
    static var text: String { text(Bundle.main.infoDictionary ?? [:]) }

    static func text(_ info: [String: Any]) -> String {
        let version = info["CFBundleShortVersionString"] as? String ?? ""
        guard let build = info["CFBundleVersion"] as? String, !build.isEmpty else { return version }
        return "\(version) (\(build))"
    }
}

/// A settings row: a monochrome symbol in the accent and a title, as the
/// desktop's sidebar (no colourful icon tiles).
extension SettingsView {
    /// Subscriptions, with how many need a look (a plan alert, or updates
    /// that keep failing), as the desktop's dot in the sidebar.
    fileprivate var subscriptionsLabel: some View {
        let n = model.subscriptionTroubles
        return HStack {
            SettingsLabel(Words.ui("nav.subscriptions"), icon: "dot.radiowaves.up.forward")
            Spacer(minLength: Space.s)
            if n > 0 {
                Badge(text: String(n), tone: .warn)
                    .accessibilityLabel(Words.ui("phone.subTrouble", ["n": String(n)]))
            }
        }
    }
}

private struct SettingsLabel: View {
    let title: String
    let icon: String

    init(_ title: String, icon: String) {
        self.title = title
        self.icon = icon
    }

    @Environment(\.linkerAccent) private var accent

    var body: some View {
        Label {
            Text(title).foregroundStyle(Palette.fg)
        } icon: {
            Image(systemName: icon)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(accent.ink)
        }
    }
}

/// The accent colours as swatches, each as it looks in the current mode,
/// with the chosen one ringed and named. Linker keeps the choice, so the
/// desktop app and the LAN web page show the same colour
/// (docs/appearance.md).
private struct AccentPicker: View {
    let selection: AccentChoice
    let pick: (AccentChoice) -> Void

    @Environment(\.isEnabled) private var enabled

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack {
                Text(Words.ui("set.accent")).foregroundStyle(Palette.fg)
                Spacer()
                Text(selection.name).foregroundStyle(Palette.muted)
            }
            HStack(spacing: Space.m) {
                ForEach(AccentChoice.allCases) { a in
                    Button {
                        pick(a)
                    } label: {
                        ZStack {
                            Circle().fill(a.color)
                            Circle().strokeBorder(Palette.line, lineWidth: 1)
                            if a == selection {
                                Image(systemName: "checkmark")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(a.onAccent)
                            }
                        }
                        .frame(width: 30, height: 30)
                        .padding(3)
                        .overlay {
                            if a == selection {
                                Circle().strokeBorder(a.color, lineWidth: 2)
                            }
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(a.name)
                    .accessibilityAddTraits(a == selection ? .isSelected : [])
                }
            }
            .opacity(enabled ? 1 : 0.5)
            .sensoryFeedback(.selection, trigger: selection)
        }
        .padding(.vertical, Space.xs)
    }
}
