//
//  FluidityTweakView.swift
//  lara
//
//  UI for Fluidity's SpringBoard app open/close animation speed tuning.
//  Feature ported from Fluidity (github.com/RomashkaTea/Fluidity, GPL-3.0)
//  and reimplemented on lara's existing RemoteCall primitives.
//

import SwiftUI

struct FluidityTweakView: View {
    @ObservedObject var mgr: laramgr
    @StateObject private var controller = FluidityAnimationController()

    @AppStorage("fluidityEnabled") private var enabled: Bool = true
    @AppStorage("fluidityOpenSpeed") private var openSpeed: Double = 0.70
    @AppStorage("fluidityCloseSpeed") private var closeSpeed: Double = 0.70
    @AppStorage("fluiditySyncHome") private var syncHome: Bool = true

    @State private var showLog = false

    var body: some View {
        List {
            remoteCallSection

            Section {
                Toggle(L("Enable"), isOn: $enabled)
                    .disabled(controller.running)

                speedEditor(L("Open Animation Speed"), value: $openSpeed)

                speedEditor(L("Close Animation Speed"), value: $closeSpeed)

                Toggle(L("Sync Home Screen & Wallpaper"), isOn: $syncHome)
                    .disabled(controller.running || !enabled)
            } header: {
                HeaderLabel(text: "App Animation Speed", icon: "speedometer")
            } footer: {
                Text(L("1.00x = stock. Lower values make app open/close animations slower and smoother; higher values make them faster. Range 0.15x–3.00x. Settings are saved automatically."))
            }

            Section {
                Button {
                    controller.apply(
                        mgr: mgr,
                        enabled: enabled,
                        openSpeed: openSpeed,
                        closeSpeed: closeSpeed,
                        syncHome: syncHome
                    )
                } label: {
                    HStack(spacing: 8) {
                        if controller.running && controller.phase == .applying {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(L("Apply to SpringBoard"))
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(controller.running || !mgr.rcready)

                Button {
                    controller.reset(mgr: mgr)
                } label: {
                    HStack(spacing: 8) {
                        if controller.running && controller.phase == .resetting {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(L("Reset to Stock"))
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(controller.running || !mgr.rcready || !controller.hasBaseline)

                Button {
                    controller.read(mgr: mgr)
                } label: {
                    HStack(spacing: 8) {
                        if controller.running && controller.phase == .reading {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(L("Read Current Values"))
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(controller.running || !mgr.rcready)
            } header: {
                HeaderLabel(text: "Apply", icon: "checkmark.circle")
            } footer: {
                Text(L("Applies live to SpringBoard via RemoteCall without respring. Each apply divides SpringBoard's current response values by the chosen speed; use Reset to restore the stock values captured on first apply."))
            }

            Section {
                HStack(spacing: 8) {
                    statusIcon
                    Text(controller.statusText)
                        .foregroundColor(controller.phase == .failed ? .red : .primary)
                    Spacer()
                }

                Button {
                    showLog = true
                } label: {
                    Label(L("View Log"), systemImage: "doc.text.magnifyingglass")
                }
            } header: {
                HeaderLabel(text: "Status", icon: "info.circle")
            }

            if !controller.currentValues.isEmpty {
                Section {
                    DisclosureGroup {
                        ForEach(controller.sortedCurrentValues(), id: \.key) { item in
                            HStack(alignment: .top, spacing: 8) {
                                Text(item.key)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundColor(.secondary)
                                Spacer(minLength: 8)
                                Text(item.value)
                                    .font(.system(.caption2, design: .monospaced))
                            }
                        }
                    } label: {
                        Text(LF("SpringBoard Response Values (%d)", controller.currentValues.count))
                    }
                } header: {
                    HeaderLabel(text: "Read Values", icon: "list.bullet.rectangle")
                }
            }

            if controller.hasBaseline {
                Section {
                    HStack {
                        Text(L("Saved Stock Values"))
                        Spacer()
                        Text("\(controller.savedBaselineCount)")
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                    }

                    Button(role: .destructive) {
                        controller.clearBaseline()
                    } label: {
                        Text(L("Clear Saved Stock Values"))
                    }
                    .disabled(controller.running)
                } header: {
                    HeaderLabel(text: "Reset Data", icon: "arrow.counterclockwise")
                } footer: {
                    Text(L("Stock response values are captured the first time you apply or read and are used by Reset to restore SpringBoard without respringing."))
                }
            }
        }
        .navigationTitle(L("Fluidity"))
        .onAppear {
            controller.refreshBaselineState()
        }
        .sheet(isPresented: $showLog) {
            logSheet
        }
    }

    @ViewBuilder
    private var remoteCallSection: some View {
        Section {
            HStack {
                Text(L("SpringBoard RemoteCall"))
                Spacer()
                if mgr.rcready {
                    Image(systemName: "checkmark.circle")
                        .foregroundColor(.green)
                } else if mgr.rcrunning {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text(L("Not initialized"))
                        .foregroundColor(.secondary)
                }
            }

            if !mgr.rcready {
                Button(L("Initialize RemoteCall")) {
                    mgr.rcinit(process: "SpringBoard", migbypass: false)
                }
                .disabled(!mgr.dsready || mgr.rcrunning || isdebugged())
            }
        } header: {
            HeaderLabel(text: "RemoteCall", icon: "terminal")
        } footer: {
            Text(L("Fluidity uses lara's existing SpringBoard RemoteCall session and applies settings live without respring."))
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch controller.phase {
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .foregroundColor(.red)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.green)
        case .idle:
            Image(systemName: "circle")
                .foregroundColor(.secondary)
        default:
            ProgressView()
                .controlSize(.small)
        }
    }

    private func speedEditor(_ title: String, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                TextField(
                    "",
                    value: Binding(
                        get: { value.wrappedValue },
                        set: { value.wrappedValue = FluidityAnimationSpec.clampSpeed($0) }
                    ),
                    format: .number.precision(.fractionLength(2))
                )
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 68)
                .textFieldStyle(.roundedBorder)
                .disabled(controller.running || !enabled)
                Text("x")
                    .foregroundColor(.secondary)
            }

            Slider(value: value, in: 0.15...3.0, step: 0.05)
                .disabled(controller.running || !enabled)
        }
    }

    private var logSheet: some View {
        NavigationStack {
            Group {
                if controller.logText.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "doc.text")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                        Text(L("No Log Yet"))
                            .font(.headline)
                        Text(L("Run an apply, reset, or read to generate logs."))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding()
                } else {
                    ScrollView {
                        Text(controller.logText)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                }
            }
            .navigationTitle(L("Fluidity Log"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L("Done")) {
                        showLog = false
                    }
                }
            }
        }
    }
}
