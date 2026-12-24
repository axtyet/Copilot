import Foundation

struct OfficialCloudTTSProvider: TTSProvider {
    let profile: TTSProviderProfile
    var gateway: OfficialReaderSpeechGateway = .shared
    var accessCheck: @Sendable () async throws -> Void = {
        try await MainActor.run {
            try SpeechAccessPolicy.requireOfficialSynthesisAllowed()
        }
    }

    var id: String { profile.id.uuidString }
    var displayName: String { profile.name }
    var kind: TTSProviderKind { profile.kind }
    var capabilities: TTSProviderCapabilities {
        let supportsV25 = MiMoTTSProvider.supportsDirectorContext(model: profile.model)
        return .init(
            supportsVoiceList: true,
            supportsEmotion: true,
            supportsDirectorContext: supportsV25,
            supportsContinuousSynthesis: supportsV25,
            maxInputLength: 1_000
        )
    }
    var credentialSchema: [TTSCredentialDescriptor] { [] }

    func resolvedDirectorInstruction(
        for context: SpeechDirectorContext,
        model: String?
    ) -> SpeechResolvedDirectorInstruction? {
        resolvedDirectorInstruction(for: context, text: "", model: model)
    }

    func resolvedDirectorInstruction(
        for context: SpeechDirectorContext,
        text: String,
        model: String?
    ) -> SpeechResolvedDirectorInstruction? {
        let trimmedModel = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let effectiveModel = trimmedModel.isEmpty ? profile.model : trimmedModel
        guard MiMoTTSProvider.supportsDirectorContext(model: effectiveModel) else { return nil }
        if context.useAdaptivePolicy {
            return SpeechMiMoDirectorPromptRenderer.renderAdaptive(context, text: text)
        }
        return SpeechMiMoDirectorPromptRenderer.render(context)
    }

    func effectiveSpokenText(
        for text: String,
        model: String?,
        sanitizeAudioTagBrackets: Bool
    ) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard sanitizeAudioTagBrackets else { return trimmed }
        let trimmedModel = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let effectiveModel = trimmedModel.isEmpty ? profile.model : trimmedModel
        guard MiMoTTSProvider.supportsDirectorContext(model: effectiveModel) else { return trimmed }
        return MiMoTTSProvider.sanitizedSpokenText(trimmed)
    }

    func synthesize(_ request: TTSSynthesisRequest) async throws -> TTSSynthesisOutput {
        try await accessCheck()
        let config = try await gateway.configuration()
        let voice = try config.voiceID(for: request.voice)
        let requestedModel = request.model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let effectiveModel = requestedModel.isEmpty ? config.ttsModel : requestedModel
        let body = try MiMoTTSProvider.synthesisBody(request, model: effectiveModel, voice: voice)
        let data = try await gateway.perform(.tts, config: config, data: body)
        let artifact = try MiMoTTSProvider.decodedAudio(data, format: request.format)
        guard let audio = TTSAudioFormat.sniff(in: artifact.audioData) else { throw TTSServiceError.emptyAudioData }
        return .audio(TTSAudioArtifact(audioData: artifact.audioData, format: audio.format))
    }

    func testConnection() async throws { _ = try await synthesize(TTSSynthesisRequest(text: "连接测试", voice: profile.voice)) }

    func voices() async throws -> [TTSVoice] {
        try await gateway.configuration().catalog.voices.map {
            TTSVoice(id: $0.id, name: $0.id, language: $0.language, gender: $0.gender, description: nil)
        }
    }
}
