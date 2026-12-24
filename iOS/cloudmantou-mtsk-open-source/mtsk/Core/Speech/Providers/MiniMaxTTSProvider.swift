//
//  MiniMaxTTSProvider.swift
//  mtsk
//
//  Created by Antigravity on 2026/9/18.
//

import Foundation

final class MiniMaxTTSProvider: TTSProvider, Sendable {
    let id: String
    let displayName: String
    let kind: TTSProviderKind = .minimax
    let capabilities: TTSProviderCapabilities
    let credentialSchema: [TTSCredentialDescriptor]

    let endpoint: String
    let defaultModel: String
    let apiKeyProvider: @Sendable () -> String
    private let urlSession: URLSession

    static let defaultEndpoint = "https://api.minimax.chat/v1/t2a_v2"
    static let defaultModelName = "speech-01-turbo"

    init(
        id: String = "minimax-tts",
        displayName: String = "MiniMax 语音",
        endpoint: String = defaultEndpoint,
        defaultModel: String = defaultModelName,
        apiKeyProvider: @escaping @Sendable () -> String,
        urlSession: URLSession = .shared
    ) {
        self.id = id
        self.displayName = displayName
        self.endpoint = endpoint.isEmpty ? Self.defaultEndpoint : endpoint
        self.defaultModel = defaultModel.isEmpty ? Self.defaultModelName : defaultModel
        self.apiKeyProvider = apiKeyProvider
        self.urlSession = urlSession
        self.credentialSchema = TTSProviderKind.minimax.defaultCredentialSchema
        self.capabilities = TTSProviderCapabilities(
            supportsStreaming: false,
            supportsVoiceList: true,
            supportsVoiceClone: true,
            supportsSSML: false,
            supportsEmotion: true,
            supportsPitch: true,
            supportsTimestamps: false,
            maxInputLength: 4000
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
            throw TTSServiceError.unconfigured("未填写 MiniMax API Key")
        }

        guard let endpointURL = URL(string: endpoint) else {
            throw TTSServiceError.invalidURL(endpoint)
        }

        var urlRequest = URLRequest(url: endpointURL)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.timeoutInterval = 30

        let chosenModel = defaultModel.isEmpty ? Self.defaultModelName : defaultModel
        let chosenVoice = request.voice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let voiceID = chosenVoice.isEmpty ? "male-qn-qingse" : chosenVoice

        var voiceSetting: [String: Any] = [
            "voice_id": voiceID,
            "speed": min(max(request.speed, 0.5), 2.0),
            "vol": 1.0,
            "pitch": Int(request.pitch ?? 0)
        ]

        if let emotion = request.emotion, !emotion.isEmpty {
            voiceSetting["emotion"] = emotion
        }

        let payload: [String: Any] = [
            "model": chosenModel,
            "text": trimmed,
            "stream": false,
            "voice_setting": voiceSetting,
            "audio_setting": [
                "sample_rate": 32000,
                "bitrate": 128000,
                "format": request.format.rawValue,
                "channel": 1
            ]
        ]

        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])

        let (data, response) = try await urlSession.data(for: urlRequest)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw TTSServiceError.networkFailure("无效的 HTTP 响应")
        }

        switch httpResponse.statusCode {
        case 200...299:
            let artifact = try parseMiniMaxResponse(data: data, format: request.format)
            return .audio(artifact)
        case 401, 403:
            let msg = String(data: data, encoding: .utf8) ?? "MiniMax API Key 鉴权失败"
            throw TTSServiceError.unauthorized(msg)
        case 429:
            let msg = String(data: data, encoding: .utf8) ?? "MiniMax 请求频率超限(429)"
            throw TTSServiceError.rateLimited(msg)
        default:
            let msg = String(data: data, encoding: .utf8) ?? "HTTP \(httpResponse.statusCode)"
            throw TTSServiceError.serverError(statusCode: httpResponse.statusCode, message: msg)
        }
    }

    func testConnection() async throws {
        let testRequest = TTSSynthesisRequest(
            text: "测试",
            voice: "male-qn-qingse",
            speed: 1.0,
            format: .mp3,
            profileID: UUID()
        )
        _ = try await synthesize(testRequest)
    }

    func voices() async throws -> [TTSVoice] {
        [
            TTSVoice(id: "male-qn-qingse", name: "青涩青年 (推荐叙述)", language: "zh-CN", gender: "男", description: "年轻自然，适合仙侠玄幻"),
            TTSVoice(id: "male-qn-jingying", name: "精英青年", language: "zh-CN", gender: "男", description: "沉稳睿智，适合都市悬疑"),
            TTSVoice(id: "female-shaonv", name: "元气少女", language: "zh-CN", gender: "女", description: "轻快甜美，适合言情轻小说"),
            TTSVoice(id: "female-yujie", name: "御姐成熟", language: "zh-CN", gender: "女", description: "磁性质感，适合女性向大主线"),
            TTSVoice(id: "presenter_male", name: "专业播音男", language: "zh-CN", gender: "男", description: "字正腔圆，专业朗诵"),
            TTSVoice(id: "presenter_female", name: "专业播音女", language: "zh-CN", gender: "女", description: "柔美端庄，新闻广播质感")
        ]
    }

    // MARK: - Internal Parser

    func parseMiniMaxResponse(data: Data, format: TTSAudioFormat) throws -> TTSAudioArtifact {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TTSServiceError.emptyAudioData
        }

        // Check base_resp if available
        if let baseResp = json["base_resp"] as? [String: Any],
           let statusCode = baseResp["status_code"] as? Int,
           statusCode != 0 {
            let statusMsg = baseResp["status_msg"] as? String ?? "MiniMax 错误码 \(statusCode)"
            throw TTSServiceError.serverError(statusCode: statusCode, message: statusMsg)
        }

        guard let dataDict = json["data"] as? [String: Any],
              let audioStr = dataDict["audio"] as? String,
              !audioStr.isEmpty else {
            throw TTSServiceError.emptyAudioData
        }

        // MiniMax returns hex-encoded audio string by default
        if let audioData = Data(hexString: audioStr), !audioData.isEmpty {
            return TTSAudioArtifact(audioData: audioData, format: format)
        } else if let audioData = Data(base64Encoded: audioStr), !audioData.isEmpty {
            return TTSAudioArtifact(audioData: audioData, format: format)
        } else {
            throw TTSServiceError.emptyAudioData
        }
    }
}

private extension Data {
    init?(hexString: String) {
        let clean = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count % 2 == 0 else { return nil }
        var data = Data(capacity: clean.count / 2)
        var index = clean.startIndex
        while index < clean.endIndex {
            let nextIndex = clean.index(index, offsetBy: 2)
            let byteStr = String(clean[index..<nextIndex])
            guard let byte = UInt8(byteStr, radix: 16) else { return nil }
            data.append(byte)
            index = nextIndex
        }
        self = data
    }
}
