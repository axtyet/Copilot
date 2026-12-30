import Foundation
import Testing
@testable import mtsk

@Suite("TTS WebSocket bridge", .serialized)
struct TTSWebSocketBridgeTests {

    private final class StubHTTPProtocol: URLProtocol, @unchecked Sendable {
        private static let lock = NSLock()
        private static var responseDelay: TimeInterval = 0
        private var workItem: DispatchWorkItem?

        static func setResponseDelay(_ delay: TimeInterval) {
            lock.withLock { responseDelay = delay }
        }

        override class func canInit(with request: URLRequest) -> Bool {
            guard let scheme = request.url?.scheme?.lowercased() else { return false }
            return scheme == "http" || scheme == "https"
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url,
                  let response = HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                  ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            let delay = Self.lock.withLock { Self.responseDelay }
            let work = DispatchWorkItem { [weak self] in
                guard let self, !(self.workItem?.isCancelled ?? true) else { return }
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: Data("{\"data\":{}}".utf8))
                self.client?.urlProtocolDidFinishLoading(self)
            }
            workItem = work
            if delay > 0 {
                DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: work)
            } else {
                work.perform()
            }
        }

        override func stopLoading() {
            workItem?.cancel()
        }
    }

    private func makeProvider(loginCheckJs: String) -> HTTPTTSProvider {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubHTTPProtocol.self]
        let rule = LegadoHTTPTTSRule(
            id: 970,
            name: "WS Bridge",
            url: "https://tts.example.test/synth?text={{speakText}}",
            contentType: "audio/mpeg",
            loginCheckJs: loginCheckJs
        )
        let profile = TTSProviderProfile(
            name: "WS Bridge",
            kind: .httpTTS,
            endpoint: "https://tts.example.test",
            voice: "voiceA",
            synthesisOptions: TTSSynthesisOptions(speed: 1.0, format: .mp3),
            voicePackConfig: TTSVoicePackConfig(origin: .legadoHTTPTTS, httpRule: rule, availableVoices: [])
        )
        return HTTPTTSProvider(
            profile: profile,
            secureStore: InMemoryStore(),
            urlSession: URLSession(configuration: config),
            environment: .current
        )
    }

    private final class InMemoryStore: SecureCredentialStoring, @unchecked Sendable {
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

    @Test func rejectsNonWebSocketURL() {
        let result = TTSWebSocketBridge.performSync(
            requestJSON: #"{"url":"https://example.com/ws"}"#,
            urlSession: .shared
        )
        #expect(result.contains("\"ok\":false"))
        let payload = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any]
        #expect((payload?["error"] as? String)?.contains("ws://") == true)
    }

    @Test func rejectsMalformedRequestJSON() {
        let result = TTSWebSocketBridge.performSync(
            requestJSON: "not-json",
            urlSession: .shared
        )
        #expect(result.contains("\"ok\":false"))
        #expect(result.contains("\"status\":0"))
    }

    @Test func rejectsInvalidBinaryFrameBase64() {
        let result = TTSWebSocketBridge.performSync(
            requestJSON: #"{"url":"wss://example.com/ws","send":[{"type":"binary","data":"%%%"}]}"#,
            urlSession: .shared
        )
        #expect(result.contains("\"ok\":false"))
    }

    @Test func unreachableEndpointReturnsStructuredFailure() {
        let result = TTSWebSocketBridge.performSync(
            requestJSON: #"{"url":"ws://127.0.0.1:1/ws","timeout":5}"#,
            urlSession: .shared
        )
        #expect(result.contains("\"ok\":false"))
        #expect(result.contains("\"status\":"))
    }

    @Test func synthesizeFailsCleanlyWhenWebSocketBridgeFails() async {
        let provider = makeProvider(loginCheckJs: """
        var r = java.webSocket({url: 'ws://127.0.0.1:1/ws', timeout: 5});
        return r;
        """)
        await #expect(throws: (any Error).self) {
            _ = try await provider.synthesize(
                TTSSynthesisRequest(text: "你好", voice: "voiceA", speed: 1.0, format: .mp3)
            )
        }
    }

    @Test func cancelledSynthesisStopsBeforeBridgeCompletes() async throws {
        StubHTTPProtocol.setResponseDelay(1.0)
        defer { StubHTTPProtocol.setResponseDelay(0) }
        let provider = makeProvider(loginCheckJs: """
        var r = java.webSocket({url: 'ws://127.0.0.1:1/ws', timeout: 5});
        return r;
        """)
        let task = Task {
            try await provider.synthesize(
                TTSSynthesisRequest(text: "取消测试", voice: "voiceA", speed: 1.0, format: .mp3)
            )
        }
        try await Task.sleep(nanoseconds: 60_000_000)
        task.cancel()
        await #expect(throws: (any Error).self) {
            _ = try await task.value
        }
    }

    @Test func webSocketBridgeIsUnavailableOutsideHttpTTSLoginCheck() throws {
        let runtime = JSRuntime(environment: .current, cryptoBridge: CryptoBridge())
        let analyzer = LegadoRuleAnalyzer(
            htmlXPathParser: HTMLXPathParser(),
            jsonPathParser: JSONPathParser(),
            javaScriptRuntime: runtime,
            urlNormalizer: URLNormalizer()
        )
        let source = try JSONDecoder().decode(
            LegadoBookSource.self,
            from: Data(#"{"bookSourceName":"bridge-boundary","bookSourceUrl":"https://bridge.example","enabled":true}"#.utf8)
        )
        let params = LegadoRuntimeParams(
            key: nil, page: 1, baseURL: "https://bridge.example",
            book: [:], chapter: [:], filters: [:], source: source
        )
        let result = try analyzer.evaluateLegadoJS(
            script: "typeof java.webSocket",
            result: nil,
            params: params
        )
        #expect((result as? String) == "undefined")
    }
}
