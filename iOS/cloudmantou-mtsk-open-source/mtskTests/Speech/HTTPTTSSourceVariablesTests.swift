import Foundation
import Testing
@testable import mtsk

/// loginUi / login() 写入的源级变量（source.put，如 MiMo 的 apikey / preset / style）
/// 需要跨 Provider 实例持久化：登录页选的音色在朗读时必须生效。
@Suite("HTTP TTS source variables persistence", .serialized)
struct HTTPTTSSourceVariablesTests {

    private final class InMemoryCredentialStore: SecureCredentialStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: Data] = [:]

        func data(for account: String) -> Data? {
            lock.withLock { storage[account] }
        }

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
        private static var recordedURLs: [URL] = []

        static func reset() { lock.withLock { recordedURLs = [] } }
        static func capturedURLs() -> [URL] { lock.withLock { recordedURLs } }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            if let url = request.url {
                Self.lock.withLock { Self.recordedURLs.append(url) }
            }
            guard let url = request.url,
                  let response = HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "audio/mpeg"]
                  ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            let mp3 = Data([0xFF, 0xFB, 0x90, 0x00]) + Data(count: 64)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: mp3)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    /// 模拟 MiMo 语音包：login() 把表单里的 API Key / 预设角色 / 风格写进 source.put；
    /// 合成 URL 模板用 source.get 读 preset / style。
    private func makeMiMoLikeRule() -> LegadoHTTPTTSRule {
        LegadoHTTPTTSRule(
            id: 950,
            name: "MiMo 风格包",
            url: #"@js:"https://tts.example.test/synth?preset=" + encodeURIComponent(String(source.get('preset') || '')) + "&style=" + encodeURIComponent(String(source.get('style') || '')) + "&text=" + encodeURIComponent(speakText)"#,
            contentType: "audio/mpeg",
            loginUrl: """
            function login() {
              var r = (typeof result !== 'undefined' && result) ? result : {};
              var k = String(r['API Key']);
              if (k !== '' && k !== 'null' && k !== 'undefined') { source.put('apikey', k); }
              var p = String(r['预设角色']);
              if (p !== '' && p !== 'null' && p !== 'undefined') { source.put('preset', p); }
              var s = String(r['风格']);
              if (s !== '' && s !== 'null' && s !== 'undefined') { source.put('style', s); }
            }
            """
        )
    }

    private func makeProfile(rule: LegadoHTTPTTSRule) -> TTSProviderProfile {
        TTSProviderProfile(
            name: "MiMo 风格包",
            kind: .httpTTS,
            endpoint: "https://tts.example.test",
            voice: "",
            synthesisOptions: TTSSynthesisOptions(speed: 1.0, format: .mp3),
            voicePackConfig: TTSVoicePackConfig(
                origin: .legadoHTTPTTS,
                httpRule: rule,
                availableVoices: []
            )
        )
    }

    @Test func selectedVoiceLabelCombinesPresetAndNonDefaultStyle() {
        #expect(HTTPTTSProvider.selectedVoiceLabel(fromSourceVariables: [:]) == nil)
        #expect(HTTPTTSProvider.selectedVoiceLabel(fromSourceVariables: ["preset": "说书人"]) == "说书人")
        #expect(HTTPTTSProvider.selectedVoiceLabel(fromSourceVariables: ["preset": "说书人", "style": "自然"]) == "说书人")
        #expect(HTTPTTSProvider.selectedVoiceLabel(fromSourceVariables: ["preset": "说书人", "style": "温柔"]) == "说书人 · 温柔")
        #expect(HTTPTTSProvider.selectedVoiceLabel(fromSourceVariables: ["style": "温柔"]) == "温柔")
    }

    @Test func loginPersistsSourceVariablesAcrossProviderInstances() async throws {
        let suite = "tts-sourcevars-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let credentials = InMemoryCredentialStore()
        let cookieManager = CookieManager(userDefaults: defaults, secureStore: credentials)
        let profile = makeProfile(rule: makeMiMoLikeRule())

        // 登录页的 Provider：保存 Key + 选角色/风格（source.put 写源级变量）。
        let loginProvider = HTTPTTSProvider(
            profile: profile,
            secureStore: credentials,
            cookieManager: cookieManager,
            environment: .current
        )
        try loginProvider.executeLogin(formValues: ["API Key": "sk-test", "预设角色": "说书人", "风格": "温柔"])

        let persisted = try JSONDecoder().decode(
            [String: String].self,
            from: Data(profile.loadCredential(HTTPTTSProvider.sourceVariablesCredentialID, from: credentials).utf8)
        )
        #expect(persisted["apikey"] == "sk-test")
        #expect(persisted["preset"] == "说书人")
        #expect(persisted["style"] == "温柔")
        #expect(loginProvider.currentSourceVariables()["preset"] == "说书人")
        #expect(HTTPTTSProvider.selectedVoiceLabel(fromSourceVariables: loginProvider.currentSourceVariables()) == "说书人 · 温柔")

        // 合成时是全新的 Provider 实例（新 runtime）：url 模板里的 source.get 仍要读到上次选的 preset / style。
        StubURLProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let synthesisProvider = HTTPTTSProvider(
            profile: profile,
            secureStore: credentials,
            urlSession: URLSession(configuration: config),
            cookieManager: cookieManager,
            environment: .current
        )
        _ = try await synthesisProvider.synthesize(
            TTSSynthesisRequest(text: "你好", voice: nil, speed: 1.0, format: .mp3)
        )
        let urls = StubURLProtocol.capturedURLs()
        #expect(urls.count == 1)
        let query = URLComponents(url: urls[0], resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.contains(URLQueryItem(name: "preset", value: "说书人")))
        #expect(query.contains(URLQueryItem(name: "style", value: "温柔")))
    }

    @Test func deleteCredentialsAlsoClearsPersistedSourceVariables() throws {
        let suite = "tts-sourcevars-clear-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let credentials = InMemoryCredentialStore()
        let cookieManager = CookieManager(userDefaults: defaults, secureStore: credentials)
        let profile = makeProfile(rule: makeMiMoLikeRule())

        let provider = HTTPTTSProvider(profile: profile, secureStore: credentials, cookieManager: cookieManager, environment: .current)
        try provider.executeLogin(formValues: ["API Key": "sk-test", "预设角色": "评书先生"])
        #expect(!profile.loadCredential(HTTPTTSProvider.sourceVariablesCredentialID, from: credentials).isEmpty)

        profile.deleteCredentials(from: credentials)
        #expect(profile.loadCredential(HTTPTTSProvider.sourceVariablesCredentialID, from: credentials).isEmpty)
    }
}
