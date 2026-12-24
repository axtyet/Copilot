//
//  SystemTTSProvider.swift
//  mtsk
//
//  Created by Antigravity on 2026/9/18.
//

import AVFoundation
import Foundation

/// Voice services can synchronously dispatch back to the main queue, including when resolving a language default.
@MainActor
enum SystemSpeechVoiceCatalog {
    struct Snapshot: @unchecked Sendable {
        let voices: [AVSpeechSynthesisVoice]
        let defaults: [String: AVSpeechSynthesisVoice]

        func resolve(_ raw: String) -> AVSpeechSynthesisVoice? {
            let value = raw.isEmpty ? "zh-CN" : raw.replacingOccurrences(of: "_", with: "-")
            return voices.first { $0.identifier == raw } ?? defaults[value] ?? voices.first { $0.language == value }
        }
    }

    private(set) static var current: Snapshot?
    private static var loading = false
    private static var waiters: [CheckedContinuation<Snapshot, Never>] = []

    static func load(refresh: Bool = false) async -> Snapshot {
        if let current, !refresh || loading { return current }
        return await withCheckedContinuation { waiter in
            waiters.append(waiter)
            guard !loading else { return }
            loading = true
            // Some runtimes never reply while their speech assets are being installed.
            // Keep a single system query alive, let the screen recover, and accept its late result.
            let timeout = Task {
                do { try await Task.sleep(nanoseconds: 8_000_000_000) } catch { return }
                publish(current ?? Snapshot(voices: [], defaults: [:]))
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let voices = AVSpeechSynthesisVoice.speechVoices()
                var defaults: [String: AVSpeechSynthesisVoice] = [:]
                for language in ["zh-CN", "zh-HK", "zh-TW", "en-US"] where voices.contains(where: { $0.language == language }) {
                    defaults[language] = AVSpeechSynthesisVoice(language: language)
                }
                let snapshot = Snapshot(voices: voices, defaults: defaults)
                Task { @MainActor in
                    timeout.cancel()
                    loading = false
                    publish(snapshot)
                }
            }
        }
    }

    private static func publish(_ snapshot: Snapshot) {
        current = snapshot
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume(returning: snapshot) }
    }

}

final class SystemTTSProvider: TTSProvider, Sendable {
    let id: String
    let displayName: String
    let kind: TTSProviderKind = .system
    let capabilities: TTSProviderCapabilities
    let credentialSchema: [TTSCredentialDescriptor] = []

    init(id: String = "system-tts", displayName: String = "iOS 系统内置语音") {
        self.id = id
        self.displayName = displayName
        self.capabilities = TTSProviderCapabilities(
            supportsStreaming: false,
            supportsVoiceList: true,
            supportsVoiceClone: false,
            supportsSSML: false,
            supportsEmotion: false,
            supportsPitch: true,
            supportsTimestamps: false,
            maxInputLength: 4000
        )
    }

    func synthesize(_ request: TTSSynthesisRequest) async throws -> TTSSynthesisOutput {
        let trimmed = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TTSServiceError.emptyAudioData
        }

        let voiceId = request.voice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let selectedVoice = voiceId.isEmpty ? "zh-CN" : voiceId

        return .system(
            text: trimmed,
            voiceIdentifier: selectedVoice,
            speed: request.speed,
            pitch: request.pitch ?? 1.0
        )
    }

    func testConnection() async throws {
        guard !(await SystemSpeechVoiceCatalog.load(refresh: true)).voices.isEmpty else {
            throw TTSServiceError.synthesisFailed("未检测到可用的系统语音库")
        }
    }

    func voices() async throws -> [TTSVoice] {
        let allVoices = await SystemSpeechVoiceCatalog.load(refresh: true).voices
        let sorted = allVoices.sorted { v1, v2 in
            let isV1Chinese = v1.language.starts(with: "zh")
            let isV2Chinese = v2.language.starts(with: "zh")
            if isV1Chinese != isV2Chinese {
                return isV1Chinese && !isV2Chinese
            }
            return v1.name.localizedStandardCompare(v2.name) == .orderedAscending
        }

        return sorted.map { voice in
            TTSVoice(
                id: voice.identifier,
                name: "\(voice.name) (\(voice.language))",
                language: voice.language,
                gender: voice.gender == .male ? "男" : (voice.gender == .female ? "女" : "通用"),
                description: voice.quality == .enhanced ? "增强音质" : nil
            )
        }
    }
}
