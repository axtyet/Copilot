import SwiftUI

struct OfficialSpeechVoicePicker: View {
    @Binding var selection: String
    @State private var config: OfficialReaderSpeechConfig?
    @State private var failure: String?

    var body: some View {
        Group {
            if !OfficialReaderSpeechWebsite.isConfigured() {
                Text(OfficialReaderSpeechWebsite.unavailableInSelfBuiltMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("official.speech.unavailable")
            } else if let config {
                let selected = selection.isEmpty ? "" : (try? config.voiceID(for: selection)) ?? selection
                Picker("声音角色", selection: Binding(get: { selected }, set: { selection = $0 })) {
                    Text("默认（\(config.catalog.defaultVoice)）").tag("")
                    if !selected.isEmpty, !config.catalog.voices.contains(where: { $0.id == selected }) {
                        Text("\(selected)（暂不可用）").tag(selected)
                    }
                    ForEach(config.catalog.voices) { voice in Text(voice.id).tag(voice.id) }
                }
                .accessibilityIdentifier("official.speech.voice")
                if !config.catalog.officialServiceEnabled {
                    Text("官方听书服务尚未开放。").font(.footnote).foregroundStyle(.secondary)
                }
            } else if let failure {
                Text(failure).font(.footnote).foregroundStyle(.secondary)
                Button("重试") { Task { await load() } }
            } else {
                ProgressView("读取声音角色")
            }
        }
        .task {
            guard OfficialReaderSpeechWebsite.isConfigured() else { return }
            await load()
        }
    }

    @MainActor private func load() async {
        failure = nil
        do { config = try await OfficialReaderSpeechGateway.shared.configuration() }
        catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}
