import CryptoKit
import Foundation

/// Explicit permission belongs to a destination and purpose, never to an API key.
/// Locking keeps playback, background prefetch and the UI on the same consent state.
final class CloudTTSConsentStore: @unchecked Sendable {
    static let shared = CloudTTSConsentStore()
    private let defaults: UserDefaults
    private let lock = NSLock()
    private let storageKey = "com.mtsk.tts.cloud-consent.v1"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(for profile: TTSProviderProfile) -> String {
        // A changed endpoint/model, imported rule digest, or future disclosure revision requires fresh consent.
        let ruleDigest = profile.voicePackConfig?.contentFingerprint ?? ""
        let value = "read-aloud-v1|\(profile.isOfficial)|\(profile.kind.rawValue)|\(profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines))|\(profile.model)|\(ruleDigest)"
        return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func isGranted(for profile: TTSProviderProfile) -> Bool {
        guard profile.kind.isCloudProvider else { return true }
        lock.lock()
        defer { lock.unlock() }
        return (defaults.stringArray(forKey: storageKey) ?? []).contains(key(for: profile))
    }

    func grant(for profile: TTSProviderProfile) {
        guard profile.kind.isCloudProvider else { return }
        lock.lock()
        defer { lock.unlock() }
        var keys = Set(defaults.stringArray(forKey: storageKey) ?? [])
        keys.insert(key(for: profile))
        defaults.set(Array(keys), forKey: storageKey)
    }

    func revokeAll() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: storageKey)
    }
}

enum CloudTTSConsentEndpointResolution: Equatable, Sendable {
    case staticHost(String)
    case dynamicHTTPRule
    case invalid

    var canGrantConsent: Bool {
        switch self {
        case .staticHost, .dynamicHTTPRule:
            return true
        case .invalid:
            return false
        }
    }
}

extension TTSProviderProfile {
    var cloudConsentEndpointResolution: CloudTTSConsentEndpointResolution {
        if let host = URL(string: endpoint)?.host, !host.isEmpty {
            return .staticHost(host)
        }
        if kind == .httpTTS, let httpRule = voicePackConfig?.httpRule {
            let extracted = httpRule.extractConsentEndpoint()
            if let host = URL(string: extracted)?.host, !host.isEmpty {
                return .staticHost(host)
            }
            if httpRule.usesDynamicScriptedURL {
                return .dynamicHTTPRule
            }
        }
        return .invalid
    }
}

struct CloudTTSConsentRequired: LocalizedError {
    var errorDescription: String? {
        String(localized: "尚未允许向此云端语音服务发送文字。请打开听书设置确认，或切换系统语音。")
    }
}

/// All factory-created cloud providers check immediately before starting a request,
/// including restored sessions, retries, connection tests and speculative prefetch.
struct ConsentCheckingTTSProvider: TTSProvider {
    let base: any TTSProvider
    let profile: TTSProviderProfile
    let consent: CloudTTSConsentStore

    var id: String { base.id }
    var displayName: String { base.displayName }
    var kind: TTSProviderKind { base.kind }
    var capabilities: TTSProviderCapabilities { base.capabilities }
    var credentialSchema: [TTSCredentialDescriptor] { base.credentialSchema }

    private func checkPermission() throws {
        try Task.checkCancellation()
        guard consent.isGranted(for: profile) else { throw CloudTTSConsentRequired() }
    }

    func synthesize(_ request: TTSSynthesisRequest) async throws -> TTSSynthesisOutput {
        try checkPermission()
        return try await base.synthesize(request)
    }

    func testConnection() async throws {
        try checkPermission()
        try await base.testConnection()
    }

    func voices() async throws -> [TTSVoice] {
        try checkPermission()
        return try await base.voices()
    }

    func resolvedDirectorInstruction(
        for context: SpeechDirectorContext,
        model: String?
    ) -> SpeechResolvedDirectorInstruction? {
        base.resolvedDirectorInstruction(for: context, model: model)
    }

    func resolvedDirectorInstruction(
        for context: SpeechDirectorContext,
        text: String,
        model: String?
    ) -> SpeechResolvedDirectorInstruction? {
        base.resolvedDirectorInstruction(for: context, text: text, model: model)
    }

    func effectiveSpokenText(
        for text: String,
        model: String?,
        sanitizeAudioTagBrackets: Bool
    ) -> String {
        base.effectiveSpokenText(
            for: text,
            model: model,
            sanitizeAudioTagBrackets: sanitizeAudioTagBrackets
        )
    }
}
