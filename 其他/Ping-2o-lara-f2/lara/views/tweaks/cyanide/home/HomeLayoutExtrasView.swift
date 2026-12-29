//
//  HomeLayoutExtrasView.swift
//  lara-f2 — Cyanide Home/SpringBoard port (AGPL-3.0, kolbicz/Cyanide)
//

import SwiftUI

struct HomeLayoutExtrasView: View {
    @ObservedObject var mgr: laramgr
    @AppStorage("ch_layout_left") private var extraLeft: Double = 0
    @AppStorage("ch_layout_right") private var extraRight: Double = 0
    @AppStorage("ch_layout_top") private var extraTop: Double = 0
    @AppStorage("ch_layout_bottom") private var extraBottom: Double = 0
    @AppStorage("ch_layout_dock_left") private var dockLeft: Double = 0
    @AppStorage("ch_layout_dock_right") private var dockRight: Double = 0
    @AppStorage("ch_layout_home_scale") private var homeScale: Double = 100
    @AppStorage("ch_layout_dock_scale") private var dockScale: Double = 100
    @State private var running = false
    @State private var status = ""

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "Home Screen Padding", icon: "rectangle.inset.filled"),
                    footer: Text("Extra padding is added on top of the stock layout (top 60, left/right 27, bottom 100). Negative values are allowed.")) {
                slider("Extra Left", value: $extraLeft, range: -40...80)
                slider("Extra Right", value: $extraRight, range: -40...80)
                slider("Extra Top", value: $extraTop, range: -60...120)
                slider("Extra Bottom", value: $extraBottom, range: -60...120)
            }

            Section(header: HeaderLabel(text: "Dock Padding", icon: "dock.rectangle"),
                    footer: Text("Extra left/right inset on top of the stock Dock inset (16).")) {
                slider("Dock Extra Left", value: $dockLeft, range: -16...80)
                slider("Dock Extra Right", value: $dockRight, range: -16...80)
            }

            Section(header: HeaderLabel(text: "Per-Icon Scaling", icon: "arrow.up.left.and.arrow.down.right")) {
                slider("Home Icon Scale %", value: $homeScale, range: 50...150, step: 1)
                slider("Dock Icon Scale %", value: $dockScale, range: 50...150, step: 1)
            }

            Section(header: HeaderLabel(text: "Actions", icon: "wrench.and.screwdriver")) {
                CyanideHomeRunButton(title: "Apply Layout Extras", systemImage: "checkmark.circle",
                                     disabled: !mgr.rcready, running: running) {
                    apply()
                }
                CyanideHomeRunButton(title: "Restore Stock Layout", systemImage: "arrow.uturn.backward",
                                     disabled: !mgr.rcready, running: running) {
                    restore()
                }
            }

            CyanideHomeStatusBanner(text: status)
        }
        .navigationTitle("Home Layout Extras")
        .onAppear {
            CyanideHomeRuntime.bootstrap()
            ch_layout_prepare_device_info()
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double = 1) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L(title))
                Spacer()
                Text(String(format: "%.0f", value.wrappedValue))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }

    private func apply() {
        running = true
        status = L("Applying layout…")
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Home Layout Extras") {
            ch_layout_apply_in_session(extraLeft, extraRight, extraTop, extraBottom,
                                       dockLeft, dockRight, homeScale / 100.0, dockScale / 100.0)
        } completion: { ok in
            running = false
            status = ok ? L("Layout applied. On iOS 26+ the transform may reset after rotation or a page swipe.")
                        : L("Layout apply failed. Check the log.")
        }
    }

    private func restore() {
        running = true
        status = L("Restoring stock layout…")
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Restore Home Layout") {
            ch_layout_restore_in_session()
        } completion: { ok in
            running = false
            status = ok ? L("Stock layout restored.") : L("Restore failed. Check the log.")
        }
    }
}
