//
//  FishTTSProvider.swift
//  mtsk
//
//  Created by Antigravity on 2026/9/18.
//

import Foundation

final class FishTTSProvider: TTSProvider, Sendable {
    let id: String
    let displayName: String
    let kind: TTSProviderKind = .fishAudio
    let capabilities: TTSProviderCapabilities
    let credentialSchema: [TTSCredentialDescriptor]

    let baseURL: String
    let apiKeyProvider: @Sendable () -> String
    let defaultModel: String
    private let urlSession: URLSession

    init(
        id: String = "fish-audio",
        displayName: String = "Fish Audio",
        baseURL: String = "https://api.fish.audio/v1/tts",
        defaultModel: String = "s2.1-pro-free",
        apiKeyProvider: @escaping @Sendable () -> String,
        urlSession: URLSession = .shared
    ) {
        self.id = id
        self.displayName = displayName
        self.baseURL = baseURL
        self.defaultModel = defaultModel
        self.apiKeyProvider = apiKeyProvider
        self.urlSession = urlSession
        self.credentialSchema = TTSProviderKind.fishAudio.defaultCredentialSchema
        self.capabilities = TTSProviderCapabilities(
            supportsStreaming: false,
            supportsVoiceList: false,
            supportsVoiceClone: true,
            supportsSSML: false,
            supportsEmotion: false,
            supportsPitch: false,
            supportsTimestamps: false,
            maxInputLength: 1000
        )
    }

    convenience init(
        profile: TTSProviderProfile,
        secureStore: any SecureCredentialStoring = KeychainCredentialStore.shared,
        urlSession: URLSession = .shared
    ) {
        self.init(
            id: profile.id.uuidString,
            displayName: profile.name,
            baseURL: profile.endpoint.isEmpty ? "https://api.fish.audio/v1/tts" : profile.endpoint,
            defaultModel: profile.model,
            apiKeyProvider: { [profile] in
                profile.loadCredential("apiKey", from: secureStore)
            },
            urlSession: urlSession
        )
    }

    func synthesize(_ request: TTSSynthesisRequest) async throws -> TTSSynthesisOutput {
        let trimmed = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TTSServiceError.emptyAudioData
        }

        let apiKey = apiKeyProvider().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            throw TTSServiceError.unconfigured("未填写 Fish Audio API Key")
        }

        guard let endpointURL = URL(string: baseURL.isEmpty ? "https://api.fish.audio/v1/tts" : baseURL) else {
            throw TTSServiceError.invalidURL(baseURL)
        }

        var urlRequest = URLRequest(url: endpointURL)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.timeoutInterval = 30

        var payload: [String: Any] = [
            "text": trimmed,
            "format": request.format.rawValue,
            "normalize": true
        ]

        if let voice = request.voice?.trimmingCharacters(in: .whitespacesAndNewlines), !voice.isEmpty {
            payload["reference_id"] = voice
        }

        if request.speed != 1.0 {
            payload["prosody"] = ["speed": request.speed]
        }

        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])

        let (data, response) = try await urlSession.data(for: urlRequest)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw TTSServiceError.networkFailure("无效的 HTTP 响应")
        }

        switch httpResponse.statusCode {
        case 200...299:
            guard !data.isEmpty else {
                throw TTSServiceError.emptyAudioData
            }
            return .audio(TTSAudioArtifact(audioData: data, format: request.format))
        case 401:
            let msg = String(data: data, encoding: .utf8) ?? "API Key 无效"
            throw TTSServiceError.unauthorized(msg)
        case 429:
            let msg = String(data: data, encoding: .utf8) ?? "请求频率过高"
            throw TTSServiceError.rateLimited(msg)
        default:
            let msg = String(data: data, encoding: .utf8) ?? "HTTP 状态码 \(httpResponse.statusCode)"
            throw TTSServiceError.serverError(statusCode: httpResponse.statusCode, message: msg)
        }
    }

    func testConnection() async throws {
        _ = try await synthesize(
            TTSSynthesisRequest(text: "测试", profileID: UUID())
        )
    }

    func voices() async throws -> [TTSVoice] {
        []
    }
}
