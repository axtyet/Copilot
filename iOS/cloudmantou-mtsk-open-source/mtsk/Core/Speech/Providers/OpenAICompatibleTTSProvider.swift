//
//  OpenAICompatibleTTSProvider.swift
//  mtsk
//
//  Created by Antigravity on 2026/9/18.
//

import Foundation

/// 远端列表接口（`/v1/models`、`/v1/audio/voices`）的结果。
///
/// `.endpointUnsupported` 是**正常业务分支**：服务端没有这个端点时回退内置音色 /
/// 手动填写模型名，不该先抛错再靠嗅探状态码把它认回来。
/// 其余失败（401/403、429、5xx、超时、非 HTTP 响应）一律抛 `TTSServiceError`，
/// 让界面能说出「该改地址、换 Key 还是查网络」。
private enum RemoteListResult<Value> {
    case list(Value)
    case endpointUnsupported
}

/// 连接测试（`testConnectionOutcome()`）的结果。
///
/// 合成是否真的跑通由**抛错**表达；这里只带两件界面需要如实说出口的事：
/// 实际用了哪个音色，以及音色目录是不是**临时**没拿到。
struct OpenAICompatibleConnectionTestOutcome: Sendable, Equatable {
    /// 实际用于合成测试的音色；nil 表示交给 `synthesize` 自己回落。
    let testedVoice: String?
    /// 音色目录（`GET /v1/audio/voices`）**临时**不可用的原因。
    ///
    /// 非 nil 时合成仍然真跑过一次并成功，连接测试算通过；但界面必须如实提示
    /// 「音色列表暂不可用」，不能假装目录正常。服务端本来就没有这个端点
    /// （404/405/501）属于正常分支，这里保持 nil。
    let voiceListUnavailableReason: TTSServiceError?
}

final class OpenAICompatibleTTSProvider: TTSProvider, Sendable {
    let id: String
    let displayName: String
    let kind: TTSProviderKind = .openAICompatible
    let capabilities: TTSProviderCapabilities
    let credentialSchema: [TTSCredentialDescriptor]

    let baseURL: String
    let defaultModel: String
    let configuredVoice: String
    let apiKeyProvider: @Sendable () -> String
    private let urlSession: URLSession

    init(
        id: String = "openai-tts",
        displayName: String = "OpenAI 兼容协议",
        baseURL: String = "https://api.openai.com/v1",
        defaultModel: String = "tts-1",
        configuredVoice: String = "",
        apiKeyProvider: @escaping @Sendable () -> String,
        urlSession: URLSession = .shared
    ) {
        self.id = id
        self.displayName = displayName
        self.baseURL = baseURL
        self.defaultModel = defaultModel
        self.configuredVoice = configuredVoice.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKeyProvider = apiKeyProvider
        self.urlSession = urlSession
        self.credentialSchema = TTSProviderKind.openAICompatible.defaultCredentialSchema
        self.capabilities = TTSProviderCapabilities(
            supportsStreaming: false,
            supportsVoiceList: true,
            supportsVoiceClone: false,
            supportsSSML: false,
            supportsEmotion: false,
            supportsPitch: false,
            supportsTimestamps: false,
            maxInputLength: 4096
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
            baseURL: profile.endpoint.isEmpty ? "https://api.openai.com/v1" : profile.endpoint,
            defaultModel: profile.model,
            configuredVoice: profile.voice,
            apiKeyProvider: { [profile] in
                profile.loadCredential("apiKey", from: secureStore)
            },
            urlSession: urlSession
        )
    }

    static func resolveEndpointURL(from baseURL: String) -> URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasSuffix("/audio/speech") || trimmed.hasSuffix("/audio/speech/") {
            return URL(string: trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        }

        let cleanBase = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if cleanBase.hasSuffix("/v1") {
            return URL(string: "\(cleanBase)/audio/speech")
        }
        return URL(string: "\(cleanBase)/v1/audio/speech")
    }

    func synthesize(_ request: TTSSynthesisRequest) async throws -> TTSSynthesisOutput {
        let trimmed = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TTSServiceError.emptyAudioData
        }

        let apiKey = apiKeyProvider().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            throw TTSServiceError.unconfigured("未填写 API Key")
        }

        guard let endpointURL = Self.resolveEndpointURL(from: baseURL) else {
            throw TTSServiceError.invalidURL(baseURL)
        }

        var urlRequest = URLRequest(url: endpointURL)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.timeoutInterval = 30

        let selectedModel = defaultModel.isEmpty ? "tts-1" : defaultModel
        let requestedVoice = request.voice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let selectedVoice = !requestedVoice.isEmpty
            ? requestedVoice
            : (!configuredVoice.isEmpty ? configuredVoice : "alloy")

        let payload: [String: Any] = [
            "model": selectedModel,
            "input": trimmed,
            "voice": selectedVoice,
            "response_format": request.format.rawValue,
            "speed": min(max(request.speed, 0.25), 4.0)
        ]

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
            let msg = String(data: data, encoding: .utf8) ?? "API Key 鉴权失败"
            throw TTSServiceError.unauthorized(msg)
        case 429:
            let msg = String(data: data, encoding: .utf8) ?? "请求超限，触发频率限制(429)"
            throw TTSServiceError.rateLimited(msg)
        default:
            let msg = String(data: data, encoding: .utf8) ?? "HTTP 状态码 \(httpResponse.statusCode)"
            throw TTSServiceError.serverError(statusCode: httpResponse.statusCode, message: msg)
        }
    }

    func testConnection() async throws {
        _ = try await testConnectionOutcome()
    }

    /// 连接测试：**音色目录与合成解耦**——目录拿不到并不能证明合成不可用。
    ///
    /// - 配置了音色：不 GET，直接用配置音色做真实合成。
    /// - 未配置音色：GET 一次 `/v1/audio/voices`（不重试）
    ///   - 拿到列表：用列表第一个音色（自建服务只认自己的音色）。
    ///   - 端点不存在（404/405/501）：用默认 `alloy` 做真实合成。
    ///   - 目录**临时**故障（5xx / 408 / 超时 / 网络错误）：**不重试目录**，仍用默认
    ///     `alloy` 做一次真实合成；合成成功即通过，但结果带上 `voiceListUnavailableReason`。
    ///   - 鉴权 / 限流（401/403/429）、其他 4xx、地址无效：**不重试、也不静默降级去合成**，
    ///     直接按可区分的原因失败——降级会把「Key 不对 / 被限流」报成「合成失败」。
    /// - POST 失败一律抛出，不算成功；GET 与 POST 各最多一次。
    func testConnectionOutcome() async throws -> OpenAICompatibleConnectionTestOutcome {
        // A self-hosted service may only accept its custom voices. Prefer
        // the configured selection; when none is selected, use a voice the
        // server actually advertises instead of assuming OpenAI's "alloy".
        let voice: String?
        var voiceListUnavailableReason: TTSServiceError?
        if !configuredVoice.isEmpty {
            voice = configuredVoice
        } else {
            do {
                switch try await fetchRemoteVoices() {
                case .list(let voices): voice = voices.first?.id
                case .endpointUnsupported: voice = "alloy"
                }
            } catch let error as TTSServiceError where Self.isTransientCatalogFailure(error) {
                // 目录临时不可用 ≠ 合成不可用：保留一次真实合成测试，如实记下目录状态。
                voice = "alloy"
                voiceListUnavailableReason = error
            }
            // 其余错误（401/403/429、其他 4xx、地址无效）原样抛出：不重试、不降级。
        }
        _ = try await synthesize(
            TTSSynthesisRequest(text: "测试", voice: voice, profileID: UUID())
        )
        return OpenAICompatibleConnectionTestOutcome(
            testedVoice: voice,
            voiceListUnavailableReason: voiceListUnavailableReason
        )
    }

    /// 目录**临时**不可用：值得用默认音色再真跑一次合成。
    ///
    /// 401/403/429 是鉴权 / 配额问题，地址无效是配置问题，都不该降级成「合成测试」，
    /// 否则用户看到的错误会从「该换 Key」变成「合成失败」，typed error 就白区分了。
    private static func isTransientCatalogFailure(_ error: TTSServiceError) -> Bool {
        switch error {
        case .serverError(let statusCode, _):
            return statusCode >= 500 || statusCode == 408
        case .networkFailure:
            return true
        case .unauthorized, .rateLimited, .invalidURL, .unconfigured,
             .emptyAudioData, .unsupportedFormat, .synthesisFailed:
            return false
        }
    }

    func voices() async throws -> [TTSVoice] {
        // Prefer the server's own voice list (GET /v1/audio/voices) so
        // self-hosted OpenAI-compatible TTS services can expose their
        // voices for selection. 只有服务端没有这个端点（或列表为空）才回退内置音色；
        // 鉴权 / 限流 / 服务端错误 / 超时必须抛出去，否则用户会选到服务端根本不存在的
        // 内置音色，最后才报成「音色不存在」。
        if case .list(let remote) = try await fetchRemoteVoices(), !remote.isEmpty {
            return remote
        }
        return [
            TTSVoice(id: "alloy", name: "Alloy (中性平衡)", language: "通用", gender: "中性"),
            TTSVoice(id: "echo", name: "Echo (沉稳男声)", language: "通用", gender: "男"),
            TTSVoice(id: "fable", name: "Fable (富有表现力)", language: "通用", gender: "男"),
            TTSVoice(id: "onyx", name: "Onyx (低沉男声)", language: "通用", gender: "男"),
            TTSVoice(id: "nova", name: "Nova (活力女声)", language: "通用", gender: "女"),
            TTSVoice(id: "shimmer", name: "Shimmer (清晰清脆女声)", language: "通用", gender: "女")
        ]
    }

    /// Server-advertised model ids (`GET /v1/models`, OpenAI list shape).
    /// Empty when the service does not expose the endpoint; callers keep
    /// the free-text model field as fallback. 其余失败原样抛出。
    func models() async throws -> [String] {
        guard let url = Self.remoteListURL(from: baseURL, path: "models") else {
            throw TTSServiceError.invalidURL(baseURL)
        }
        guard case .list(let json) = try await fetchRemoteList(url: url) else { return [] }
        let rawList = (json["data"] as? [Any]) ?? (json["models"] as? [Any]) ?? []
        var seen = Set<String>()
        var models: [String] = []
        for item in rawList {
            let id: String
            if let dict = item as? [String: Any] {
                id = (dict["id"] as? String) ?? (dict["name"] as? String) ?? ""
            } else if let string = item as? String {
                id = string
            } else {
                continue
            }
            let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedID.isEmpty, seen.insert(trimmedID).inserted else { continue }
            models.append(trimmedID)
        }
        return models
    }

    static func remoteListURL(from baseURL: String, path: String) -> URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var cleanBase = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if cleanBase.hasSuffix("/audio/speech") {
            cleanBase = String(cleanBase.dropLast("/audio/speech".count))
        }
        let urlString = cleanBase.hasSuffix("/v1")
            ? "\(cleanBase)/\(path)"
            : "\(cleanBase)/v1/\(path)"
        return URL(string: urlString)
    }

    /// 列表类 GET（`/v1/models`、`/v1/audio/voices`）。
    ///
    /// 以前非 2xx、坏 JSON 一律 `return [:]`：401 / 404 / 5xx / 超时在界面上都变成
    /// 同一句「未获取到模型列表」，无从排错。现在端点缺失走 `.endpointUnsupported`
    /// 返回值，其余按状态码抛可区分的 `TTSServiceError`。
    private func fetchRemoteList(url: URL) async throws -> RemoteListResult<[String: Any]> {
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "GET"
        urlRequest.timeoutInterval = 15
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        let apiKey = apiKeyProvider().trimmingCharacters(in: .whitespacesAndNewlines)
        if !apiKey.isEmpty {
            urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: urlRequest)
        } catch let error as URLError where error.code == .timedOut {
            throw TTSServiceError.networkFailure("请求超时")
        } catch {
            throw TTSServiceError.networkFailure(error.localizedDescription)
        }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw TTSServiceError.networkFailure("无效的 HTTP 响应")
        }
        switch httpResponse.statusCode {
        case 200...299:
            // 端点在，但返回的不是 JSON 对象（自建服务常这样）：按「没有可用列表」处理，
            // 仍是正常分支，不当成鉴权失败。
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .list([:])
            }
            return .list(json)
        case 404, 405, 501:
            return .endpointUnsupported
        case 401, 403:
            throw TTSServiceError.unauthorized("HTTP \(httpResponse.statusCode)")
        case 429:
            throw TTSServiceError.rateLimited("HTTP 429")
        default:
            // 不回传响应体：列表接口的错误体可能带鉴权信息或整段 URL。
            throw TTSServiceError.serverError(statusCode: httpResponse.statusCode, message: "列表接口请求失败")
        }
    }

    private func fetchRemoteVoices() async throws -> RemoteListResult<[TTSVoice]> {
        guard let url = Self.remoteListURL(from: baseURL, path: "audio/voices") else {
            throw TTSServiceError.invalidURL(baseURL)
        }
        guard case .list(let json) = try await fetchRemoteList(url: url) else { return .endpointUnsupported }

        let rawList = (json["data"] as? [Any]) ?? (json["voices"] as? [Any]) ?? []
        var seen = Set<String>()
        var voices: [TTSVoice] = []
        for item in rawList {
            let id: String
            let name: String
            if let dict = item as? [String: Any] {
                id = (dict["id"] as? String) ?? (dict["voice"] as? String) ?? ""
                name = (dict["name"] as? String) ?? id
            } else if let string = item as? String {
                id = string
                name = string
            } else {
                continue
            }
            let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedID.isEmpty, seen.insert(trimmedID).inserted else { continue }
            voices.append(TTSVoice(id: trimmedID, name: name.isEmpty ? trimmedID : name, language: "通用", gender: "通用"))
        }
        return .list(voices)
    }
}
