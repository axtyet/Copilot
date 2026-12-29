//
//  DragCoefficientView.swift
//  lara-f2 — Cyanide Home/SpringBoard port (AGPL-3.0, kolbicz/Cyanide)
//

import SwiftUI

struct DragCoefficientView: View {
    @ObservedObject var mgr: laramgr
    @AppStorage("ch_drag_coefficient") private var coefficient: Double = 1.0
    @State private var running = false
    @State private var status = ""

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "Animation Speed", icon: "speedometer"),
                    footer: Text("Overrides _UIAnimationDragCoefficient in SpringBoard. 1.00 = stock, 0.50 = 2x faster, 0.25 = 4x faster, minimum 0.01. Above 1.0 slows animations. Values below 1.0 make SpringBoard animations faster.")) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L("Drag Coefficient"))
                        Spacer()
                        Text(String(format: "%.2f", coefficient))
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                    }
                    Slider(value: $coefficient, in: 0.01...2.0, step: 0.01)
                }
                TextField("Raw coefficient", value: $coefficient, format: .number)
                    .keyboardType(.decimalPad)
            }

            Section(header: HeaderLabel(text: "Actions", icon: "wrench.and.screwdriver")) {
                CyanideHomeRunButton(title: "Apply Drag Coefficient", systemImage: "checkmark.circle",
                                     disabled: !mgr.rcready, running: running) {
                    apply()
                }
                CyanideHomeRunButton(title: "Restore Stock (1.00)", systemImage: "arrow.uturn.backward",
                                     disabled: !mgr.rcready, running: running) {
                    coefficient = 1.0
                    apply()
                }
                CyanideHomeRunButton(title: "Undo Journaled Change", systemImage: "arrow.counterclockwise",
                                     disabled: !mgr.rcready, running: running) {
                    undo()
                }
            }
            CyanideHomeStatusBanner(text: status)
        }
        .navigationTitle("Drag Coefficient")
        .onAppear { CyanideHomeRuntime.bootstrap() }
    }

    private func apply() {
        running = true
        let value = max(0.01, coefficient)
        status = L("Applying drag coefficient…")
        CyanideHomeRuntime.runSpringBoard(mgr, name: String(format: "Drag Coefficient %.2f", value)) {
            ch_drag_coefficient_apply(value)
        } completion: { ok in
            running = false
            status = ok ? L("Drag coefficient applied for this session.")
                        : L("Apply failed or could not verify the coefficient. Check the log.")
        }
    }

    private func undo() {
        running = true
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Undo Drag Coefficient") {
            _ = ch_tweak_undo_i(6)
            return true
        } completion: { _ in
            running = false
            status = L("Undo completed.")
        }
    }
}
