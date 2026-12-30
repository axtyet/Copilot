import Foundation
import Testing
@testable import mtsk

/// G01：云端同意检查覆盖合成（含预取、试听）、查询与连接测试；
/// 拒绝、撤销同意与更换端点后不发送受限请求。
@Suite("云端语音同意检查", .serialized)
struct CloudTTSConsentTests {
    @Test
    func ungrantedCloudProfileBlocksEveryEntry() async {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let consent = CloudTTSConsentStore(defaults: defaults)
        let base = RecordingConsentProvider()
        let profile = makeProfile()
        let wrapper = ConsentCheckingTTSProvider(base: base, profile: profile, consent: consent)
        let request = TTSSynthesisRequest(text: "测试正文")

        #expect(!consent.isGranted(for: profile))
        await expectConsentRequired { _ = try await wrapper.synthesize(request) }
        await expectConsentRequired { try await wrapper.testConnection() }
        await expectConsentRequired { _ = try await wrapper.voices() }
        #expect(base.calls.isEmpty)
    }

    @Test
    func grantAllowsRequestsAndRevokeBlocksAgain() async throws {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let consent = CloudTTSConsentStore(defaults: defaults)
        let base = RecordingConsentProvider()
        let profile = makeProfile()
        let wrapper = ConsentCheckingTTSProvider(base: base, profile: profile, consent: consent)
        let request = TTSSynthesisRequest(text: "测试正文")

        consent.grant(for: profile)
        #expect(consent.isGranted(for: profile))
        _ = try await wrapper.synthesize(request)
        try await wrapper.testConnection()
        _ = try await wrapper.voices()
        #expect(base.calls == ["synthesize", "testConnection", "voices"])

        consent.revokeAll()
        #expect(!consent.isGranted(for: profile))
        await expectConsentRequired { _ = try await wrapper.synthesize(request) }
        await expectConsentRequired { try await wrapper.testConnection() }
        await expectConsentRequired { _ = try await wrapper.voices() }
        #expect(base.calls == ["synthesize", "testConnection", "voices"])
    }

    @Test
    func endpointChangeRequiresFreshConsent() async throws {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let consent = CloudTTSConsentStore(defaults: defaults)
        let base = RecordingConsentProvider()
        let original = makeProfile(endpoint: "https://fish.example/v1/tts")
        let changed = makeProfile(endpoint: "https://fish2.example/v1/tts")

        consent.grant(for: original)
        #expect(consent.isGranted(for: original))
        #expect(!consent.isGranted(for: changed))

        let wrapper = ConsentCheckingTTSProvider(base: base, profile: changed, consent: consent)
        let request = TTSSynthesisRequest(text: "测试正文")
        await expectConsentRequired { _ = try await wrapper.synthesize(request) }
        #expect(base.calls.isEmpty)

        consent.grant(for: changed)
        _ = try await wrapper.synthesize(request)
        #expect(base.calls == ["synthesize"])
        #expect(consent.isGranted(for: original))
    }

    @Test
    func nonCloudProfileNeedsNoConsent() async throws {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let consent = CloudTTSConsentStore(defaults: defaults)
        let base = RecordingConsentProvider()
        let profile = makeProfile(kind: .system, endpoint: "")
        let wrapper = ConsentCheckingTTSProvider(base: base, profile: profile, consent: consent)

        #expect(consent.isGranted(for: profile))
        _ = try await wrapper.synthesize(TTSSynthesisRequest(text: "测试正文"))
        #expect(base.calls == ["synthesize"])
    }

    // MARK: - Helpers

    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "CloudTTSConsentTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    private func makeProfile(
        kind: TTSProviderKind = .fishAudio,
        endpoint: String = "https://fish.example/v1/tts"
    ) -> TTSProviderProfile {
        TTSProviderProfile(
            name: "Fixture",
            kind: kind,
            endpoint: endpoint,
            model: kind == .system ? "" : "s2.1-pro-free"
        )
    }

    private func expectConsentRequired(_ operation: () async throws -> Void) async {
        do {
            try await operation()
            Issue.record("未授权时应抛出 CloudTTSConsentRequired")
        } catch is CloudTTSConsentRequired {
            // expected
        } catch {
            Issue.record("应抛出 CloudTTSConsentRequired，实际 \(error)")
        }
    }
}

private final class RecordingConsentProvider: TTSProvider, @unchecked Sendable {
    let id = "recording-consent"
    let displayName = "Recording Consent"
    let kind: TTSProviderKind = .fishAudio

    private let lock = NSLock()
    private var recorded: [String] = []

    var calls: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func synthesize(_ request: TTSSynthesisRequest) async throws -> TTSSynthesisOutput {
        record("synthesize")
        return .audio(TTSAudioArtifact(audioData: Data([0x49, 0x44, 0x33])))
    }

    func testConnection() async throws {
        record("testConnection")
    }

    func voices() async throws -> [TTSVoice] {
        record("voices")
        return []
    }

    private func record(_ name: String) {
        lock.lock()
        recorded.append(name)
        lock.unlock()
    }
}
