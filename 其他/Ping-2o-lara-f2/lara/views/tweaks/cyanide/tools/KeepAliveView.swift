//
//  KeepAliveView.swift
//  lara
//
//  UI for the enhanced Keep Alive controller.
//

import SwiftUI

struct KeepAliveView: View {
    @ObservedObject private var manager = KeepAliveManager.shared
    @AppStorage("keepAlive") private var laraKeepAlive = false

    var body: some View {
        List {
            Section {
                Toggle("Enhanced Keep Alive", isOn: Binding(
                    get: { manager.enabled },
                    set: { manager.apply(enabled: $0) }
                ))
                HStack {
                    Text("Audio player")
                    Spacer()
                    Text(L(manager.running ? "Running" : "Stopped"))
                        .foregroundColor(manager.running ? .green : .secondary)
                }
                if let message = manager.lastMessage, !message.isEmpty {
                    Text(L(message))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            } header: {
                HeaderLabel(text: "Keep Alive", icon: "waveform.badge.mic")
            } footer: {
                Text("Plays a silent audio loop with playback + mixWithOthers and revives it after interruptions, route changes, and mediaservices resets. lara's simpler Keep Alive toggle in Settings remains independent; avoid enabling both at once.")
            }

            if laraKeepAlive {
                Section {
                    Text("lara's built-in Keep Alive is currently enabled in Settings. Turn it off there if you only want this enhanced controller.")
                        .font(.footnote)
                        .foregroundColor(.orange)
                } header: {
                    HeaderLabel(text: "Notice", icon: "exclamationmark.triangle")
                }
            }
        }
        .navigationTitle("Keep Alive")
    }
}
