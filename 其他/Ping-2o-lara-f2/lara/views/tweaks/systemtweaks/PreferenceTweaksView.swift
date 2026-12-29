//
//  PreferenceTweaksView.swift
//  lara
//
//  Generic grouped toggle screen shared by System Tweaks and Camera Tweaks.
//

import SwiftUI

struct PreferenceTweaksView: View {
    @ObservedObject var mgr: laramgr
    let groupOrder: [String]
    let navigationTitle: String
    let intro: String
    let respringOnApply: Bool

    @StateObject private var model: PreferenceTweaksModel
    @State private var query = ""
    @State private var expanded: Set<String> = []
    @State private var confirmRestore = false

    init(
        mgr: laramgr,
        catalog: [PreferenceTweak],
        domains: Set<PrefDomain>,
        groupOrder: [String],
        navigationTitle: String,
        intro: String,
        respringOnApply: Bool,
        initiallyExpandedGroups: Set<String> = []
    ) {
        self.mgr = mgr
        self.groupOrder = groupOrder
        self.navigationTitle = navigationTitle
        self.intro = intro
        self.respringOnApply = respringOnApply
        _model = StateObject(wrappedValue: PreferenceTweaksModel(catalog: catalog, domains: domains, mgr: mgr))
        _expanded = State(initialValue: initiallyExpandedGroups)
    }

    private var canWrite: Bool {
        mgr.sbxready || mgr.vfsready
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var visibleGroups: [String] {
        let active = Set(model.groups)
        let ordered = groupOrder.filter { active.contains($0) }
        let extras = model.groups.filter { !groupOrder.contains($0) }
        return ordered + extras
    }

    private var results: [(group: String, tweaks: [PreferenceTweak])] {
        let term = trimmedQuery
        return visibleGroups.compactMap { group in
            let all = model.tweaks(in: group)
            let hits: [PreferenceTweak]
            if term.isEmpty || group.localizedCaseInsensitiveContains(term) {
                hits = all
            } else {
                hits = all.filter {
                    $0.title.localizedCaseInsensitiveContains(term)
                        || $0.detail.localizedCaseInsensitiveContains(term)
                        || $0.key.localizedCaseInsensitiveContains(term)
                }
            }
            return hits.isEmpty ? nil : (group, hits)
        }
    }

    var body: some View {
        List {
            Section {
                Text(intro)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if !canWrite {
                Section {
                    Label(
                        "Run the exploit and initialize VFS or Sandbox escape first.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.footnote)
                    .foregroundColor(.orange)
                }
            }

            if model.busy || (model.loading && !model.loaded) {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(model.busy ? "Writing preferences…" : "Reading preferences…")
                            .foregroundColor(.secondary)
                    }
                }
            }

            if !trimmedQuery.isEmpty && results.isEmpty && !model.loading {
                Section {
                    Text("No matching tweaks.")
                        .foregroundColor(.secondary)
                }
            }

            ForEach(results, id: \.group) { entry in
                Section {
                    DisclosureGroup(isExpanded: expandedBinding(for: entry.group)) {
                        ForEach(entry.tweaks) { tweak in
                            row(for: tweak)
                        }
                    } label: {
                        HStack {
                            Label(entry.group, systemImage: icon(for: entry.group))
                                .font(.headline)
                            Spacer()
                            if trimmedQuery.isEmpty {
                                Text("\(entry.tweaks.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                } footer: {
                    if let footer = footerText(for: entry.group) {
                        Text(footer)
                    }
                }
            }

            if model.hasBackup {
                Section {
                    Button(role: .destructive) {
                        confirmRestore = true
                    } label: {
                        Label("Restore Original Preferences", systemImage: "arrow.uturn.backward")
                    }
                    .disabled(model.busy || !canWrite)
                } footer: {
                    Text("Restores the values captured the first time these keys were changed. Backups are saved in Documents/LaraPreferenceBackups.")
                }
            }
        }
        .navigationTitle(navigationTitle)
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search tweaks"
        )
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if model.busy {
                    ProgressView()
                } else {
                    Button("Apply") {
                        model.apply(respringOnApply: respringOnApply)
                    }
                    .fontWeight(.semibold)
                    .disabled(!canWrite || !model.isDirty)
                }
            }
        }
        .onAppear {
            if canWrite {
                model.load()
            }
        }
        .onChange(of: mgr.sbxready) { ready in
            if ready || mgr.vfsready {
                model.load(force: true)
            }
        }
        .onChange(of: mgr.vfsready) { ready in
            if ready || mgr.sbxready {
                model.load(force: true)
            }
        }
        .alert("Preference Tweaks", isPresented: $model.showResult) {
            if model.resultNeedsReboot {
                Button("OK", role: .cancel) {}
            } else if model.resultWantsRespring {
                Button("Respring") {
                    mgr.respring()
                }
                Button("Later", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: {
            Text(model.status ?? "")
        }
        .alert("Restore original preferences?", isPresented: $confirmRestore) {
            Button("Cancel", role: .cancel) {}
            Button("Restore", role: .destructive) {
                model.restore()
            }
        } message: {
            Text("This writes back the original values for every key changed on this screen. Respring or reboot after restoring to apply the change.")
        }
    }

    @ViewBuilder
    private func tweakLabel(_ tweak: PreferenceTweak) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(tweak.title)
            Text(tweak.detail)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let note = tweak.note {
                Text(note)
                    .font(.caption2)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func row(for tweak: PreferenceTweak) -> some View {
        if let spec = tweak.slider {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: model.binding(for: tweak)) {
                    tweakLabel(tweak)
                }
                if model.state[tweak.id] == true {
                    HStack(spacing: 10) {
                        Slider(
                            value: model.sliderBinding(for: tweak),
                            in: spec.minValue...spec.maxValue,
                            step: spec.step
                        )
                        Text(sliderValueText(for: tweak, value: model.sliderValues[tweak.id] ?? spec.defaultValue))
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.secondary)
                            .frame(width: 92, alignment: .trailing)
                    }
                }
            }
            .disabled(!canWrite || model.busy)
        } else {
            Toggle(isOn: model.binding(for: tweak)) {
                tweakLabel(tweak)
            }
            .disabled(!canWrite || model.busy)
        }
    }

    private func sliderValueText(for tweak: PreferenceTweak, value: Double) -> String {
        if tweak.key == "UIAnimationDragCoefficient" {
            if abs(value - 1.0) < 0.005 {
                return "1.00 (stock)"
            }
            if value < 1.0 {
                return String(format: "%.2f (%.1fx faster)", value, 1.0 / max(value, 0.01))
            }
            return String(format: "%.2f (%.1fx slower)", value, value)
        }
        return String(format: "%.2f", value)
    }

    private func expandedBinding(for group: String) -> Binding<Bool> {
        Binding(
            get: { !trimmedQuery.isEmpty || expanded.contains(group) },
            set: { isOpen in
                guard trimmedQuery.isEmpty else { return }
                if isOpen {
                    expanded.insert(group)
                } else {
                    expanded.remove(group)
                }
            }
        )
    }

    private func icon(for group: String) -> String {
        switch group {
        case "Home Screen": return "house"
        case "Lock Screen": return "lock"
        case "Power": return "bolt.fill"
        case "Status Bar": return "rectangle.topthird.inset.filled"
        case "Notifications": return "bell.badge"
        case "Display": return "display"
        case "Safari": return "safari"
        case "Clipboard": return "doc.on.clipboard"
        case "Accessibility": return "accessibility"
        case "Gestures": return "hand.tap"
        case "AirDrop": return "dot.radiowaves.left.and.right"
        case "Writing Direction": return "text.alignright"
        case "Date & Time": return "clock"
        case "Spotlight": return "magnifyingglass"
        case "Developer": return "hammer"
        case "Experimental": return "flask"
        case "Viewfinder": return "camera.viewfinder"
        case "Capture": return "camera.aperture"
        case "Video": return "video"
        case "Advanced": return "gearshape.2"
        case "Speed": return "speedometer"
        case "Motion": return "figure.walk.motion"
        case "System Animations": return "wand.and.stars"
        case "Feature Flags": return "flag"
        default: return "gearshape"
        }
    }

    private func footerText(for group: String) -> String? {
        switch group {
        case "Experimental":
            return "Experimental keys are tied to specific iOS builds; an option may do nothing on your device."
        case "Writing Direction":
            return "Only one direction can be forced at a time."
        case "Safari":
            return "Force-quit Safari and reopen it after applying."
        case "Clipboard":
            return "Universal Clipboard and paste sounds may require a device restart."
        case "Power":
            return "Auto-dim and lock changes take effect in SpringBoard after a respring."
        case "Developer":
            return "Developer and diagnostics flags may be ignored on retail builds."
        case "Speed":
            return "Reboot required: the UIKit/UIPreferences feature flag and UIAnimationDragCoefficient are cached at boot."
        case "Motion":
            return "Reduce Motion applies immediately, but some apps only read it when relaunched."
        case "Feature Flags":
            return "Feature flags are cached at boot; reboot to apply. Some flags also depend on other features being enabled."
        default:
            return nil
        }
    }
}
