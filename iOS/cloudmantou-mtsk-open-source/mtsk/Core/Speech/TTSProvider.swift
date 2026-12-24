//
//  TTSProvider.swift
//  mtsk
//
//  Created by Antigravity on 2026/9/18.
//

import Foundation

enum TTSAudioFormat: String, Codable, CaseIterable, Sendable {
    case mp3 = "mp3"
    case aac = "aac"
    case opus = "opus"
    case flac = "flac"
    case wav = "wav"
    case pcm = "pcm"

    var fileExtension: String {
        rawValue
    }

    var mimeType: String {
        switch self {
        case .mp3: return "audio/mpeg"
        case .aac: return "audio/aac"
        case .opus: return "audio/opus"
        case .flac: return "audio/flac"
        case .wav: return "audio/wav"
        case .pcm: return "audio/x-pcm"
        }
    }

    struct SniffResult: Equatable, Sendable {
        let format: TTSAudioFormat
        let fileExtension: String
    }

    static let candidateCacheExtensions: [String] = ["mp3", "m4a", "aac", "wav", "flac", "opus", "pcm"]

    /// 通过文件头魔数识别真实音频容器，避免服务端返回格式与请求扩展名不一致时 `AVURLAsset` 解码失败。
    static func sniff(in data: Data) -> SniffResult? {
        guard data.count >= 4 else { return nil }
        let bytes = [UInt8](data.prefix(12))

        if bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 { // "ID3"
            return SniffResult(format: .mp3, fileExtension: "mp3")
        }
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46, // "RIFF"
           bytes[8] == 0x57, bytes[9] == 0x41, bytes[10] == 0x56, bytes[11] == 0x45 { // "WAVE"
            return SniffResult(format: .wav, fileExtension: "wav")
        }
        if bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43 { // "fLaC"
            return SniffResult(format: .flac, fileExtension: "flac")
        }
        if bytes[0] == 0x4F, bytes[1] == 0x67, bytes[2] == 0x67, bytes[3] == 0x53 { // "OggS"
            return SniffResult(format: .opus, fileExtension: "opus")
        }
        if bytes.count >= 8,
           bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 { // "ftyp" (M4A/MP4)
            return SniffResult(format: .aac, fileExtension: "m4a")
        }
        if bytes[0] == 0xFF {
            if (bytes[1] & 0xF6) == 0xF0 {
                return SniffResult(format: .aac, fileExtension: "aac")
            }
            if (bytes[1] & 0xE6) == 0xE2 {
                return SniffResult(format: .mp3, fileExtension: "mp3")
            }
        }
        return nil
    }
}

struct TTSAudioArtifact: Sendable {
    let audioData: Data
    let format: TTSAudioFormat
    let duration: TimeInterval?
    let fileURL: URL?

    init(audioData: Data, format: TTSAudioFormat = .mp3, duration: TimeInterval? = nil, fileURL: URL? = nil) {
        self.audioData = audioData
        self.format = format
        self.duration = duration
        self.fileURL = fileURL
    }
}

enum TTSSynthesisOutput: Sendable {
    case audio(TTSAudioArtifact)
    case system(text: String, voiceIdentifier: String, speed: Double, pitch: Double)
}

struct TTSVoice: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let language: String?
    let gender: String?
    let description: String?

    init(
        id: String,
        name: String,
        language: String? = "zh-CN",
        gender: String? = nil,
        description: String? = nil
    ) {
        self.id = id
        self.name = name
        self.language = language
        self.gender = gender
        self.description = description
    }
}

struct TTSProviderCapabilities: Sendable {
    let supportsStreaming: Bool
    let supportsVoiceList: Bool
    let supportsVoiceClone: Bool
    let supportsSSML: Bool
    let supportsEmotion: Bool
    let supportsPitch: Bool
    let supportsTimestamps: Bool
    let supportsDirectorContext: Bool
    let supportsContinuousSynthesis: Bool
    let maxInputLength: Int?

    init(
        supportsStreaming: Bool = false,
        supportsVoiceList: Bool = false,
        supportsVoiceClone: Bool = false,
        supportsSSML: Bool = false,
        supportsEmotion: Bool = false,
        supportsPitch: Bool = false,
        supportsTimestamps: Bool = false,
        supportsDirectorContext: Bool = false,
        supportsContinuousSynthesis: Bool = false,
        maxInputLength: Int? = nil
    ) {
        self.supportsStreaming = supportsStreaming
        self.supportsVoiceList = supportsVoiceList
        self.supportsVoiceClone = supportsVoiceClone
        self.supportsSSML = supportsSSML
        self.supportsEmotion = supportsEmotion
        self.supportsPitch = supportsPitch
        self.supportsTimestamps = supportsTimestamps
        self.supportsDirectorContext = supportsDirectorContext
        self.supportsContinuousSynthesis = supportsContinuousSynthesis
        self.maxInputLength = maxInputLength
    }
}

struct TTSSynthesisRequest: Sendable, Equatable {
    let text: String
    let voice: String?
    let model: String?
    let speed: Double
    let pitch: Double?
    let emotion: String?
    let language: String?
    let format: TTSAudioFormat
    let sampleRate: Int?
    let profileID: UUID
    let directorContext: SpeechDirectorContext?
    let resolvedDirectorInstruction: SpeechResolvedDirectorInstruction?
    let sanitizeAudioTagBrackets: Bool

    init(
        text: String,
        voice: String? = nil,
        model: String? = nil,
        speed: Double = 1.0,
        pitch: Double? = nil,
        emotion: String? = nil,
        language: String? = "zh-CN",
        format: TTSAudioFormat = .mp3,
        sampleRate: Int? = nil,
        profileID: UUID = UUID(),
        directorContext: SpeechDirectorContext? = nil,
        resolvedDirectorInstruction: SpeechResolvedDirectorInstruction? = nil,
        sanitizeAudioTagBrackets: Bool = false
    ) {
        self.text = text
        self.voice = voice
        self.model = model
        self.speed = speed
        self.pitch = pitch
        self.emotion = emotion
        self.language = language
        self.format = format
        self.sampleRate = sampleRate
        self.profileID = profileID
        self.directorContext = directorContext
        self.resolvedDirectorInstruction = resolvedDirectorInstruction
        self.sanitizeAudioTagBrackets = sanitizeAudioTagBrackets
    }
}

enum TTSServiceError: LocalizedError, Sendable, Equatable {
    case unconfigured(String)
    case invalidURL(String)
    case unauthorized(String)
    case rateLimited(String)
    case serverError(statusCode: Int, message: String)
    case emptyAudioData
    case networkFailure(String)
    case unsupportedFormat(String)
    case synthesisFailed(String)

    /// Provider error bodies can echo the input text, authorization or an entire URL.
    /// Keep the actionable failure class and status without persisting those payloads.
    var diagnosticReason: String {
        switch self {
        case .invalidURL: return "无效的服务地址"
        case .unauthorized(let message):
            if message.contains("(402)") || message.localizedCaseInsensitiveContains("insufficient_quota") {
                return "语音服务余额或额度不足"
            }
            return "语音服务鉴权失败"
        case .rateLimited: return "HTTP 429 语音服务限流"
        case .serverError(let status, let message):
            // Only include known machine codes, never the response body.
            let codes = ["model_not_found", "invalid_model", "voice_not_found", "invalid_voice", "insufficient_quota", "content_policy_violation"]
            if let code = codes.first(where: { message.localizedCaseInsensitiveContains($0) }) { return "HTTP \(status) \(code)" }
            return "HTTP \(status) 服务端错误"
        case .emptyAudioData: return "返回的音频为空"
        case .networkFailure(let message):
            return message.localizedCaseInsensitiveContains("timed out") || message.contains("超时") ? "网络请求超时" : "网络请求失败"
        case .unsupportedFormat: return "无法解码音频格式"
        case .unconfigured(let reason):
            if reason.contains("角色的语音配置") { return "角色的语音配置已删除或停用" }
            if reason.contains("授权") { return "语音服务未授权" }
            return "语音服务配置未就绪"
        case .synthesisFailed(let reason):
            if reason.hasPrefix("所选系统声音当前不可用") { return "所选系统声音当前不可用" }
            if reason.hasPrefix("离线语音模型初始化失败") { return "离线语音模型初始化失败" }
            if reason.hasPrefix("离线语音包缺少必要文件") { return "离线语音包缺少必要文件" }
            if reason.hasPrefix("文件校验失败") { return "离线语音包文件校验失败" }
            if reason.hasPrefix("TTS 响应类型") { return "返回的音频类型与语音包规则不符" }
            if reason.hasPrefix("TTS 返回了非音频文本") || reason.hasPrefix("TTS 服务端返回错误内容") { return "语音服务返回非音频内容" }
            let fixedReasons = ["离线模型未生成有效音频采样", "该语音包缺少离线模型配置", "当前构建未链接 SherpaOnnx 推理引擎",
                                "当前构建未包含 SherpaOnnx 运行时", "系统朗读被中断", "音频未能播放至结尾", "音频解码失败",
                                "音频播放中断", "音频采样率无效", "音频时长为空", "音频数据播放失败", "音频队列播放失败"]
            if fixedReasons.contains(reason) { return reason }
            return "语音合成或音频播放失败"
        }
    }

    var errorDescription: String? {
        switch self {
        case .unconfigured(let reason):
            return "TTS 配置未就绪: \(reason)"
        case .invalidURL(let url):
            return "无效的 TTS 服务地址: \(url)"
        case .unauthorized(let message):
            return "API Key 鉴权失败: \(message)"
        case .rateLimited(let message):
            return "TTS 达到频率限制(429): \(message)"
        case .serverError(let code, let message):
            return "TTS 服务端返回错误 (\(code)): \(message)"
        case .emptyAudioData:
            return "TTS 服务端未返回有效音频数据"
        case .networkFailure(let message):
            return "TTS 网络请求失败: \(message)"
        case .unsupportedFormat(let format):
            return "不支持的音频格式: \(format)"
        case .synthesisFailed(let message):
            return "语音合成失败: \(message)"
        }
    }
}

protocol TTSProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    var kind: TTSProviderKind { get }
    var capabilities: TTSProviderCapabilities { get }
    var credentialSchema: [TTSCredentialDescriptor] { get }

    func synthesize(_ request: TTSSynthesisRequest) async throws -> TTSSynthesisOutput
    func testConnection() async throws
    func voices() async throws -> [TTSVoice]
    func resolvedDirectorInstruction(
        for context: SpeechDirectorContext,
        model: String?
    ) -> SpeechResolvedDirectorInstruction?
    func resolvedDirectorInstruction(
        for context: SpeechDirectorContext,
        text: String,
        model: String?
    ) -> SpeechResolvedDirectorInstruction?
    func effectiveSpokenText(
        for text: String,
        model: String?,
        sanitizeAudioTagBrackets: Bool
    ) -> String
}

extension TTSProvider {
    var capabilities: TTSProviderCapabilities { TTSProviderCapabilities() }
    var credentialSchema: [TTSCredentialDescriptor] { kind.defaultCredentialSchema }

    func testConnection() async throws {}
    func voices() async throws -> [TTSVoice] { [] }
    func resolvedDirectorInstruction(
        for context: SpeechDirectorContext,
        model: String?
    ) -> SpeechResolvedDirectorInstruction? { nil }
    func resolvedDirectorInstruction(
        for context: SpeechDirectorContext,
        text: String,
        model: String?
    ) -> SpeechResolvedDirectorInstruction? {
        resolvedDirectorInstruction(for: context, model: model)
    }
    func effectiveSpokenText(
        for text: String,
        model: String?,
        sanitizeAudioTagBrackets: Bool
    ) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func synthesize(text: String, voice: String = "", speed: Double = 1.0) async throws -> TTSSynthesisOutput {
        try await synthesize(
            TTSSynthesisRequest(
                text: text,
                voice: voice.isEmpty ? nil : voice,
                speed: speed,
                profileID: UUID()
            )
        )
    }
}
