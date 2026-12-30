import Foundation
import Testing
@testable import mtsk

/// PR-12a（H06/H08）：HTTPTTS 并发合成与脚本重试基线，只锁现状、不改生产代码。
/// 用可控闸门让两个请求同时在途，断言每个请求实际使用目标音色与参数；
/// 并用脚本 `java.getResponse()` 验证重试次数固定。若后续证明断言不成立
/// （出现串音或互相等待），先报 issue 单独修，不在测试里放宽。
@Suite("HTTP TTS synthesis concurrency baseline", .serialized)
struct HTTPTTSConcurrentSynthesisBaselineTests {

    private struct StubReply: Sendable {
        let statusCode: Int
        let contentType: String
        let body: Data
    }

    /// 并发闸门：前 `expectedArrivals` 个请求都到达后才一起返回，超时不算满足屏障。
    private final class GatedURLProtocol: URLProtocol, @unchecked Sendable {
        static let audioBytes = Data([0xFF, 0xFB, 0x90, 0x00]) + Data(count: 64)
        private static let condition = NSCondition()
        private static var expectedArrivals = 2
        private static var arrivals = 0
        private static var recordedURLs: [URL] = []
        private static var timedOut = false

        private let stateLock = NSLock()
        private var stopped = false

        static func reset(expectedArrivals: Int) {
            condition.lock()
            Self.expectedArrivals = max(1, expectedArrivals)
            arrivals = 0
            recordedURLs = []
            timedOut = false
            condition.broadcast()
            condition.unlock()
        }

        static func urls() -> [URL] { condition.lock(); defer { condition.unlock() }; return recordedURLs }

        static func reachedBarrier() -> Bool {
            condition.lock(); defer { condition.unlock() }; return arrivals >= expectedArrivals && !timedOut
        }

        static func timedOutAwaitingBarrier() -> Bool { condition.lock(); defer { condition.unlock() }; return timedOut }

        /// 等待屏障；超时未凑齐时记录 timedOut（之后的到达不能把它翻回成功）。
        private static func waitForBarrier(timeout: TimeInterval) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            condition.lock(); defer { condition.unlock() }
            while arrivals < expectedArrivals && !timedOut && Date() < deadline {
                _ = condition.wait(until: deadline)
            }
            let met = arrivals >= expectedArrivals && !timedOut
            if !met { timedOut = true }
            return met
        }

        /// 纯测试夹具：模拟串行到达（第一个请求超时后第二个才到）。
        @discardableResult
        static func arriveForTesting(timeout: TimeInterval) -> Bool {
            condition.lock(); arrivals += 1; condition.broadcast(); condition.unlock()
            return waitForBarrier(timeout: timeout)
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let url = request.url
            Self.condition.lock()
            Self.arrivals += 1
            if let url { Self.recordedURLs.append(url) }
            Self.condition.broadcast()
            Self.condition.unlock()

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                _ = Self.waitForBarrier(timeout: 5)
                guard !self.stateLock.withLock({ self.stopped }) else { return }
                guard let url,
                      let response = HTTPURLResponse(
                          url: url,
                          statusCode: 200,
                          httpVersion: "HTTP/1.1",
                          headerFields: ["Content-Type": "audio/mpeg"]
                      ) else {
                    self.client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                    return
                }
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: Self.audioBytes)
                self.client?.urlProtocolDidFinishLoading(self)
            }
        }

        override func stopLoading() {
            stateLock.withLock { stopped = true }
        }
    }

    /// 按请求序号返回：第 1 次 401 JSON，第 2 次 200 音频；用于数脚本重试的实际请求次数。
    private final class RetryURLProtocol: URLProtocol, @unchecked Sendable {
        private static let lock = NSLock()
        private static var count = 0

        static func reset() { lock.withLock { count = 0 } }
        static func requestCount() -> Int { lock.withLock { count } }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let ordinal = Self.lock.withLock { () -> Int in
                Self.count += 1
                return Self.count
            }
            guard let url = request.url,
                  let response = HTTPURLResponse(
                      url: url,
                      statusCode: ordinal == 1 ? 401 : 200,
                      httpVersion: "HTTP/1.1",
                      headerFields: ["Content-Type": ordinal == 1 ? "application/json" : "audio/mpeg"]
                  ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: ordinal == 1 ? Data("need_retry".utf8) : GatedURLProtocol.audioBytes)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private struct TestEnvironment {
        let suiteName: String
        let defaults: UserDefaults
        let store: TTSRefactorFixtures.InMemoryCredentialStore
        let cookieManager: CookieManager
        let urlSession: URLSession
        func cleanup() { defaults.removePersistentDomain(forName: suiteName) }
    }

    private static let loginScript = """
    var _V = ["评书先生", "说书人"];
    function pick(n) { source.put('preset', n); }
    function p1() { pick(_V[0]); }
    function p2() { pick(_V[1]); }
    """

    private static func makeRule() throws -> LegadoHTTPTTSRule {
        let rows: [[String: Any]] = [
            ["name": "🎙 评书先生", "type": "button", "action": "p1()"],
            ["name": "🎙 说书人", "type": "button", "action": "p2()"]
        ]
        let json = try JSONSerialization.data(withJSONObject: rows)
        return LegadoHTTPTTSRule(
            id: 980,
            name: "并发合成基线包",
            url: #"@js:"https://tts.example.test/synth?preset=" + encodeURIComponent(String(source.get('preset') || '')) + "&text=" + encodeURIComponent(speakText)"#,
            contentType: "audio/mpeg",
            loginUrl: loginScript,
            loginUi: try #require(String(data: json, encoding: .utf8))
        )
    }

    private static func makeProfile(rule: LegadoHTTPTTSRule) -> TTSProviderProfile {
        TTSProviderProfile(
            name: rule.name,
            kind: .httpTTS,
            endpoint: "https://tts.example.test",
            voice: "评书先生",
            synthesisOptions: TTSSynthesisOptions(speed: 1.0, format: .mp3),
            voicePackConfig: TTSVoicePackConfig(
                origin: .legadoHTTPTTS,
                httpRule: rule,
                availableVoices: []
            )
        )
    }

    private func makeEnvironment() throws -> TestEnvironment {
        let suiteName = "tts-concurrency-synthesis-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let store = TTSRefactorFixtures.InMemoryCredentialStore()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GatedURLProtocol.self]
        configuration.httpMaximumConnectionsPerHost = 4
        return TestEnvironment(
            suiteName: suiteName,
            defaults: defaults,
            store: store,
            cookieManager: CookieManager(userDefaults: defaults, secureStore: store),
            urlSession: URLSession(configuration: configuration)
        )
    }

    private func makeProvider(env: TestEnvironment, profile: TTSProviderProfile) -> HTTPTTSProvider {
        HTTPTTSProvider(
            profile: profile,
            secureStore: env.store,
            urlSession: env.urlSession,
            cookieManager: env.cookieManager,
            environment: .current
        )
    }

    private static func presetAndText(_ url: URL) -> String? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let preset = items.first(where: { $0.name == "preset" })?.value,
              let text = items.first(where: { $0.name == "text" })?.value else { return nil }
        return "\(preset)|\(text)"
    }

    @Test func sameInstanceConcurrentRolesKeepEachTargetVoice() async throws {
        let env = try makeEnvironment()
        defer { env.cleanup() }
        GatedURLProtocol.reset(expectedArrivals: 2)
        let provider = makeProvider(env: env, profile: Self.makeProfile(rule: try Self.makeRule()))

        async let first = provider.synthesize(
            TTSSynthesisRequest(text: "角色A", voice: "评书先生", speed: 1.0, format: .mp3)
        )
        async let second = provider.synthesize(
            TTSSynthesisRequest(text: "角色B", voice: "说书人", speed: 1.0, format: .mp3)
        )
        _ = try await (first, second)

        #expect(GatedURLProtocol.reachedBarrier())
        let pairs = GatedURLProtocol.urls().compactMap(Self.presetAndText)
        #expect(pairs.count == 2)
        #expect(pairs.contains("评书先生|角色A"))
        #expect(pairs.contains("说书人|角色B"))
    }

    @Test func sameConfigurationTwoInstancesInterleaveWithoutCrossTalk() async throws {
        let env = try makeEnvironment()
        defer { env.cleanup() }
        GatedURLProtocol.reset(expectedArrivals: 2)
        let profile = Self.makeProfile(rule: try Self.makeRule())
        let first = makeProvider(env: env, profile: profile)
        let second = makeProvider(env: env, profile: profile)

        async let firstCall = first.synthesize(
            TTSSynthesisRequest(text: "实例A", voice: "评书先生", speed: 1.0, format: .mp3)
        )
        async let secondCall = second.synthesize(
            TTSSynthesisRequest(text: "实例B", voice: "说书人", speed: 1.0, format: .mp3)
        )
        _ = try await (firstCall, secondCall)

        #expect(GatedURLProtocol.reachedBarrier())
        let pairs = GatedURLProtocol.urls().compactMap(Self.presetAndText)
        #expect(pairs.contains("评书先生|实例A"))
        #expect(pairs.contains("说书人|实例B"))
    }
    @Test func serializedArrivalDoesNotSatisfyBarrier() {
        GatedURLProtocol.reset(expectedArrivals: 2)
        // 故意串行：第一个到达后等满超时返回，第二个才到；不能误判成并发通过。
        #expect(!GatedURLProtocol.arriveForTesting(timeout: 0.05))
        _ = GatedURLProtocol.arriveForTesting(timeout: 0.05)
        #expect(GatedURLProtocol.timedOutAwaitingBarrier())
        #expect(!GatedURLProtocol.reachedBarrier())
    }

    @Test func loginCheckScriptRetryCallsJavaGetResponseExactlyOnce() async throws {
        let env = try makeEnvironment()
        defer { env.cleanup() }
        RetryURLProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RetryURLProtocol.self]
        let rule = LegadoHTTPTTSRule(
            id: 986,
            name: "脚本重试包",
            url: "https://tts.example.test/synth?text={{speakText}}",
            contentType: "audio/mpeg",
            loginCheckJs: """
            var first = String(result.body().string());
            if (first.indexOf('need_retry') >= 0) { java.getResponse(); }
            """
        )
        let provider = HTTPTTSProvider(
            profile: Self.makeProfile(rule: rule),
            secureStore: env.store,
            urlSession: URLSession(configuration: configuration),
            cookieManager: env.cookieManager,
            environment: .current
        )
        let output = try await provider.synthesize(
            TTSSynthesisRequest(text: "重试", voice: "评书先生", speed: 1.0, format: .mp3)
        )
        guard case .audio(let artifact) = output else {
            Issue.record("expected audio output from retried response")
            return
        }
        #expect(artifact.audioData == GatedURLProtocol.audioBytes)
        // 初始请求 + 脚本显式一次 java.getResponse()；共享层与提供方不额外自动重试。
        #expect(RetryURLProtocol.requestCount() == 2)
    }
}
