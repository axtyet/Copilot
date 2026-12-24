//
//  MiMoTTSProvider.swift
//  mtsk
//
//  Created by Antigravity on 2026/9/18.
//

import Foundation

/// MiMo 音色描述（单一 Voice Catalog：Settings 与 Provider 共用同一定义，消除数据漂移）。
struct MiMoVoiceDescriptor: Sendable, Equatable {
    /// 稳定 ID（对外/存储均可使用，见 `apiVoiceName` 归一化）。
    let id: String
    /// 发往 MiMo API 的 voice 名。
    let apiValue: String
    /// 设置页展示名。
    let displayName: String
    let gender: String?
    let description: String?
}

final class MiMoTTSProvider: TTSProvider, Sendable {
    let id: String
    let displayName: String
    let kind: TTSProviderKind = .mimo
    let capabilities: TTSProviderCapabilities
    let credentialSchema: [TTSCredentialDescriptor]

    let endpoint: String
    let defaultModel: String
    let apiKeyProvider: @Sendable () -> String
    private let urlSession: URLSession

    static let defaultEndpoint = "https://api.xiaomimimo.com/v1/chat/completions"
    static let defaultModelName = "mimo-v2.5-tts"
    static let defaultUserInstruction = "请朗读以下内容"

    /// Only models known to support MiMo V2.5 Director Mode consume director instructions.
    /// Legacy or arbitrary custom model names configured under a BYOK MiMo profile safely fall back.
    static func supportsDirectorContext(model: String) -> Bool {
        let normalized = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let effective = normalized.isEmpty ? defaultModelName : normalized
        return effective == "mimo-v2.5-tts"
            || effective.hasPrefix("mimo-v2.5-tts-")
            || effective == "mimo-v2-5-tts"
            || effective.hasPrefix("mimo-v2-5-tts-")
    }

    // MARK: - Single Voice Catalog (PR-A P2)

    /// 全项目唯一的 MiMo 音色定义。设置页直接读取此表，不再手写第二套。
    /// `apiValue` 同时作为 Picker tag，历史已存的中文名/英文 id 经 `apiVoiceName` 归一化后继续可用。
    static let catalogVoices: [MiMoVoiceDescriptor] = [
        MiMoVoiceDescriptor(id: "bingtang", apiValue: "冰糖", displayName: "冰糖 (温柔女声)", gender: "女", description: "吐字清晰自然，推荐小说叙述"),
        MiMoVoiceDescriptor(id: "moli", apiValue: "茉莉", displayName: "茉莉 (知性女声)", gender: "女", description: "柔和温暖"),
        MiMoVoiceDescriptor(id: "suda", apiValue: "苏打", displayName: "苏打 (元气男声)", gender: "男", description: "活力充沛"),
        MiMoVoiceDescriptor(id: "baihua", apiValue: "白桦", displayName: "白桦 (沉稳男声)", gender: "男", description: "声线磁性厚重，适合悬疑历史"),
    ]

    /// 将任意历史/别名音色值归一化为 API voice 名。
    static func apiVoiceName(for rawVoice: String?) -> String {
        let chosenVoice = rawVoice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch chosenVoice {
        case "bingtang", "冰糖", "": return "冰糖"
        case "moli", "茉莉": return "茉莉"
        case "suda", "苏打": return "苏打"
        case "baihua", "白桦": return "白桦"
        // 历史别名（旧 voices() 列表）：映射到最接近的现行音色
        case "xiaoxian": return "冰糖"
        case "xiaohe": return "苏打"
        case "chaochao": return "白桦"
        default: return chosenVoice
        }
    }

    init(
        id: String = "mimo-tts",
        displayName: String = "小米 MiMo",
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
        self.credentialSchema = TTSProviderKind.mimo.defaultCredentialSchema
        let supportsV25 = Self.supportsDirectorContext(model: self.defaultModel)
        self.capabilities = TTSProviderCapabilities(
            supportsStreaming: false,
            supportsVoiceList: true,
            supportsVoiceClone: false,
            supportsSSML: false,
            supportsEmotion: true,
            supportsPitch: false,
            supportsTimestamps: false,
            supportsDirectorContext: supportsV25,
            supportsContinuousSynthesis: supportsV25,
            maxInputLength: 1000
        )
    }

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
        let effectiveModel = trimmedModel.isEmpty ? defaultModel : trimmedModel
        guard Self.supportsDirectorContext(model: effectiveModel) else { return nil }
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
        let effectiveModel = trimmedModel.isEmpty ? defaultModel : trimmedModel
        guard Self.supportsDirectorContext(model: effectiveModel) else { return trimmed }
        return Self.sanitizedSpokenText(trimmed)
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
            throw TTSServiceError.unconfigured("未填写 MiMo API Key")
        }

        guard let endpointURL = URL(string: endpoint) else {
            throw TTSServiceError.invalidURL(endpoint)
        }

        var urlRequest = URLRequest(url: endpointURL)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue(apiKey, forHTTPHeaderField: "api-key")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.timeoutInterval = 30

        let requestedModel = request.model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let chosenModel = !requestedModel.isEmpty
            ? requestedModel
            : (defaultModel.isEmpty ? Self.defaultModelName : defaultModel)
        let voiceName = Self.apiVoiceName(for: request.voice)

        urlRequest.httpBody = try Self.synthesisBody(request, model: chosenModel, voice: voiceName)
        let (data, response) = try await urlSession.data(for: urlRequest)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw TTSServiceError.networkFailure("无效的 HTTP 响应")
        }

        switch httpResponse.statusCode {
        case 200...299:
            let artifact = try parseMiMoResponse(data: data, format: request.format)
            return .audio(artifact)
        case 401, 403:
            let msg = String(data: data, encoding: .utf8) ?? "API Key 鉴权未通过"
            throw TTSServiceError.unauthorized(msg)
        case 402:
            throw TTSServiceError.unauthorized("小米 MiMo 账户余额不足或额度已用尽 (402)，请在设置中配置自定义 Key")
        case 429:
            let msg = String(data: data, encoding: .utf8) ?? "请求频率超限"
            throw TTSServiceError.rateLimited(msg)
        default:
            let msg = String(data: data, encoding: .utf8) ?? "HTTP \(httpResponse.statusCode)"
            throw TTSServiceError.serverError(statusCode: httpResponse.statusCode, message: msg)
        }
    }

    /// MiMo V2.5 treats `（）`, `()`, and `[]` inside `assistant` text as inline audio/style tags.
    /// When explicitly opted in (`request.sanitizeAudioTagBrackets == true`), strip those bracket
    /// delimiters on the wire payload so literal novel prose (such as author notes or `[系统提示：...]`)
    /// is spoken completely without mutating `SpeechSegment.text` or UTF-16 ranges.
    static func sanitizedSpokenText(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains(where: { "（）()[]".contains($0) }) else {
            return trimmed
        }
        let punctuationOrSpace: Set<Character> = [
            " ", "\t", "\n", "，", ",", "。", ".", "！", "!", "？", "?", "；", ";", "：", ":", "、", "—", "…",
            "“", "”", "‘", "’", "\"", "'", "「", "」", "『", "』", "【", "】"
        ]
        func isASCIIAlphaNum(_ ch: Character) -> Bool {
            ch.isASCII && (ch.isLetter || ch.isNumber)
        }
        let chars = Array(trimmed)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        for idx in chars.indices {
            let ch = chars[idx]
            if ch == "（" || ch == "(" || ch == "[" {
                if let prev = out.last, isASCIIAlphaNum(prev),
                   let next = chars[(idx + 1)...].first(where: { !"（）()[]".contains($0) }),
                   isASCIIAlphaNum(next) {
                    out.append(" ")
                }
                continue
            }
            if ch == "）" || ch == ")" || ch == "]" {
                if let prev = out.last, !punctuationOrSpace.contains(prev),
                   let next = chars[(idx + 1)...].first(where: { !"（）()[]".contains($0) }),
                   !punctuationOrSpace.contains(next) {
                    if ch == "]" {
                        out.append(prev.isASCII && next.isASCII ? " " : "，")
                    } else if isASCIIAlphaNum(prev) && isASCIIAlphaNum(next) {
                        out.append(" ")
                    }
                }
                continue
            }
            out.append(ch)
        }
        let cleaned = String(out).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? trimmed : cleaned
    }

    static func synthesisBody(_ request: TTSSynthesisRequest, model chosenModel: String, voice voiceName: String) throws -> Data {
        let trimmed = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TTSServiceError.emptyAudioData }
        let supportsDirector = Self.supportsDirectorContext(model: chosenModel)
        let spokenText = (supportsDirector && request.sanitizeAudioTagBrackets)
            ? Self.sanitizedSpokenText(trimmed)
            : trimmed
        var audioDict: [String: Any] = [
            "voice": voiceName,
            "format": request.format.rawValue
        ]

        if let emotion = request.emotion, !emotion.isEmpty {
            audioDict["emotion"] = emotion
        }
        if request.speed != 1.0 {
            audioDict["speed"] = min(max(request.speed, 0.5), 2.0)
        }

        let userInstruction: String
        if supportsDirector {
            if let resolved = request.resolvedDirectorInstruction,
               !resolved.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                userInstruction = resolved.instruction
            } else if let context = request.directorContext {
                let rendered = context.useAdaptivePolicy
                    ? SpeechMiMoDirectorPromptRenderer.renderAdaptive(context, text: trimmed)
                    : SpeechMiMoDirectorPromptRenderer.render(context)
                userInstruction = rendered?.instruction ?? Self.defaultUserInstruction
            } else {
                userInstruction = Self.defaultUserInstruction
            }
        } else {
            userInstruction = Self.defaultUserInstruction
        }

        let payload: [String: Any] = [
            "model": chosenModel,
            "messages": [
                [
                    "role": "user",
                    "content": userInstruction
                ],
                [
                    "role": "assistant",
                    "content": spokenText
                ]
            ],
            "audio": audioDict
        ]

        return try JSONSerialization.data(withJSONObject: payload)
    }

    func testConnection() async throws {
        let testRequest = TTSSynthesisRequest(
            text: "连接测试",
            voice: "bingtang",
            speed: 1.0,
            format: .mp3,
            profileID: UUID()
        )
        _ = try await synthesize(testRequest)
    }

    func voices() async throws -> [TTSVoice] {
        Self.catalogVoices.map { v in
            TTSVoice(
                id: v.id,
                name: "\(v.displayName)",
                language: "zh-CN",
                gender: v.gender,
                description: v.description
            )
        }
    }

    // MARK: - Internal Parser

    func parseMiMoResponse(data: Data, format: TTSAudioFormat) throws -> TTSAudioArtifact {
        try Self.decodedAudio(data, format: format)
    }

    static func decodedAudio(_ data: Data, format: TTSAudioFormat) throws -> TTSAudioArtifact {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any],
              let audio = message["audio"] as? [String: Any],
              let base64String = audio["data"] as? String,
              let audioData = Data(base64Encoded: base64String),
              !audioData.isEmpty else {
            throw TTSServiceError.emptyAudioData
        }

        return TTSAudioArtifact(audioData: audioData, format: format)
    }
}
