import Foundation
import Testing
@testable import mtsk

/// httpTTS 语音包从 loginUi 按钮（type=button、action 形如 p1()）生成音色列表：
/// 选中后执行对应 action 并复用 sourceVariables 落盘，朗读时新 Provider 实例生效。
@Suite("HTTP TTS loginUi preset voice list", .serialized)
struct HTTPTTSLoginUIVoiceTests {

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

    private static let loginScript = """
    function login() {
      var r = (typeof result !== 'undefined' && result) ? result : {};
      var k = String(r['API Key']);
      if (k !== '' && k !== 'null' && k !== 'undefined') { source.put('apikey', k); }
      var s = String(r['风格']);
      if (s !== '' && s !== 'null' && s !== 'undefined') { source.put('style', s); }
    }
    var _VL = ["评书先生", "说书人"];
    function pickPreset(n) { source.put('preset', n); }
    function p1() { pickPreset(_VL[0]); }
    function p2() { pickPreset(_VL[1]); }
    function clr() { source.put('preset', '清缓存'); }
    """

    private func makeLoginUI() throws -> String {
        let rows: [[String: Any]] = [
            ["name": "API Key", "type": "password", "action": "savekey()"],
            ["name": "🎙 评书先生", "type": "button", "action": "p1()"],
            ["name": "🎙 说书人", "type": "button", "action": "p2()"],
            ["name": "🎭 风格", "type": "select", "action": "onStyle()", "chars": ["自然", "温柔"], "default": "自然"],
            ["name": "ℹ️ 当前搭配", "type": "button", "action": ""],
            ["name": "🧹 清语音缓存", "type": "button", "action": "clr()"]
        ]
        let data = try JSONSerialization.data(withJSONObject: rows)
        return try #require(String(data: data, encoding: .utf8))
    }

    private func makeRule(withLoginUI: Bool = true) throws -> LegadoHTTPTTSRule {
        LegadoHTTPTTSRule(
            id: 951,
            name: "MiMo 预设包",
            url: #"@js:"https://tts.example.test/synth?preset=" + encodeURIComponent(String(source.get('preset') || '')) + "&style=" + encodeURIComponent(String(source.get('style') || '')) + "&text=" + encodeURIComponent(speakText)"#,
            contentType: "audio/mpeg",
            loginUrl: Self.loginScript,
            loginUi: withLoginUI ? try makeLoginUI() : nil
        )
    }

    private func makeProfile(rule: LegadoHTTPTTSRule, voice: String = "") -> TTSProviderProfile {
        TTSProviderProfile(
            name: "MiMo 预设包",
            kind: .httpTTS,
            endpoint: "https://tts.example.test",
            voice: voice,
            synthesisOptions: TTSSynthesisOptions(speed: 1.0, format: .mp3),
            voicePackConfig: TTSVoicePackConfig(
                origin: .legadoHTTPTTS,
                httpRule: rule,
                availableVoices: []
            )
        )
    }

    private func makeEnvironment() throws -> (suite: String, defaults: UserDefaults, credentials: InMemoryCredentialStore, cookieManager: CookieManager) {
        let suite = "tts-loginui-voice-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let credentials = InMemoryCredentialStore()
        let cookieManager = CookieManager(userDefaults: defaults, secureStore: credentials)
        return (suite, defaults, credentials, cookieManager)
    }

    @Test func loginUIVoiceOptionsOnlyIncludePresetButtons() throws {
        let rule = try makeRule()
        let options = rule.loginUIVoiceOptions
        #expect(options.map(\.id) == ["评书先生", "说书人"])
        #expect(options.map(\.name) == ["评书先生", "说书人"])
        #expect(options.map(\.action) == ["p1()", "p2()"])
        // savekey() / clr() / 空 action / select 都不算音色按钮。
        #expect(!options.contains(where: { $0.action.contains("savekey") || $0.action.contains("clr") }))

        let plainRule = try makeRule(withLoginUI: false)
        #expect(plainRule.loginUIVoiceOptions.isEmpty)
    }

    @Test func voicesReturnsLoginUIButtonsInsteadOfPackName() async throws {
        let rule = try makeRule()
        let profile = makeProfile(rule: rule)
        let provider = HTTPTTSProvider(profile: profile, environment: .current)
        let voices = try await provider.voices()
        #expect(voices.map(\.id) == ["评书先生", "说书人"])
        #expect(voices.map(\.name) == ["评书先生", "说书人"])
        #expect(provider.capabilities.supportsVoiceList)
    }

    @Test func packsWithoutLoginUIKeepOriginalVoices() async throws {
        let rule = try makeRule(withLoginUI: false)
        let profile = makeProfile(rule: rule, voice: "fixed-voice")
        let provider = HTTPTTSProvider(profile: profile, environment: .current)
        #expect(provider.loginUIVoiceOptions.isEmpty)
        let voices = try await provider.voices()
        #expect(voices.count == 1)
        #expect(voices.first?.id == "fixed-voice")
        #expect(voices.first?.name == profile.name)
    }

    @Test func selectLoginUIVoiceRunsActionAndPersistsAcrossProviders() async throws {
        let env = try makeEnvironment()
        defer { env.defaults.removePersistentDomain(forName: env.suite) }
        let rule = try makeRule()
        let profile = makeProfile(rule: rule)
        let provider = HTTPTTSProvider(profile: profile, secureStore: env.credentials, cookieManager: env.cookieManager, environment: .current)

        try provider.executeLogin(formValues: ["API Key": "sk-test", "风格": "温柔"])
        // 尚未保存 preset 时默认勾在第一个预设按钮。
        #expect(provider.selectedLoginUIVoiceID() == "评书先生")

        try await provider.selectLoginUIVoice("说书人")
        let variables = provider.currentSourceVariables()
        #expect(variables["preset"] == "说书人")
        #expect(variables["style"] == "温柔")
        #expect(variables["apikey"] == "sk-test")
        #expect(provider.currentLoginUIVoiceLabel() == "说书人 · 温柔")
        #expect(provider.selectedLoginUIVoiceID() == "说书人")

        // 新 Provider 实例（新 runtime）只靠 Keychain 里的 sourceVariables 就能恢复选中项。
        let fresh = HTTPTTSProvider(profile: profile, secureStore: env.credentials, cookieManager: env.cookieManager, environment: .current)
        #expect(fresh.selectedLoginUIVoiceID() == "说书人")
        #expect(fresh.currentLoginUIVoiceLabel() == "说书人 · 温柔")
    }

    @Test func selectedLoginUIVoiceIDResolvesCombinedVoiceLabel() async throws {
        let env = try makeEnvironment()
        defer { env.defaults.removePersistentDomain(forName: env.suite) }
        let rule = try makeRule()
        // 登录页写入的是 "说书人 · 温柔"，下拉选中项仍应勾在 "说书人"。
        let profile = makeProfile(rule: rule, voice: "说书人 · 温柔")
        let provider = HTTPTTSProvider(profile: profile, secureStore: env.credentials, cookieManager: env.cookieManager, environment: .current)
        #expect(provider.selectedLoginUIVoiceID() == "说书人")
        #expect(provider.selectedLoginUIVoiceID(preferring: "说书人 · 温柔") == "说书人")
        #expect(provider.selectedLoginUIVoiceID(preferring: "评书先生") == "评书先生")
    }

    @Test func synthesizeAppliesLoginUISelectionWhenPresetIsStale() async throws {
        let env = try makeEnvironment()
        defer { env.defaults.removePersistentDomain(forName: env.suite) }
        let rule = try makeRule()
        // profile.voice 已切到 "说书人"，但落盘的 preset 还停在 "评书先生"（旧配置 / 角色设置进入）。
        let profile = makeProfile(rule: rule, voice: "说书人")
        let seed = HTTPTTSProvider(profile: profile, secureStore: env.credentials, cookieManager: env.cookieManager, environment: .current)
        try seed.executeLogin(formValues: ["API Key": "sk-test"])
        try await seed.selectLoginUIVoice("评书先生")

        StubURLProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let provider = HTTPTTSProvider(
            profile: profile,
            secureStore: env.credentials,
            urlSession: URLSession(configuration: config),
            cookieManager: env.cookieManager,
            environment: .current
        )
        _ = try await provider.synthesize(
            TTSSynthesisRequest(text: "你好", voice: nil, speed: 1.0, format: .mp3)
        )
        let urls = StubURLProtocol.capturedURLs()
        #expect(urls.count == 1)
        let query = URLComponents(url: urls[0], resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.contains(URLQueryItem(name: "preset", value: "说书人")))
        #expect(provider.currentSourceVariables()["preset"] == "说书人")
    }

    @Test func rapidSelectionAToBToAFinalStateIsLastSelection() async throws {
        let env = try makeEnvironment()
        defer { env.defaults.removePersistentDomain(forName: env.suite) }
        let rule = try makeRule()
        let profile = makeProfile(rule: rule)
        let provider = HTTPTTSProvider(profile: profile, secureStore: env.credentials, cookieManager: env.cookieManager, environment: .current)
        try provider.executeLogin(formValues: ["API Key": "sk-test"])

        let first = Task { try await provider.selectLoginUIVoiceSerialized("评书先生") }
        try await Task.sleep(nanoseconds: 1_000_000)
        let second = Task { try await provider.selectLoginUIVoiceSerialized("说书人") }
        try await Task.sleep(nanoseconds: 1_000_000)
        let third = Task { try await provider.selectLoginUIVoiceSerialized("评书先生") }
        _ = try await (first.value, second.value, third.value)

        #expect(provider.currentSourceVariables()["preset"] == "评书先生")
        #expect(provider.selectedLoginUIVoiceID() == "评书先生")
        // 另一个 Provider 实例读到的也是最终选择，没有被中间 B 覆盖。
        let fresh = HTTPTTSProvider(profile: profile, secureStore: env.credentials, cookieManager: env.cookieManager, environment: .current)
        #expect(fresh.selectedLoginUIVoiceID() == "评书先生")
    }

    @Test func failedSelectionThrowsKeepsPreviousPresetAndQueueContinues() async throws {
        let env = try makeEnvironment()
        defer { env.defaults.removePersistentDomain(forName: env.suite) }
        let brokenScript = Self.loginScript.replacingOccurrences(
            of: "function p2() { pickPreset(_VL[1]); }",
            with: "function p2() { throw new Error('switch failed'); }"
        )
        let rule = LegadoHTTPTTSRule(
            id: 952,
            name: "MiMo 失败包",
            url: #"@js:"https://tts.example.test/synth?preset=" + encodeURIComponent(String(source.get('preset') || '')) + "&text=" + encodeURIComponent(speakText)"#,
            contentType: "audio/mpeg",
            loginUrl: brokenScript,
            loginUi: try makeLoginUI()
        )
        let profile = makeProfile(rule: rule)
        let provider = HTTPTTSProvider(profile: profile, secureStore: env.credentials, cookieManager: env.cookieManager, environment: .current)
        try provider.executeLogin(formValues: ["API Key": "sk-test"])
        try await provider.selectLoginUIVoiceSerialized("评书先生")
        #expect(provider.currentSourceVariables()["preset"] == "评书先生")

        await #expect(throws: (any Error).self) {
            try await provider.selectLoginUIVoiceSerialized("说书人")
        }
        // 失败不落盘新预设，仍是上一次成功的音色。
        #expect(provider.currentSourceVariables()["preset"] == "评书先生")
        #expect(provider.selectedLoginUIVoiceID() == "评书先生")

        // 失败后队列仍能继续处理后续选择。
        try await provider.selectLoginUIVoiceSerialized("评书先生")
        #expect(provider.selectedLoginUIVoiceID() == "评书先生")
    }

    @Test func differentRoleConsecutiveSynthesisUseEachRoleVoice() async throws {
        let env = try makeEnvironment()
        defer { env.defaults.removePersistentDomain(forName: env.suite) }
        let rule = try makeRule()
        let profile = makeProfile(rule: rule, voice: "评书先生")
        let seed = HTTPTTSProvider(profile: profile, secureStore: env.credentials, cookieManager: env.cookieManager, environment: .current)
        try seed.executeLogin(formValues: ["API Key": "sk-test"])

        StubURLProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let provider = HTTPTTSProvider(
            profile: profile,
            secureStore: env.credentials,
            urlSession: URLSession(configuration: config),
            cookieManager: env.cookieManager,
            environment: .current
        )
        async let first = provider.synthesize(
            TTSSynthesisRequest(text: "角色A", voice: "评书先生", speed: 1.0, format: .mp3)
        )
        async let second = provider.synthesize(
            TTSSynthesisRequest(text: "角色B", voice: "说书人", speed: 1.0, format: .mp3)
        )
        _ = try await (first, second)

        let urls = StubURLProtocol.capturedURLs()
        #expect(urls.count == 2)
        let pairs = urls.compactMap { url -> String? in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let preset = items.first(where: { $0.name == "preset" })?.value ?? ""
            let text = items.first(where: { $0.name == "text" })?.value ?? ""
            return "\(preset)|\(text)"
        }
        #expect(pairs.contains("评书先生|角色A"))
        #expect(pairs.contains("说书人|角色B"))
    }

    @Test func selectionPolicyKeepsLastIntentDuringInFlightAToBToA() async throws {
        // A→B→A：B 尚未完成时持久化仍是 A，最后一次 A 不能被去重丢弃。
        #expect(LoginUIVoiceSelectionCoordinator.shouldEnqueue(target: "B", persisted: "A", hasInFlight: false))
        #expect(LoginUIVoiceSelectionCoordinator.shouldEnqueue(target: "A", persisted: "A", hasInFlight: true))
        #expect(!LoginUIVoiceSelectionCoordinator.shouldEnqueue(target: "A", persisted: "A", hasInFlight: false))

        let gate = LoginUIVoiceAsyncGate()
        let recorder = LoginUIVoiceOrderRecorder()
        let coordinator = LoginUIVoiceSelectionCoordinator()
        let profileID = UUID()
        let first = coordinator.enqueue(profileID: profileID) {
            await gate.wait()
            await recorder.append("B")
        }
        let second = coordinator.enqueue(profileID: profileID) {
            await recorder.append("A")
        }
        await gate.release()
        _ = try await (first.value, second.value)
        #expect(await recorder.values == ["B", "A"])
        await coordinator.waitForIdle(profileID: profileID)
    }

    @Test func failedSelectionClearsInFlightAndAllowsRetry() async throws {
        let env = try makeEnvironment()
        defer { env.defaults.removePersistentDomain(forName: env.suite) }
        let brokenScript = Self.loginScript.replacingOccurrences(
            of: "function p2() { pickPreset(_VL[1]); }",
            with: "function p2() { throw new Error('switch failed'); }"
        )
        let rule = LegadoHTTPTTSRule(
            id: 953,
            name: "MiMo 失败重试包",
            url: #"@js:"https://tts.example.test/synth?preset=" + encodeURIComponent(String(source.get('preset') || '')) + "&text=" + encodeURIComponent(speakText)"#,
            contentType: "audio/mpeg",
            loginUrl: brokenScript,
            loginUi: try makeLoginUI()
        )
        let profile = makeProfile(rule: rule)
        let provider = HTTPTTSProvider(profile: profile, secureStore: env.credentials, cookieManager: env.cookieManager, environment: .current)
        try provider.executeLogin(formValues: ["API Key": "sk-test"])
        try await provider.selectLoginUIVoiceSerialized("评书先生")

        let failed = Task { try await provider.selectLoginUIVoiceSerialized("说书人") }
        await #expect(throws: (any Error).self) { _ = try await failed.value }
        // 失败后没有在途任务，重新选择已持久化音色是 no-op，重新选择可修复的音色仍可成功。
        #expect(!LoginUIVoiceSelectionCoordinator.shouldEnqueue(
            target: "评书先生", persisted: provider.selectedLoginUIVoiceID(), hasInFlight: false
        ))
        #expect(LoginUIVoiceSelectionCoordinator.shouldEnqueue(
            target: "评书先生", persisted: provider.selectedLoginUIVoiceID(), hasInFlight: true
        ))
        let retried = try await provider.selectLoginUIVoiceSerialized("评书先生")
        #expect(retried == "评书先生")
        #expect(provider.currentSourceVariables()["preset"] == "评书先生")
    }
}

private actor LoginUIVoiceAsyncGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    func wait() async {
        if released { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

private actor LoginUIVoiceOrderRecorder {
    private(set) var values: [String] = []
    func append(_ value: String) { values.append(value) }
}
