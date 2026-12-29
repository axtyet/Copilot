//
//  GravityLiteView.swift
//  lara-f2 — Cyanide Home/SpringBoard port (AGPL-3.0, kolbicz/Cyanide)
//

import SwiftUI

struct GravityLiteView: View {
    @ObservedObject var mgr: laramgr
    @AppStorage("ch_gravity_dock") private var includeDock: Bool = false
    @AppStorage("ch_gravity_rotation") private var allowsRotation: Bool = true
    @AppStorage("ch_gravity_magnitude") private var magnitude: Double = 1.0
    @AppStorage("ch_gravity_bounce") private var bounce: Double = 0.25
    @AppStorage("ch_gravity_friction") private var friction: Double = 0.1
    @AppStorage("ch_gravity_resistance") private var resistance: Double = 0.0
    @AppStorage("ch_gravity_angular") private var angularResistance: Double = 0.0
    @AppStorage("ch_gravity_explosion") private var explosionForce: Double = 0.5
    @State private var running = false
    @State private var active = false
    @State private var status = ""

    var body: some View {
        List {
            Section(header: HeaderLabel(text: "Gravity Lite", icon: "arrow.down.circle"),
                    footer: Text("RemoteCall-only port of the Gravity tweak: makes Home Screen icons fall and bounce with a physics animator. Keep lara in the foreground; Stop restores icon positions, respring also restores stock.")) {
                Toggle("Include Dock", isOn: $includeDock)
                Toggle("Allows Rotation", isOn: $allowsRotation)
                slider("Magnitude", value: $magnitude, range: 0.05...3.0, step: 0.05)
                slider("Bounce", value: $bounce, range: 0.0...1.0, step: 0.05)
                slider("Friction", value: $friction, range: 0.0...1.0, step: 0.05)
                slider("Resistance", value: $resistance, range: 0.0...1.0, step: 0.05)
                slider("Angular Resistance", value: $angularResistance, range: 0.0...1.0, step: 0.05)
            }

            Section(header: HeaderLabel(text: "Actions", icon: "wrench.and.screwdriver")) {
                CyanideHomeRunButton(title: active ? "Stop Gravity" : "Apply Gravity",
                                     systemImage: active ? "stop.circle" : "play.circle",
                                     disabled: !mgr.rcready, running: running) {
                    if active { stop() } else { apply() }
                }
                CyanideHomeRunButton(title: "Explosion", systemImage: "burst",
                                     disabled: !mgr.rcready || !active, running: running) {
                    runSimple(name: "Gravity Explosion") {
                        ch_gravity_explosion(explosionForce)
                    }
                }
            }
            CyanideHomeStatusBanner(text: status)
        }
        .navigationTitle("Gravity Lite")
        .onAppear { CyanideHomeRuntime.bootstrap() }
        .onDisappear {
            if active { stop() }
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L(title))
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }

    private func apply() {
        running = true
        status = L("Applying gravity…")
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Gravity Lite") {
            ch_gravity_apply_ex(includeDock, allowsRotation, magnitude, bounce,
                                friction, resistance, angularResistance, explosionForce)
        } completion: { ok in
            running = false
            active = ok
            status = ok ? L("Gravity applied. Tap Explosion or Stop.")
                        : L("Gravity could not be applied. Check the log.")
        }
    }

    private func stop() {
        running = true
        status = L("Stopping gravity…")
        CyanideHomeRuntime.runSpringBoard(mgr, name: "Stop Gravity Lite") {
            ch_gravity_stop()
        } completion: { ok in
            running = false
            active = !ok
            status = ok ? L("Gravity stopped; icon positions restored.") : L("Stop did not complete.")
        }
    }

    private func runSimple(name: String, work: @escaping () -> Bool) {
        running = true
        CyanideHomeRuntime.runSpringBoard(mgr, name: name, work: work) { ok in
            running = false
            status = ok ? L("Done.") : L("Failed. Check the log.")
        }
    }
}
