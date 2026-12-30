import Foundation
import Testing
@testable import mtsk

/// Android HttpTTS `java.setResponseBase64` compatibility (e.g. MiMo packs
/// whose endpoint returns JSON carrying base64 audio). Exercises the real
/// `HTTPTTSProvider.synthesize` entry with a stubbed transport.
@Suite("HTTP TTS setResponseBase64", .serialized)
struct HTTPTTSSetResponseBase64Tests {

    private final class InMemoryCredentialStore: SecureCredentialStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: Data] = [:]
        func data(for account: String) -> Data? { lock.withLock { storage[account] } }
        func save(_ data: Data, for account: String, accessibility: SecureCredentialAccessibility) -> Bool {
            lock.withLock { storage[account] = data }
            return true
        }
        func remove(account: String) -> Bool {
            lock.withLock { storage.removeValue(forKey: account) }
            return true
        }
    }

    private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
        private static let lock = NSLock()
        private static var body = Data()
        private static var contentType = "application/json"
        private static var statusCode = 200

        static func reset(body: Data, contentType: String = "application/json", statusCode: Int = 200) {
            lock.withLock {
                self.body = body
                self.contentType = contentType
                self.statusCode = statusCode
            }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let (payload, type, status) = Self.lock.withLock { (Self.body, Self.contentType, Self.statusCode) }
            guard let url = request.url,
                  let response = HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": type]
                  ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: payload)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    /// Minimal MP3 frame-sync payload the inspector accepts as .mp3.
    private static let mp3Bytes = Data([0xFF, 0xFB, 0x90, 0x00]) + Data(count: 64)

    private func makeProvider(loginCheckJs: String?) -> HTTPTTSProvider {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let rule = LegadoHTTPTTSRule(
            id: 900,
            name: "Base64 TTS",
            url: "https://tts.example.test/synth?text={{speakText}}",
            contentType: "audio/mpeg",
            loginCheckJs: loginCheckJs
        )
        let profile = TTSProviderProfile(
            name: "Base64 TTS",
            kind: .httpTTS,
            endpoint: "https://tts.example.test",
            voice: "voiceA",
            synthesisOptions: TTSSynthesisOptions(speed: 1.0, format: .mp3),
            voicePackConfig: TTSVoicePackConfig(origin: .legadoHTTPTTS, httpRule: rule, availableVoices: [])
        )
        return HTTPTTSProvider(
            profile: profile,
            secureStore: InMemoryCredentialStore(),
            urlSession: URLSession(configuration: config),
            environment: .current
        )
    }

    private func mimoJSONBody() -> Data {
        let payload: [String: Any] = [
            "choices": [["message": ["audio": ["data": Self.mp3Bytes.base64EncodedString()]]]]
        ]
        return try! JSONSerialization.data(withJSONObject: payload)
    }

    @Test func loginCheckScriptSuppliesBase64AudioFromJSON() async throws {
        StubURLProtocol.reset(body: mimoJSONBody())
        let provider = makeProvider(loginCheckJs: """
        var o = JSON.parse(String(result.body().string()));
        java.setResponseBase64(String(o.choices[0].message.audio.data), 'audio/mpeg');
        """)
        let output = try await provider.synthesize(
            TTSSynthesisRequest(text: "你好", voice: "voiceA", speed: 1.0, format: .mp3)
        )
        guard case .audio(let artifact) = output else {
            Issue.record("expected audio output")
            return
        }
        #expect(artifact.audioData == Self.mp3Bytes)
        #expect(artifact.format == .mp3)
    }

    @Test func scriptThatNeverSetsBase64KeepsExistingBehavior() async throws {
        // JSON body + no override: still rejected as non-audio, unchanged.
        StubURLProtocol.reset(body: mimoJSONBody())
        let provider = makeProvider(loginCheckJs: "var unused = 1;")
        await #expect(throws: (any Error).self) {
            _ = try await provider.synthesize(
                TTSSynthesisRequest(text: "你好", voice: "voiceA", speed: 1.0, format: .mp3)
            )
        }
    }

    @Test func invalidOrEmptyBase64FailsClosed() async throws {
        for script in [
            "java.setResponseBase64('!!!not-base64!!!', 'audio/mpeg');",
            "java.setResponseBase64('', 'audio/mpeg');",
            "java.setResponseBase64(null, 'audio/mpeg');"
        ] {
            StubURLProtocol.reset(body: mimoJSONBody())
            let provider = makeProvider(loginCheckJs: script)
            await #expect(throws: (any Error).self) {
                _ = try await provider.synthesize(
                    TTSSynthesisRequest(text: "你好", voice: "voiceA", speed: 1.0, format: .mp3)
                )
            }
        }
    }

    @Test func lastSetResponseBase64CallWins() async throws {
        StubURLProtocol.reset(body: mimoJSONBody())
        let other = Data([0xFF, 0xFB, 0x90, 0x00]) + Data(count: 32)
        let provider = makeProvider(loginCheckJs: """
        java.setResponseBase64('\(other.base64EncodedString())', 'audio/mpeg');
        var o = JSON.parse(String(result.body().string()));
        java.setResponseBase64(String(o.choices[0].message.audio.data), 'audio/mpeg');
        """)
        let output = try await provider.synthesize(
            TTSSynthesisRequest(text: "你好", voice: "voiceA", speed: 1.0, format: .mp3)
        )
        guard case .audio(let artifact) = output else {
            Issue.record("expected audio output")
            return
        }
        #expect(artifact.audioData == Self.mp3Bytes)
    }

    @Test func declaredContentTypeMismatchStillRejectedByInspector() async throws {
        // Rule expects audio/mpeg; script declares audio/wav for mp3 bytes.
        // The inspector must still reject instead of trusting the script.
        StubURLProtocol.reset(body: mimoJSONBody())
        let provider = makeProvider(loginCheckJs: """
        var o = JSON.parse(String(result.body().string()));
        java.setResponseBase64(String(o.choices[0].message.audio.data), 'audio/wav');
        """)
        await #expect(throws: (any Error).self) {
            _ = try await provider.synthesize(
                TTSSynthesisRequest(text: "你好", voice: "voiceA", speed: 1.0, format: .mp3)
            )
        }
    }

    @Test func singleArgumentCallFallsBackToRuleContentType() async throws {
        StubURLProtocol.reset(body: mimoJSONBody())
        let provider = makeProvider(loginCheckJs: """
        var o = JSON.parse(String(result.body().string()));
        java.setResponseBase64(String(o.choices[0].message.audio.data));
        """)
        let output = try await provider.synthesize(
            TTSSynthesisRequest(text: "你好", voice: "voiceA", speed: 1.0, format: .mp3)
        )
        guard case .audio(let artifact) = output else {
            Issue.record("expected audio output")
            return
        }
        #expect(artifact.audioData == Self.mp3Bytes)
    }

    @Test func caughtInvalidCallStillFailsClosed() async throws {
        StubURLProtocol.reset(body: mimoJSONBody())
        let provider = makeProvider(loginCheckJs: """
        try { java.setResponseBase64('!!!bad!!!', 'audio/mpeg'); } catch (e) {}
        """)
        await #expect(throws: (any Error).self) {
            _ = try await provider.synthesize(
                TTSSynthesisRequest(text: "你好", voice: "voiceA", speed: 1.0, format: .mp3)
            )
        }
    }

    @Test func overrideSuppliesAudioEvenWhenHTTPStatusIsError() async throws {
        StubURLProtocol.reset(body: mimoJSONBody(), statusCode: 401)
        let provider = makeProvider(loginCheckJs: """
        var o = JSON.parse(String(result.body().string()));
        java.setResponseBase64(String(o.choices[0].message.audio.data), 'audio/mpeg');
        """)
        let output = try await provider.synthesize(
            TTSSynthesisRequest(text: "你好", voice: "voiceA", speed: 1.0, format: .mp3)
        )
        guard case .audio = output else {
            Issue.record("expected audio output")
            return
        }
    }

    @Test func decodeHelperAcceptsDataURIAndWhitespace() throws {
        let encoded = Self.mp3Bytes.base64EncodedString()
        #expect(try HTTPTTSProvider.decodeBase64Override("data:audio/mpeg;base64,\(encoded)") == Self.mp3Bytes)
        #expect(try HTTPTTSProvider.decodeBase64Override("  \(encoded)\n") == Self.mp3Bytes)
        #expect(throws: (any Error).self) { try HTTPTTSProvider.decodeBase64Override("   ") }
    }

    @Test func decodeHelperAcceptsUnpaddedAndURLSafeBase64() throws {
        // 0xFB 0xFF 0xBF 的标准 base64 是 "+/+/"（含 + 和 /），URL-safe 写法是 "-_-_"。
        let threeBytes = Data([0xFB, 0xFF, 0xBF])
        #expect(try HTTPTTSProvider.decodeBase64Override("+/+/") == threeBytes)
        #expect(try HTTPTTSProvider.decodeBase64Override("-_-_") == threeBytes)
        // 0xFB 0xFF 的标准 base64 带一个 = 填充（"+/8="）；省略填充 / URL-safe 都要能解。
        let twoBytes = Data([0xFB, 0xFF])
        #expect(try HTTPTTSProvider.decodeBase64Override("+/8=") == twoBytes)
        #expect(try HTTPTTSProvider.decodeBase64Override("+/8") == twoBytes)
        #expect(try HTTPTTSProvider.decodeBase64Override("-_8") == twoBytes)
        #expect(try HTTPTTSProvider.decodeBase64Override("-_8=") == twoBytes)
        // data URI 前缀 + URL-safe + 无填充组合。
        #expect(try HTTPTTSProvider.decodeBase64Override("data:audio/mpeg;base64,-_8") == twoBytes)
        // 去掉空白后长度 % 4 == 1 不可能是合法 base64，仍然 fail-closed。
        #expect(throws: (any Error).self) { try HTTPTTSProvider.decodeBase64Override("A") }
        #expect(throws: (any Error).self) { try HTTPTTSProvider.decodeBase64Override("A===") }
    }

    @Test func decodeHelperRejectsMalformedPaddingAndMissingPayload() throws {
        for raw in ["!!!!", "====", "AA=A", "data:audio/mpeg;base64", "data:audio/mpeg;base64,"] {
            #expect(throws: (any Error).self) { try HTTPTTSProvider.decodeBase64Override(raw) }
        }
    }

    @Test func decodeHelperRejectsOversizedPayloadBeforeDecoding() {
        // 32MB 上限：构造超过上限的紧凑 base64 字符串，应在解码前直接拒绝。
        let oversized = String(repeating: "A", count: (HTTPTTSProvider.maxBase64OverrideBytes / 3 + 1) * 4 + 8)
        #expect(throws: (any Error).self) { try HTTPTTSProvider.decodeBase64Override(oversized) }
    }
}
