import Foundation
import Testing
@testable import mtsk

@Suite("OpenAI-compatible TTS", .serialized)
struct OpenAICompatibleTTSProviderTests {
    @Test(arguments: ["demo", ""])
    func connectionTestUsesCustomVoiceInsteadOfAlloy(configuredVoice: String) async throws {
        let recorder = DemoOnlyTTSRecorder()
        DemoOnlyTTSURLProtocol.handler = { request in
            try recorder.handle(request)
        }
        defer { DemoOnlyTTSURLProtocol.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DemoOnlyTTSURLProtocol.self]
        let provider = OpenAICompatibleTTSProvider(
            baseURL: "https://tts.example/v1",
            configuredVoice: configuredVoice,
            apiKeyProvider: { "fixture" },
            urlSession: URLSession(configuration: configuration)
        )

        try await provider.testConnection()

        #expect(recorder.requestedVoices == ["demo"])
    }

    @Test
    func modelsFetchesServerModelList() async throws {
        DemoOnlyTTSURLProtocol.handler = { request in
            let url = try #require(request.url)
            guard url.path == "/v1/models" else {
                return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
            }
            let data = Data(#"{"data":[{"id":"tts-1"},{"id":"nano-tts"},{"id":"tts-1"}]}"#.utf8)
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { DemoOnlyTTSURLProtocol.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DemoOnlyTTSURLProtocol.self]
        let provider = OpenAICompatibleTTSProvider(
            baseURL: "https://tts.example",
            apiKeyProvider: { "fixture" },
            urlSession: URLSession(configuration: configuration)
        )

        #expect(try await provider.models() == ["tts-1", "nano-tts"])
    }

    private func makeProvider(
        baseURL: String = "https://tts.example",
        configuredVoice: String = ""
    ) -> OpenAICompatibleTTSProvider {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DemoOnlyTTSURLProtocol.self]
        return OpenAICompatibleTTSProvider(
            baseURL: baseURL,
            configuredVoice: configuredVoice,
            apiKeyProvider: { "fixture" },
            urlSession: URLSession(configuration: configuration)
        )
    }

    /// 连接测试专用：把既有的 `DemoOnlyTTSURLProtocol` 接到 `DemoOnlyTTSRecorder` 上。
    private func makeConnectionProvider(
        recorder: DemoOnlyTTSRecorder,
        configuredVoice: String = ""
    ) -> OpenAICompatibleTTSProvider {
        DemoOnlyTTSURLProtocol.handler = { request in try recorder.handle(request) }
        return makeProvider(baseURL: "https://tts.example/v1", configuredVoice: configuredVoice)
    }

    private func stub(status: Int, body: String = "") {
        DemoOnlyTTSURLProtocol.handler = { request in
            let url = try #require(request.url)
            return (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
    }

    @Test
    func modelsReturnsEmptyListWhenEndpointIsMissing() async throws {
        for status in [404, 405, 501] {
            stub(status: status)
            defer { DemoOnlyTTSURLProtocol.handler = nil }
            #expect(try await makeProvider().models().isEmpty)
        }
    }

    @Test
    func modelsThrowsUnauthorizedInsteadOfReturningEmptyList() async throws {
        stub(status: 401)
        defer { DemoOnlyTTSURLProtocol.handler = nil }
        do {
            _ = try await makeProvider().models()
            Issue.record("401 应当抛出鉴权错误，而不是返回空列表")
        } catch let error as TTSServiceError {
            #expect(error == .unauthorized("HTTP 401"))
        }
    }

    @Test
    func modelsReportsTimeoutAsNetworkFailure() async throws {
        DemoOnlyTTSURLProtocol.handler = { _ in throw URLError(.timedOut) }
        defer { DemoOnlyTTSURLProtocol.handler = nil }
        do {
            _ = try await makeProvider().models()
            Issue.record("超时应当抛出网络错误")
        } catch let error as TTSServiceError {
            #expect(error == .networkFailure("请求超时"))
        }
    }

    @Test
    func modelsTreatsNonJSONBodyAsEmptyList() async throws {
        stub(status: 200, body: "<html>not json</html>")
        defer { DemoOnlyTTSURLProtocol.handler = nil }
        #expect(try await makeProvider().models().isEmpty)
    }

    @Test
    func voicesFallBackToBuiltInListOnlyWhenEndpointIsMissing() async throws {
        stub(status: 404)
        defer { DemoOnlyTTSURLProtocol.handler = nil }
        let fallback = try await makeProvider().voices()
        #expect(fallback.contains { $0.id == "alloy" })

        stub(status: 401)
        do {
            _ = try await makeProvider().voices()
            Issue.record("音色列表 401 应当抛出鉴权错误，而不是静默回退内置音色")
        } catch let error as TTSServiceError {
            #expect(error == .unauthorized("HTTP 401"))
        }
    }

    @Test
    func connectionTestStillSynthesizesWhenVoiceListIsTemporarilyDown() async throws {
        let recorder = DemoOnlyTTSRecorder()
        recorder.voicesStatusCode = 503
        recorder.requiresDemoVoice = false
        defer { DemoOnlyTTSURLProtocol.handler = nil }

        let outcome = try await makeConnectionProvider(recorder: recorder).testConnectionOutcome()

        // 目录故障不阻断合成：GET 一次、POST 一次，没有重试。
        #expect(recorder.requestedPaths == ["GET /v1/audio/voices", "POST /v1/audio/speech"])
        #expect(recorder.requestedVoices == ["alloy"])
        #expect(outcome.testedVoice == "alloy")
        let reason = try #require(outcome.voiceListUnavailableReason)
        guard case .serverError(let statusCode, _) = reason else {
            Issue.record("503 应如实记为「音色列表暂不可用」")
            return
        }
        #expect(statusCode == 503)
    }

    @Test
    func connectionTestPassesThroughProtocolEntryWhenVoiceListIsTemporarilyDown() async throws {
        let recorder = DemoOnlyTTSRecorder()
        recorder.voicesStatusCode = 503
        recorder.requiresDemoVoice = false
        defer { DemoOnlyTTSURLProtocol.handler = nil }

        try await makeConnectionProvider(recorder: recorder).testConnection()

        #expect(recorder.requestedPaths == ["GET /v1/audio/voices", "POST /v1/audio/speech"])
    }

    @Test
    func connectionTestFailsWithSpeechErrorWhenVoiceListIsDown() async throws {
        let recorder = DemoOnlyTTSRecorder()
        recorder.voicesStatusCode = 503
        recorder.speechStatusCode = 500
        recorder.requiresDemoVoice = false
        defer { DemoOnlyTTSURLProtocol.handler = nil }

        do {
            _ = try await makeConnectionProvider(recorder: recorder).testConnectionOutcome()
            Issue.record("POST 失败不能算连接成功")
        } catch let error as TTSServiceError {
            guard case .serverError(let statusCode, _) = error else {
                Issue.record("错误应来自 POST 合成，而不是音色目录")
                return
            }
            #expect(statusCode == 500)
        }
        #expect(recorder.requestedPaths == ["GET /v1/audio/voices", "POST /v1/audio/speech"])
    }

    @Test
    func connectionTestDoesNotRetryOrDegradeOnUnauthorizedOrRateLimit() async throws {
        for status in [401, 403, 429] {
            let recorder = DemoOnlyTTSRecorder()
            recorder.voicesStatusCode = status
            recorder.requiresDemoVoice = false
            defer { DemoOnlyTTSURLProtocol.handler = nil }

            do {
                _ = try await makeConnectionProvider(recorder: recorder).testConnectionOutcome()
                Issue.record("HTTP \(status) 应当直接失败：不重试，也不降级去合成")
            } catch let error as TTSServiceError {
                if status == 429 {
                    #expect(error == .rateLimited("HTTP 429"))
                } else {
                    #expect(error == .unauthorized("HTTP \(status)"))
                }
            }
            // GET 一次、POST 零次。
            #expect(recorder.requestedPaths == ["GET /v1/audio/voices"])
        }
    }

    @Test
    func connectionTestSkipsVoiceListWhenVoiceIsConfigured() async throws {
        let recorder = DemoOnlyTTSRecorder()
        recorder.requiresDemoVoice = false
        defer { DemoOnlyTTSURLProtocol.handler = nil }

        let outcome = try await makeConnectionProvider(
            recorder: recorder,
            configuredVoice: "custom-voice"
        ).testConnectionOutcome()

        #expect(recorder.requestedPaths == ["POST /v1/audio/speech"])
        #expect(recorder.requestedVoices == ["custom-voice"])
        #expect(outcome.voiceListUnavailableReason == nil)
    }

    @Test
    func connectionTestUsesServerAdvertisedVoice() async throws {
        let recorder = DemoOnlyTTSRecorder()
        defer { DemoOnlyTTSURLProtocol.handler = nil }

        let outcome = try await makeConnectionProvider(recorder: recorder).testConnectionOutcome()

        #expect(recorder.requestedPaths == ["GET /v1/audio/voices", "POST /v1/audio/speech"])
        #expect(recorder.requestedVoices == ["demo"])
        #expect(outcome.testedVoice == "demo")
        #expect(outcome.voiceListUnavailableReason == nil)
    }

    @Test
    func connectionTestFailsWhenSpeechFailsEvenIfVoiceListIsFine() async throws {
        let recorder = DemoOnlyTTSRecorder()
        recorder.speechStatusCode = 500
        defer { DemoOnlyTTSURLProtocol.handler = nil }

        do {
            _ = try await makeConnectionProvider(recorder: recorder).testConnectionOutcome()
            Issue.record("目录正常但 POST 失败，不能算连接成功")
        } catch let error as TTSServiceError {
            guard case .serverError(let statusCode, _) = error else {
                Issue.record("错误应来自 POST 合成")
                return
            }
            #expect(statusCode == 500)
        }
        #expect(recorder.requestedPaths == ["GET /v1/audio/voices", "POST /v1/audio/speech"])
        #expect(recorder.requestedVoices == ["demo"])
    }

    @Test
    func connectionTestTreatsVoiceListTimeoutAsTemporaryFailure() async throws {
        let recorder = DemoOnlyTTSRecorder()
        recorder.requiresDemoVoice = false
        DemoOnlyTTSURLProtocol.handler = { request in
            let url = try #require(request.url)
            if url.path == "/v1/audio/voices" { throw URLError(.timedOut) }
            return try recorder.handle(request)
        }
        defer { DemoOnlyTTSURLProtocol.handler = nil }

        let outcome = try await makeProvider(baseURL: "https://tts.example/v1").testConnectionOutcome()

        #expect(recorder.requestedPaths == ["POST /v1/audio/speech"])
        #expect(recorder.requestedVoices == ["alloy"])
        #expect(outcome.voiceListUnavailableReason == .networkFailure("请求超时"))
    }

    @Test
    func connectionTestKeepsAlloyFallbackWithoutWarningWhenVoiceEndpointIsMissing() async throws {
        let recorder = DemoOnlyTTSRecorder()
        recorder.voicesStatusCode = 404
        recorder.requiresDemoVoice = false
        defer { DemoOnlyTTSURLProtocol.handler = nil }

        let outcome = try await makeConnectionProvider(recorder: recorder).testConnectionOutcome()

        #expect(recorder.requestedPaths == ["GET /v1/audio/voices", "POST /v1/audio/speech"])
        #expect(recorder.requestedVoices == ["alloy"])
        // 端点不存在是正常分支，不该报成「音色列表暂不可用」。
        #expect(outcome.voiceListUnavailableReason == nil)
    }

    @Test
    func loginUISelectAndButtonActionParse() {
        let rule = LegadoHTTPTTSRule(
            id: 1,
            name: "fixture",
            url: "https://tts.example/speech",
            loginUi: """
            [
              {"name":"音色","type":"select","chars":["豆包","零一万物"],"default":"零一万物","action":"setVoice(result['音色'])"},
              {"name":"保存音色","type":"button","action":"saveVoice()"},
              {"name":"开关","type":"toggle","chars":["开","关",3],"default":true}
            ]
            """
        )
        let fields = rule.parseLoginUIFields()
        #expect(fields.count == 3)
        #expect(fields[0].isSelect)
        #expect(fields[0].chars == ["豆包", "零一万物"])
        #expect(fields[0].defaultValue == "零一万物")
        #expect(fields[0].action == "setVoice(result['音色'])")
        #expect(fields[1].isButton)
        #expect(fields[1].action == "saveVoice()")
        #expect(fields[2].isSelect)
        #expect(fields[2].defaultValue == "true")
        #expect(fields[2].chars == ["开", "关", "3"])
    }
}

private final class DemoOnlyTTSRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var voices: [String] = []
    private var paths: [String] = []

    /// `/v1/audio/voices` 的状态码；默认 200（返回 demo 列表）。只在发请求前设置。
    var voicesStatusCode: Int = 200
    /// `/v1/audio/speech` 的状态码；默认 200（返回假音频头）。只在发请求前设置。
    var speechStatusCode: Int = 200
    /// 是否只接受 `demo` 音色；默认 true，保持既有断言不变。
    var requiresDemoVoice: Bool = true

    var requestedVoices: [String] {
        lock.lock()
        defer { lock.unlock() }
        return voices
    }

    /// 按顺序记录的 `METHOD path`，用来断言 GET / POST 各发生了几次。
    var requestedPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return paths
    }

    func handle(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        let method = request.httpMethod ?? "GET"
        lock.lock()
        paths.append("\(method) \(url.path)")
        lock.unlock()
        switch url.path {
        case "/v1/audio/voices":
            guard voicesStatusCode == 200 else {
                return (response(url: url, statusCode: voicesStatusCode), Data())
            }
            let data = Data(#"{"data":[{"id":"demo","name":"Demo"}]}"#.utf8)
            return (response(url: url, statusCode: 200), data)
        case "/v1/audio/speech":
            let payload = try #require(
                JSONSerialization.jsonObject(with: bodyData(from: request)) as? [String: Any]
            )
            let voice = try #require(payload["voice"] as? String)
            lock.lock()
            voices.append(voice)
            lock.unlock()
            guard !requiresDemoVoice || voice == "demo" else {
                return (
                    response(url: url, statusCode: 400),
                    Data(#"{"error":"voice_not_found"}"#.utf8)
                )
            }
            guard speechStatusCode == 200 else {
                return (
                    response(url: url, statusCode: speechStatusCode),
                    Data(#"{"error":"speech_failed"}"#.utf8)
                )
            }
            return (response(url: url, statusCode: 200), Data([0x49, 0x44, 0x33, 0x00]))
        default:
            return (response(url: url, statusCode: 404), Data())
        }
    }

    private func bodyData(from request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    private func response(url: URL, statusCode: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
    }
}

private final class DemoOnlyTTSURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "tts.example"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
