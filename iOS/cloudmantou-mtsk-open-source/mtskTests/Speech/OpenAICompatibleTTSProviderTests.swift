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

    private func makeProvider(baseURL: String = "https://tts.example") -> OpenAICompatibleTTSProvider {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DemoOnlyTTSURLProtocol.self]
        return OpenAICompatibleTTSProvider(
            baseURL: baseURL,
            apiKeyProvider: { "fixture" },
            urlSession: URLSession(configuration: configuration)
        )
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

    var requestedVoices: [String] {
        lock.lock()
        defer { lock.unlock() }
        return voices
    }

    func handle(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        switch url.path {
        case "/v1/audio/voices":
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
            guard voice == "demo" else {
                return (
                    response(url: url, statusCode: 400),
                    Data(#"{"error":"voice_not_found"}"#.utf8)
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
