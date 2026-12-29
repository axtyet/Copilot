//
//  SBCustomizerExtrasView.swift
//  lara-f2 — Cyanide Home/SpringBoard port (AGPL-3.0, kolbicz/Cyanide)
//
//  Deltas from Cyanide's SBCustomizer that lara's existing SpringBoardView /
//  RemoteView do not provide: page arrangement / icon capacities, moving an
//  app into the Dock, durable Hide Labels, and Dock labels.
//

import SwiftUI

struct SBCustomizerExtrasView: View {
    @ObservedObject var mgr: laramgr
    @AppStorage("ch_sbc_dock") private var dockIcons: Int = 4
    @AppStorage("ch_sbc_cols") private var hsCols: Int = 4
    @AppStorage("ch_sbc_rows") private var hsRows: Int = 6
    @AppStorage("ch_sbc_hide_labels") private var hideLabels: Bool = false
    @AppStorage("ch_sbc_arrange") private var arrangePages: Bool = false
    @AppStorage("ch_sbc_first_page") private var firstPageIcons: Int = 24
    @AppStorage("ch_sbc_other_page") private var otherPageIcons: Int = 24
    @AppStorage("ch_sbc_auto_dock") private var autoDockApp: Bool = false
    @AppStorage("ch_sbc_dock_bundle") private var dockBundleID: String = ""
    @State private var running = false
    @State private var status = ""

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "Base Layout", icon: "square.grid.3x3"),
                    footer: Text("Dock/grid columns are also available in RemoteCall Customizer; these values are used as the base while arranging pages.")) {
                stepper("Dock icons", value: $dockIcons, range: 4...7)
                stepper("Home columns", value: $hsCols, range: 3...7)
                stepper("Home rows", value: $hsRows, range: 4...8)
            }

            Section(header: HeaderLabel(text: "Page Arrangement", icon: "rectangle.3.group"),
                    footer: Text("Arranges icons across pages with the requested per-page capacities. Page 1 uses the first-page count; later pages use the other-page count.")) {
                Toggle("Arrange Pages", isOn: $arrangePages)
                stepper("First Page Icons", value: $firstPageIcons, range: 12...49)
                stepper("Other Page Icons", value: $otherPageIcons, range: 12...49)
            }

            Section(header: HeaderLabel(text: "Dock App Placement", icon: "plus.app"),
                    footer: Text("Moves the given app into the Dock after Dock expansion (requires Dock capacity above 4).")) {
                Toggle("Auto-Move App to Dock", isOn: $autoDockApp)
                TextField("Dock app bundle ID (e.g. com.apple.MobileSMS)", text: $dockBundleID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            Section(header: HeaderLabel(text: "Icon Labels", icon: "textformat.abc")) {
                Toggle("Hide Home Screen Labels", isOn: $hideLabels)
                Button {
                    setDockLabels(true)
                } label: { Text("Show Dock Labels") }
                .disabled(running || !mgr.rcready)
                Button {
                    setDockLabels(false)
                } label: { Text("Hide Dock Labels") }
                .disabled(running || !mgr.rcready)
            }

            Section(header: HeaderLabel(text: "Actions", icon: "wrench.and.screwdriver")) {
                CyanideHomeRunButton(title: "Apply SBCustomizer Extras", systemImage: "checkmark.circle",
                                     disabled: !mgr.rcready, running: running) {
                    apply()
                }
                CyanideHomeRunButton(title: "Restore Home Labels", systemImage: "arrow.uturn.backward",
                                     disabled: !mgr.rcready, running: running) {
                    restoreLabels()
                }
            }

            CyanideHomeStatusBanner(text: status)
        }
        .navigationTitle("SBCustomizer Extras")
        .onAppear { CyanideHomeRuntime.bootstrap() }
    }

    private func stepper(_ title: String, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        Stepper(value: value, in: range) {
            HStack {
                Text(L(title))
                Spacer()
                Text("\(value.wrappedValue)").foregroundColor(.secondary).monospacedDigit()
            }
        }
    }

    private func apply() {
        running = true
        status = L("Applying SBCustomizer extras…")
        let bundle = dockBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let hide = hideLabels
        let arrange = arrangePages
        let autoDock = autoDockApp
        CyanideHomeRuntime.runSpringBoard(mgr, name: "SBCustomizer Extras") {
            let ok = ch_sbcustomizer_apply(Int32(dockIcons), Int32(hsCols), Int32(hsRows), hide,
                                           arrange, Int32(firstPageIcons), Int32(otherPageIcons),
                                           autoDock, bundle.isEmpty ? nil : (bundle as NSString).utf8String)
            if hide {
                _ = ch_sbcustomizer_swizzle_home_labels_hidden()
                _ = ch_sbcustomizer_hide_home_labels()
            } else {
                _ = ch_sbcustomizer_restore_home_labels()
            }
            return ok
        } completion: { ok in
            running = false
            status = ok ? L("Applied. Respring to refresh the Home Screen.")
                        : L("Apply failed or was partial. Check the log.")
        }
    }

    private func setDockLabels(_ show: Bool) {
        running = true
        let allowForce = !hideLabels
        CyanideHomeRuntime.runIntSpringBoard(mgr, name: show ? "Show Dock Labels" : "Hide Dock Labels") {
            Int(ch_sbcustomizer_set_dock_labels(show, allowForce))
        } completion: { count in
            running = false
            status = count > 0 ? LF("Updated %d dock icon label(s).", count)
                               : L("No dock icon views were changed.")
        }
    }

    private func restoreLabels() {
        running = true
        CyanideHomeRuntime.runIntSpringBoard(mgr, name: "Restore Home Labels") {
            Int(ch_sbcustomizer_restore_home_labels())
        } completion: { value in
            running = false
            status = value != 0 ? L("Home screen label hook restored.")
                                : L("No hook to restore in this SpringBoard session.")
        }
    }
}
