//
//  XunfeiTTSProvider.swift
//  mtsk
//
//  Created by Antigravity on 2026/9/18.
//

import CryptoKit
import Foundation

enum XunfeiEngine: String, CaseIterable, Identifiable, Sendable {
    case onlineTTS = "onlineTTS"
    case superSmartTTS = "superSmartTTS"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .onlineTTS: return "讯飞在线语音 (经典)"
        case .superSmartTTS: return "星火超拟人语音"
        }
    }
}

final class XunfeiTTSProvider: TTSProvider, Sendable {
    let id: String
    let displayName: String
    let kind: TTSProviderKind = .xunfei
    let capabilities: TTSProviderCapabilities
    let credentialSchema: [TTSCredentialDescriptor]

    let endpoint: String
    let defaultModel: String
    let credentialProvider: @Sendable (String) -> String
    let engine: XunfeiEngine
    private let urlSession: URLSession

    static let defaultEndpoint = "https://api.xfyun.cn/v1/service/v1/tts"

    init(
        id: String = "xunfei-tts",
        displayName: String = "科大讯飞 / 星火",
        endpoint: String = defaultEndpoint,
        defaultModel: String = "",
        engine: XunfeiEngine = .onlineTTS,
        credentialProvider: @escaping @Sendable (String) -> String,
        urlSession: URLSession = .shared
    ) {
        self.id = id
        self.displayName = displayName
        self.endpoint = endpoint.isEmpty ? Self.defaultEndpoint : endpoint
        self.defaultModel = defaultModel
        self.engine = engine
        self.credentialProvider = credentialProvider
        self.urlSession = urlSession
        self.credentialSchema = TTSProviderKind.xunfei.defaultCredentialSchema
        self.capabilities = TTSProviderCapabilities(
            supportsStreaming: false,
            supportsVoiceList: true,
            supportsVoiceClone: false,
            supportsSSML: false,
            supportsEmotion: engine == .superSmartTTS,
            supportsPitch: true,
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
            endpoint: profile.endpoint,
            defaultModel: profile.model,
            engine: profile.model == "superSmartTTS" ? .superSmartTTS : .onlineTTS,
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
        let apiKey = credentialProvider("apiKey").trimmingCharacters(in: .whitespacesAndNewlines)
        let apiSecret = credentialProvider("apiSecret").trimmingCharacters(in: .whitespacesAndNewlines)

        guard !appId.isEmpty else {
            throw TTSServiceError.unconfigured("未填写讯飞 AppID")
        }
        guard !apiKey.isEmpty || !apiSecret.isEmpty else {
            throw TTSServiceError.unconfigured("未填写讯飞 API Key / API Secret")
        }

        guard let endpointURL = URL(string: endpoint) else {
            throw TTSServiceError.invalidURL(endpoint)
        }

        let curTime = String(Int(Date().timeIntervalSince1970))
        let chosenVoice = request.voice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let voiceName = chosenVoice.isEmpty ? "xiaoyan" : chosenVoice

        let speedMapped = Int(min(max(request.speed * 50.0, 1.0), 100.0)) // 0..100 scale

        let paramDict: [String: Any] = [
            "auf": "audio/L16;rate=16000",
            "aue": "lame", // MP3 format
            "voice_name": voiceName,
            "speed": "\(speedMapped)",
            "volume": "50",
            "pitch": "50",
            "engine_type": "intp65"
        ]

        let paramJSONData = try JSONSerialization.data(withJSONObject: paramDict, options: [])
        let paramBase64 = paramJSONData.base64EncodedString()

        // Checksum: MD5(apiKey + curTime + paramBase64)
        let checksumSource = apiKey + curTime + paramBase64
        let checksumHash = Insecure.MD5.hash(data: Data(checksumSource.utf8))
        let checksum = checksumHash.compactMap { String(format: "%02x", $0) }.joined()

        var urlRequest = URLRequest(url: endpointURL)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue(appId, forHTTPHeaderField: "X-Appid")
        urlRequest.setValue(curTime, forHTTPHeaderField: "X-CurTime")
        urlRequest.setValue(paramBase64, forHTTPHeaderField: "X-Param")
        urlRequest.setValue(checksum, forHTTPHeaderField: "X-CheckSum")
        urlRequest.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        urlRequest.timeoutInterval = 30

        var bodyComponents = URLComponents()
        bodyComponents.queryItems = [URLQueryItem(name: "text", value: trimmed)]
        urlRequest.httpBody = bodyComponents.query?.data(using: .utf8)

        let (data, response) = try await urlSession.data(for: urlRequest)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw TTSServiceError.networkFailure("无效的 HTTP 响应")
        }

        // Xunfei REST returns audio directly with Content-Type audio/mpeg or text/plain on error
        let contentType = httpResponse.value(forHTTPHeaderField: "Content-Type") ?? ""

        if contentType.contains("audio") || (data.count > 100 && (data[0] == 0xFF || data[0] == 0x49 || data[0] == 0x52)) {
            return .audio(TTSAudioArtifact(audioData: data, format: .mp3))
        }

        // Check JSON error response
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let codeStr: String
            if let c = json["code"] as? String {
                codeStr = c
            } else if let c = json["code"] as? Int {
                codeStr = "\(c)"
            } else {
                codeStr = ""
            }
            let desc = json["desc"] as? String ?? json["message"] as? String ?? "讯飞接口返回异常"
            if codeStr == "0" || codeStr == "000000" {
                if let audioStr = json["data"] as? String, let decoded = Data(base64Encoded: audioStr) {
                    return .audio(TTSAudioArtifact(audioData: decoded, format: .mp3))
                }
            }
            if codeStr == "10105" || codeStr == "10106" || codeStr == "10107" {
                throw TTSServiceError.unauthorized("讯飞鉴权失败: \(desc) (code: \(codeStr))")
            } else if codeStr == "10110" {
                throw TTSServiceError.rateLimited("讯飞调用量已达限额: \(desc)")
            } else {
                throw TTSServiceError.serverError(statusCode: Int(codeStr) ?? httpResponse.statusCode, message: desc)
            }
        }

        guard !data.isEmpty else {
            throw TTSServiceError.emptyAudioData
        }

        return .audio(TTSAudioArtifact(audioData: data, format: .mp3))
    }

    func testConnection() async throws {
        let testRequest = TTSSynthesisRequest(
            text: "连接测试",
            voice: "xiaoyan",
            speed: 1.0,
            format: .mp3,
            profileID: UUID()
        )
        _ = try await synthesize(testRequest)
    }

    func voices() async throws -> [TTSVoice] {
        [
            TTSVoice(id: "xiaoyan", name: "小燕 (亲切女声 · 经典)", language: "zh-CN", gender: "女", description: "标准自然，朗读流畅"),
            TTSVoice(id: "aisjiuxu", name: "许久 (沉稳男声 · 推荐有声小说)", language: "zh-CN", gender: "男", description: "低沉有感染力，适合玄幻长篇"),
            TTSVoice(id: "aisxping", name: "小萍 (知性女声)", language: "zh-CN", gender: "女", description: "温婉优雅，适合散文随笔"),
            TTSVoice(id: "aisjinger", name: "靖儿 (温柔女声)", language: "zh-CN", gender: "女", description: "细腻温润"),
            TTSVoice(id: "aisbabyxu", name: "许小宝 (活泼童声)", language: "zh-CN", gender: "童声", description: "生动活泼，适合儿童故事"),
            TTSVoice(id: "yefang", name: "叶芳 (故事播音)", language: "zh-CN", gender: "女", description: "情感丰沛，适合叙事剧情")
        ]
    }
}
