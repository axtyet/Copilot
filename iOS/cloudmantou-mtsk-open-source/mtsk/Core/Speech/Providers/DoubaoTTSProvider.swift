//
//  DoubaoTTSProvider.swift
//  mtsk
//
//  Created by Antigravity on 2026/9/18.
//

import Foundation

final class DoubaoTTSProvider: TTSProvider, Sendable {
    let id: String
    let displayName: String
    let kind: TTSProviderKind = .doubao
    let capabilities: TTSProviderCapabilities
    let credentialSchema: [TTSCredentialDescriptor]

    let endpoint: String
    let defaultModel: String
    let credentialProvider: @Sendable (String) -> String
    private let urlSession: URLSession

    static let defaultEndpoint = "https://openspeech.bytedance.com/api/v1/tts"
    static let defaultModelName = "volc.tts_v3.default"

    init(
        id: String = "doubao-tts",
        displayName: String = "豆包语音 (火山引擎)",
        endpoint: String = defaultEndpoint,
        defaultModel: String = defaultModelName,
        credentialProvider: @escaping @Sendable (String) -> String,
        urlSession: URLSession = .shared
    ) {
        self.id = id
        self.displayName = displayName
        self.endpoint = endpoint.isEmpty ? Self.defaultEndpoint : endpoint
        self.defaultModel = defaultModel.isEmpty ? Self.defaultModelName : defaultModel
        self.credentialProvider = credentialProvider
        self.urlSession = urlSession
        self.credentialSchema = TTSProviderKind.doubao.defaultCredentialSchema
        self.capabilities = TTSProviderCapabilities(
            supportsStreaming: false,
            supportsVoiceList: true,
            supportsVoiceClone: true,
            supportsSSML: false,
            supportsEmotion: true,
            supportsPitch: true,
            supportsTimestamps: false,
            maxInputLength: 1024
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
            endpoint: profile.endpoint,
            defaultModel: profile.model,
            credentialProvider: { [profile] credentialId in
                profile.loadCredential(credentialId, from: secureStore)
            },
            urlSession: urlSession
        )
    }

    func synthesize(_ request: TTSSynthesisRequest) async throws -> TTSSynthesisOutput {
        let trimmed = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TTSServiceError.emptyAudioData
        }

        let appId = credentialProvider("appId").trimmingCharacters(in: .whitespacesAndNewlines)
        let accessToken = credentialProvider("accessToken").trimmingCharacters(in: .whitespacesAndNewlines)
        let resourceId = credentialProvider("resourceId").trimmingCharacters(in: .whitespacesAndNewlines)

        guard !appId.isEmpty else {
            throw TTSServiceError.unconfigured("未填写火山引擎 AppID")
        }
        guard !accessToken.isEmpty else {
            throw TTSServiceError.unconfigured("未填写火山引擎 Access Token")
        }

        guard let endpointURL = URL(string: endpoint) else {
            throw TTSServiceError.invalidURL(endpoint)
        }

        var urlRequest = URLRequest(url: endpointURL)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("Bearer;\(accessToken)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.timeoutInterval = 30

        let cluster = !resourceId.isEmpty ? resourceId : (defaultModel.isEmpty ? "volcano_tts" : defaultModel)
        let chosenVoice = request.voice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let voiceType = chosenVoice.isEmpty ? "zh_female_shuangkuai" : chosenVoice

        let payload: [String: Any] = [
            "app": [
                "appid": appId,
                "token": accessToken,
                "cluster": cluster
            ],
            "user": [
                "uid": "mtsk_user"
            ],
            "audio": [
                "voice_type": voiceType,
                "encoding": request.format == .wav ? "wav" : "mp3",
                "speed_ratio": min(max(request.speed, 0.5), 2.0),
                "volume_ratio": 1.0,
                "pitch_ratio": 1.0
            ],
            "request": [
                "reqid": UUID().uuidString,
                "text": trimmed,
                "text_type": "plain",
                "operation": "query"
            ]
        ]

        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])

        let (data, response) = try await urlSession.data(for: urlRequest)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw TTSServiceError.networkFailure("无效的 HTTP 响应")
        }

        switch httpResponse.statusCode {
        case 200...299:
            let artifact = try parseDoubaoResponse(data: data, format: request.format)
            return .audio(artifact)
        case 401, 403:
            let msg = String(data: data, encoding: .utf8) ?? "火山引擎鉴权失败"
            throw TTSServiceError.unauthorized(msg)
        case 429:
            let msg = String(data: data, encoding: .utf8) ?? "火山引擎请求频率超限(429)"
            throw TTSServiceError.rateLimited(msg)
        default:
            let msg = String(data: data, encoding: .utf8) ?? "HTTP \(httpResponse.statusCode)"
            throw TTSServiceError.serverError(statusCode: httpResponse.statusCode, message: msg)
        }
    }

    func testConnection() async throws {
        let testRequest = TTSSynthesisRequest(
            text: "连接测试",
            voice: "zh_female_shuangkuai",
            speed: 1.0,
            format: .mp3,
            profileID: UUID()
        )
        _ = try await synthesize(testRequest)
    }

    func voices() async throws -> [TTSVoice] {
        [
            TTSVoice(id: "zh_female_shuangkuai", name: "爽快女声 (推荐 · 抖音同款)", language: "zh-CN", gender: "女", description: "吐字清晰有节奏感"),
            TTSVoice(id: "zh_male_chunhou", name: "淳厚男声 (沉浸讲书)", language: "zh-CN", gender: "男", description: "声线浑厚，适合历史玄幻叙事"),
            TTSVoice(id: "zh_female_shentang", name: "沉浸女声 (有声书讲书)", language: "zh-CN", gender: "女", description: "富有情感色彩，适合剧情烘托"),
            TTSVoice(id: "zh_male_shentang", name: "沉浸男声 (影视旁白)", language: "zh-CN", gender: "男", description: "磁性稳重，沉浸感极强"),
            TTSVoice(id: "zh_female_tianmei", name: "甜美女声", language: "zh-CN", gender: "女", description: "温柔可爱，适合日常言情"),
            TTSVoice(id: "zh_male_donghua", name: "阳光少年", language: "zh-CN", gender: "男", description: "青春活力，适合轻小说修仙")
        ]
    }

    // MARK: - Internal Parser

    func parseDoubaoResponse(data: Data, format: TTSAudioFormat) throws -> TTSAudioArtifact {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TTSServiceError.emptyAudioData
        }

        // Volcengine returns code 3000 for success
        if let code = json["code"] as? Int, code != 3000 && code != 0 {
            let message = json["message"] as? String ?? "火山引擎错误码 \(code)"
            throw TTSServiceError.serverError(statusCode: code, message: message)
        }

        guard let base64Str = json["data"] as? String,
              let audioData = Data(base64Encoded: base64Str),
              !audioData.isEmpty else {
            throw TTSServiceError.emptyAudioData
        }

        return TTSAudioArtifact(audioData: audioData, format: format)
    }
}
