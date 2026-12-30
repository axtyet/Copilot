import CryptoKit
import Foundation
import Testing
@testable import mtsk

/// H01–H03：冻结六家原生厂商的合成请求形状、响应解析与错误分类。
/// 改前基线：全部断言针对共享发送抽取前的现有实现；共享发送只替换发送与 HTTP 响应校验。
@Suite("TTS 厂商合成请求与响应契约", .serialized)
struct TTSProviderSynthesisContractTests {
    // MARK: - H01 请求形状与成功解析

    @Test
    func fishRequestShapeAndRawAudioResponse() async throws {
        let stub = SynthesisStub()
        defer { stub.reset() }
        let audio = Data([0x49, 0x44, 0x33, 0x01, 0x02])
        stub.respond(status: 200, data: audio)

        let provider = FishTTSProvider(
            baseURL: "https://fish.example/v1/tts",
            defaultModel: "s2.1-pro-free",
            apiKeyProvider: { "fish-key" },
            urlSession: stub.makeSession()
        )
        let output = try await provider.synthesize(
            TTSSynthesisRequest(text: " 测试正文 ", voice: "voice-1", speed: 1.25, format: .mp3)
        )

        let recorded = try #require(stub.requests.first)
        #expect(stub.requests.count == 1)
        #expect(recorded.method == "POST")
        #expect(recorded.url == "https://fish.example/v1/tts")
        #expect(recorded.timeout == 30)
        #expect(recorded.header("Authorization") == "Bearer fish-key")
        #expect(recorded.header("Content-Type") == "application/json")
        let body = try recorded.jsonBody()
        #expect(body["text"] as? String == "测试正文")
        #expect(body["format"] as? String == "mp3")
        #expect(body["normalize"] as? Bool == true)
        #expect(body["reference_id"] as? String == "voice-1")
        let prosody = try #require(body["prosody"] as? [String: Any])
        #expect(prosody["speed"] as? Double == 1.25)

        let artifact = try audioArtifact(from: output)
        #expect(artifact.audioData == audio)
        #expect(artifact.format == .mp3)
        #expect(artifact.duration == nil)
        #expect(artifact.fileURL == nil)
    }

    @Test
    func openAICompatibleRequestShapeAndRawAudioResponse() async throws {
        let stub = SynthesisStub()
        defer { stub.reset() }
        let audio = Data([0x49, 0x44, 0x33, 0x03])
        stub.respond(status: 200, data: audio)

        let provider = OpenAICompatibleTTSProvider(
            baseURL: "https://openai.example/v1",
            defaultModel: "tts-1",
            configuredVoice: "",
            apiKeyProvider: { "openai-key" },
            urlSession: stub.makeSession()
        )
        let output = try await provider.synthesize(
            TTSSynthesisRequest(text: " 测试正文 ", voice: "nova", speed: 2.0, format: .mp3)
        )

        let recorded = try #require(stub.requests.first)
        #expect(stub.requests.count == 1)
        #expect(recorded.method == "POST")
        #expect(recorded.url == "https://openai.example/v1/audio/speech")
        #expect(recorded.timeout == 30)
        #expect(recorded.header("Authorization") == "Bearer openai-key")
        #expect(recorded.header("Content-Type") == "application/json")
        let body = try recorded.jsonBody()
        #expect(body["model"] as? String == "tts-1")
        #expect(body["input"] as? String == "测试正文")
        #expect(body["voice"] as? String == "nova")
        #expect(body["response_format"] as? String == "mp3")
        #expect(body["speed"] as? Double == 2.0)

        let artifact = try audioArtifact(from: output)
        #expect(artifact.audioData == audio)
        #expect(artifact.format == .mp3)
    }

    @Test
    func doubaoRequestShapeAndBase64AudioResponse() async throws {
        let stub = SynthesisStub()
        defer { stub.reset() }
        let audio = Data([0x49, 0x44, 0x33, 0x04])
        stub.respond(
            status: 200,
            data: Data(#"{"code":3000,"message":"ok","data":"\#(audio.base64EncodedString())"}"#.utf8)
        )

        let provider = DoubaoTTSProvider(
            endpoint: "https://doubao.example/api/v1/tts",
            defaultModel: "volc.tts_v3.default",
            credentialProvider: { id in
                switch id {
                case "appId": return "app-1"
                case "accessToken": return "token-1"
                case "resourceId": return "volc.tts.default"
                default: return ""
                }
            },
            urlSession: stub.makeSession()
        )
        let output = try await provider.synthesize(
            TTSSynthesisRequest(text: " 测试正文 ", voice: "zh_female_shuangkuai", speed: 1.25, format: .mp3)
        )

        let recorded = try #require(stub.requests.first)
        #expect(stub.requests.count == 1)
        #expect(recorded.method == "POST")
        #expect(recorded.url == "https://doubao.example/api/v1/tts")
        #expect(recorded.timeout == 30)
        #expect(recorded.header("Authorization") == "Bearer;token-1")
        #expect(recorded.header("Content-Type") == "application/json")
        let body = try recorded.jsonBody()
        let app = try #require(body["app"] as? [String: Any])
        #expect(app["appid"] as? String == "app-1")
        #expect(app["token"] as? String == "token-1")
        #expect(app["cluster"] as? String == "volc.tts.default")
        let user = try #require(body["user"] as? [String: Any])
        #expect(user["uid"] as? String == "mtsk_user")
        let audioDict = try #require(body["audio"] as? [String: Any])
        #expect(audioDict["voice_type"] as? String == "zh_female_shuangkuai")
        #expect(audioDict["encoding"] as? String == "mp3")
        #expect(audioDict["speed_ratio"] as? Double == 1.25)
        #expect(audioDict["volume_ratio"] as? Double == 1.0)
        #expect(audioDict["pitch_ratio"] as? Double == 1.0)
        let request = try #require(body["request"] as? [String: Any])
        let reqid = try #require(request["reqid"] as? String)
        #expect(UUID(uuidString: reqid) != nil)
        #expect(request["text"] as? String == "测试正文")
        #expect(request["text_type"] as? String == "plain")
        #expect(request["operation"] as? String == "query")

        let artifact = try audioArtifact(from: output)
        #expect(artifact.audioData == audio)
        #expect(artifact.format == .mp3)
    }

    @Test
    func miniMaxRequestShapeAndHexAudioResponse() async throws {
        let stub = SynthesisStub()
        defer { stub.reset() }
        stub.respond(status: 200, data: Data(#"{"base_resp":{"status_code":0},"data":{"audio":"49443305"}}"#.utf8))

        let provider = MiniMaxTTSProvider(
            endpoint: "https://minimax.example/v1/t2a_v2",
            defaultModel: "speech-01-turbo",
            apiKeyProvider: { "minimax-key" },
            urlSession: stub.makeSession()
        )
        let output = try await provider.synthesize(
            TTSSynthesisRequest(
                text: " 测试正文 ",
                voice: "female-shaonv",
                speed: 3.0,
                pitch: 2,
                emotion: "happy",
                format: .mp3
            )
        )

        let recorded = try #require(stub.requests.first)
        #expect(stub.requests.count == 1)
        #expect(recorded.method == "POST")
        #expect(recorded.url == "https://minimax.example/v1/t2a_v2")
        #expect(recorded.timeout == 30)
        #expect(recorded.header("Authorization") == "Bearer minimax-key")
        #expect(recorded.header("Content-Type") == "application/json")
        let body = try recorded.jsonBody()
        #expect(body["model"] as? String == "speech-01-turbo")
        #expect(body["text"] as? String == "测试正文")
        #expect(body["stream"] as? Bool == false)
        let voiceSetting = try #require(body["voice_setting"] as? [String: Any])
        #expect(voiceSetting["voice_id"] as? String == "female-shaonv")
        #expect(voiceSetting["speed"] as? Double == 2.0)
        #expect(voiceSetting["vol"] as? Double == 1.0)
        #expect(voiceSetting["pitch"] as? Int == 2)
        #expect(voiceSetting["emotion"] as? String == "happy")
        let audioSetting = try #require(body["audio_setting"] as? [String: Any])
        #expect(audioSetting["sample_rate"] as? Int == 32000)
        #expect(audioSetting["bitrate"] as? Int == 128000)
        #expect(audioSetting["format"] as? String == "mp3")
        #expect(audioSetting["channel"] as? Int == 1)

        let artifact = try audioArtifact(from: output)
        #expect(artifact.audioData == Data([0x49, 0x44, 0x33, 0x05]))
        #expect(artifact.format == .mp3)
    }

    @Test
    func mimoRequestShapeAndBase64AudioResponse() async throws {
        let stub = SynthesisStub()
        defer { stub.reset() }
        let audio = Data([0x49, 0x44, 0x33, 0x06])
        stub.respond(
            status: 200,
            data: Data(#"{"choices":[{"message":{"audio":{"data":"\#(audio.base64EncodedString())"}}}]}"#.utf8)
        )

        let provider = MiMoTTSProvider(
            endpoint: "https://mimo.example/v1/chat/completions",
            defaultModel: "mimo-v2.5-tts",
            apiKeyProvider: { "mimo-key" },
            urlSession: stub.makeSession()
        )
        let output = try await provider.synthesize(
            TTSSynthesisRequest(text: " 测试正文 ", voice: "bingtang", speed: 1.25, format: .mp3)
        )

        let recorded = try #require(stub.requests.first)
        #expect(stub.requests.count == 1)
        #expect(recorded.method == "POST")
        #expect(recorded.url == "https://mimo.example/v1/chat/completions")
        #expect(recorded.timeout == 30)
        #expect(recorded.header("Authorization") == "Bearer mimo-key")
        #expect(recorded.header("api-key") == "mimo-key")
        #expect(recorded.header("Content-Type") == "application/json")
        let body = try recorded.jsonBody()
        #expect(body["model"] as? String == "mimo-v2.5-tts")
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.count == 2)
        #expect(messages[0]["role"] as? String == "user")
        #expect(messages[0]["content"] as? String == "请朗读以下内容")
        #expect(messages[1]["role"] as? String == "assistant")
        #expect(messages[1]["content"] as? String == "测试正文")
        let audioDict = try #require(body["audio"] as? [String: Any])
        #expect(audioDict["voice"] as? String == "冰糖")
        #expect(audioDict["format"] as? String == "mp3")
        #expect(audioDict["speed"] as? Double == 1.25)

        let artifact = try audioArtifact(from: output)
        #expect(artifact.audioData == audio)
        #expect(artifact.format == .mp3)
    }

    @Test
    func xunfeiRequestShapeAndAudioResponse() async throws {
        let stub = SynthesisStub()
        defer { stub.reset() }
        let audio = Data([0x49, 0x44, 0x33, 0x07])
        stub.respond(status: 200, data: audio, headers: ["Content-Type": "audio/mpeg"])

        let provider = XunfeiTTSProvider(
            endpoint: "https://xunfei.example/v1/service/v1/tts",
            credentialProvider: { id in
                switch id {
                case "appId": return "app-1"
                case "apiKey": return "key-1"
                case "apiSecret": return "secret-1"
                default: return ""
                }
            },
            urlSession: stub.makeSession()
        )
        let output = try await provider.synthesize(
            TTSSynthesisRequest(text: "测试 正文", voice: "xiaoyan", speed: 1.0, format: .mp3)
        )

        let recorded = try #require(stub.requests.first)
        #expect(stub.requests.count == 1)
        #expect(recorded.method == "POST")
        #expect(recorded.url == "https://xunfei.example/v1/service/v1/tts")
        #expect(recorded.timeout == 30)
        #expect(recorded.header("X-Appid") == "app-1")
        #expect(recorded.header("Content-Type") == "application/x-www-form-urlencoded; charset=utf-8")
        let curTime = try #require(recorded.header("X-CurTime"))
        #expect(Int(curTime) != nil)
        let paramBase64 = try #require(recorded.header("X-Param"))
        let checksumSource = "key-1" + curTime + paramBase64
        let expectedChecksum = Insecure.MD5.hash(data: Data(checksumSource.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        #expect(recorded.header("X-CheckSum") == expectedChecksum)
        let paramData = try #require(Data(base64Encoded: paramBase64))
        let param = try #require(JSONSerialization.jsonObject(with: paramData) as? [String: Any])
        #expect(param["auf"] as? String == "audio/L16;rate=16000")
        #expect(param["aue"] as? String == "lame")
        #expect(param["voice_name"] as? String == "xiaoyan")
        #expect(param["speed"] as? String == "50")
        #expect(param["volume"] as? String == "50")
        #expect(param["pitch"] as? String == "50")
        #expect(param["engine_type"] as? String == "intp65")
        let bodyString = try #require(String(data: recorded.body, encoding: .utf8))
        let queryURL = try #require(URL(string: "https://xunfei.example/query?\(bodyString)"))
        let textItem = URLComponents(url: queryURL, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "text" }
        #expect(textItem?.value == "测试 正文")

        let artifact = try audioArtifact(from: output)
        #expect(artifact.audioData == audio)
        #expect(artifact.format == .mp3)
    }

    // MARK: - H02 状态码与响应体分类

    @Test
    func fishErrorClassification() async throws {
        let stub = SynthesisStub()
        defer { stub.reset() }
        let provider = FishTTSProvider(
            baseURL: "https://fish.example/v1/tts",
            apiKeyProvider: { "fish-key" },
            urlSession: stub.makeSession()
        )
        let request = TTSSynthesisRequest(text: "测试正文")

        stub.respond(status: 401, data: Data("bad key".utf8))
        await expectServiceError(.unauthorized("bad key")) { try await provider.synthesize(request) }
        stub.respond(status: 401, data: Data())
        await expectServiceError(.unauthorized("")) { try await provider.synthesize(request) }
        stub.respond(status: 401, data: undecodableBody)
        await expectServiceError(.unauthorized("API Key 无效")) { try await provider.synthesize(request) }
        stub.respond(status: 402, data: Data("payment".utf8))
        await expectServiceError(.serverError(statusCode: 402, message: "payment")) { try await provider.synthesize(request) }
        stub.respond(status: 403, data: Data("forbidden".utf8))
        await expectServiceError(.serverError(statusCode: 403, message: "forbidden")) { try await provider.synthesize(request) }
        stub.respond(status: 429, data: Data("slow down".utf8))
        await expectServiceError(.rateLimited("slow down")) { try await provider.synthesize(request) }
        stub.respond(status: 429, data: Data())
        await expectServiceError(.rateLimited("")) { try await provider.synthesize(request) }
        stub.respond(status: 429, data: undecodableBody)
        await expectServiceError(.rateLimited("请求频率过高")) { try await provider.synthesize(request) }
        stub.respond(status: 500, data: Data())
        await expectServiceError(.serverError(statusCode: 500, message: "")) { try await provider.synthesize(request) }
        stub.respond(status: 500, data: undecodableBody)
        await expectServiceError(.serverError(statusCode: 500, message: "HTTP 状态码 500")) { try await provider.synthesize(request) }
        stub.respond(status: 200, data: Data())
        await expectServiceError(.emptyAudioData) { try await provider.synthesize(request) }
    }

    @Test
    func openAICompatibleErrorClassification() async throws {
        let stub = SynthesisStub()
        defer { stub.reset() }
        let provider = OpenAICompatibleTTSProvider(
            baseURL: "https://openai.example/v1",
            apiKeyProvider: { "openai-key" },
            urlSession: stub.makeSession()
        )
        let request = TTSSynthesisRequest(text: "测试正文", voice: "nova")

        stub.respond(status: 401, data: Data("bad key".utf8))
        await expectServiceError(.unauthorized("bad key")) { try await provider.synthesize(request) }
        stub.respond(status: 401, data: Data())
        await expectServiceError(.unauthorized("")) { try await provider.synthesize(request) }
        stub.respond(status: 401, data: undecodableBody)
        await expectServiceError(.unauthorized("API Key 鉴权失败")) { try await provider.synthesize(request) }
        stub.respond(status: 402, data: Data("payment".utf8))
        await expectServiceError(.serverError(statusCode: 402, message: "payment")) { try await provider.synthesize(request) }
        stub.respond(status: 403, data: Data())
        await expectServiceError(.serverError(statusCode: 403, message: "")) { try await provider.synthesize(request) }
        stub.respond(status: 403, data: undecodableBody)
        await expectServiceError(.serverError(statusCode: 403, message: "HTTP 状态码 403")) { try await provider.synthesize(request) }
        stub.respond(status: 429, data: Data())
        await expectServiceError(.rateLimited("")) { try await provider.synthesize(request) }
        stub.respond(status: 429, data: undecodableBody)
        await expectServiceError(.rateLimited("请求超限，触发频率限制(429)")) { try await provider.synthesize(request) }
        stub.respond(status: 500, data: Data("boom".utf8))
        await expectServiceError(.serverError(statusCode: 500, message: "boom")) { try await provider.synthesize(request) }
        stub.respond(status: 200, data: Data())
        await expectServiceError(.emptyAudioData) { try await provider.synthesize(request) }
    }

    @Test
    func doubaoErrorClassification() async throws {
        let stub = SynthesisStub()
        defer { stub.reset() }
        let provider = DoubaoTTSProvider(
            endpoint: "https://doubao.example/api/v1/tts",
            credentialProvider: { id in
                switch id {
                case "appId": return "app-1"
                case "accessToken": return "token-1"
                default: return ""
                }
            },
            urlSession: stub.makeSession()
        )
        let request = TTSSynthesisRequest(text: "测试正文")

        stub.respond(status: 401, data: Data("denied".utf8))
        await expectServiceError(.unauthorized("denied")) { try await provider.synthesize(request) }
        stub.respond(status: 401, data: Data())
        await expectServiceError(.unauthorized("")) { try await provider.synthesize(request) }
        stub.respond(status: 403, data: undecodableBody)
        await expectServiceError(.unauthorized("火山引擎鉴权失败")) { try await provider.synthesize(request) }
        stub.respond(status: 402, data: Data())
        await expectServiceError(.serverError(statusCode: 402, message: "")) { try await provider.synthesize(request) }
        stub.respond(status: 402, data: undecodableBody)
        await expectServiceError(.serverError(statusCode: 402, message: "HTTP 402")) { try await provider.synthesize(request) }
        stub.respond(status: 429, data: Data())
        await expectServiceError(.rateLimited("")) { try await provider.synthesize(request) }
        stub.respond(status: 429, data: undecodableBody)
        await expectServiceError(.rateLimited("火山引擎请求频率超限(429)")) { try await provider.synthesize(request) }
        stub.respond(status: 500, data: Data("boom".utf8))
        await expectServiceError(.serverError(statusCode: 500, message: "boom")) { try await provider.synthesize(request) }
        stub.respond(status: 200, data: Data(#"{"code":3001,"message":"bad voice"}"#.utf8))
        await expectServiceError(.serverError(statusCode: 3001, message: "bad voice")) { try await provider.synthesize(request) }
        stub.respond(status: 200, data: Data(#"{"code":3000,"data":""}"#.utf8))
        await expectServiceError(.emptyAudioData) { try await provider.synthesize(request) }
        stub.respond(status: 200, data: Data(#"{"code":3000,"data":"not base64!!"}"#.utf8))
        await expectServiceError(.emptyAudioData) { try await provider.synthesize(request) }
        stub.respond(status: 200, data: Data("not json".utf8))
        await expectServiceError(.emptyAudioData) { try await provider.synthesize(request) }
    }

    @Test
    func miniMaxErrorClassification() async throws {
        let stub = SynthesisStub()
        defer { stub.reset() }
        let provider = MiniMaxTTSProvider(
            endpoint: "https://minimax.example/v1/t2a_v2",
            apiKeyProvider: { "minimax-key" },
            urlSession: stub.makeSession()
        )
        let request = TTSSynthesisRequest(text: "测试正文")

        stub.respond(status: 401, data: Data("denied".utf8))
        await expectServiceError(.unauthorized("denied")) { try await provider.synthesize(request) }
        stub.respond(status: 401, data: Data())
        await expectServiceError(.unauthorized("")) { try await provider.synthesize(request) }
        stub.respond(status: 403, data: undecodableBody)
        await expectServiceError(.unauthorized("MiniMax API Key 鉴权失败")) { try await provider.synthesize(request) }
        stub.respond(status: 402, data: Data())
        await expectServiceError(.serverError(statusCode: 402, message: "")) { try await provider.synthesize(request) }
        stub.respond(status: 402, data: undecodableBody)
        await expectServiceError(.serverError(statusCode: 402, message: "HTTP 402")) { try await provider.synthesize(request) }
        stub.respond(status: 429, data: Data())
        await expectServiceError(.rateLimited("")) { try await provider.synthesize(request) }
        stub.respond(status: 429, data: undecodableBody)
        await expectServiceError(.rateLimited("MiniMax 请求频率超限(429)")) { try await provider.synthesize(request) }
        stub.respond(status: 500, data: Data("boom".utf8))
        await expectServiceError(.serverError(statusCode: 500, message: "boom")) { try await provider.synthesize(request) }
        stub.respond(status: 200, data: Data(#"{"base_resp":{"status_code":1004,"status_msg":"bad token"}}"#.utf8))
        await expectServiceError(.serverError(statusCode: 1004, message: "bad token")) { try await provider.synthesize(request) }
        stub.respond(status: 200, data: Data(#"{"data":{"audio":""}}"#.utf8))
        await expectServiceError(.emptyAudioData) { try await provider.synthesize(request) }
        stub.respond(status: 200, data: Data(#"{"data":{"audio":"zz"}}"#.utf8))
        await expectServiceError(.emptyAudioData) { try await provider.synthesize(request) }
        stub.respond(status: 200, data: Data("not json".utf8))
        await expectServiceError(.emptyAudioData) { try await provider.synthesize(request) }
    }

    @Test
    func mimoErrorClassification() async throws {
        let stub = SynthesisStub()
        defer { stub.reset() }
        let provider = MiMoTTSProvider(
            endpoint: "https://mimo.example/v1/chat/completions",
            apiKeyProvider: { "mimo-key" },
            urlSession: stub.makeSession()
        )
        let request = TTSSynthesisRequest(text: "测试正文")

        stub.respond(status: 401, data: Data("denied".utf8))
        await expectServiceError(.unauthorized("denied")) { try await provider.synthesize(request) }
        stub.respond(status: 401, data: Data())
        await expectServiceError(.unauthorized("")) { try await provider.synthesize(request) }
        stub.respond(status: 403, data: undecodableBody)
        await expectServiceError(.unauthorized("API Key 鉴权未通过")) { try await provider.synthesize(request) }
        stub.respond(status: 402, data: Data("ignored".utf8))
        await expectServiceError(
            .unauthorized("小米 MiMo 账户余额不足或额度已用尽 (402)，请在设置中配置自定义 Key")
        ) { try await provider.synthesize(request) }
        stub.respond(status: 429, data: Data())
        await expectServiceError(.rateLimited("")) { try await provider.synthesize(request) }
        stub.respond(status: 429, data: undecodableBody)
        await expectServiceError(.rateLimited("请求频率超限")) { try await provider.synthesize(request) }
        stub.respond(status: 500, data: Data())
        await expectServiceError(.serverError(statusCode: 500, message: "")) { try await provider.synthesize(request) }
        stub.respond(status: 500, data: undecodableBody)
        await expectServiceError(.serverError(statusCode: 500, message: "HTTP 500")) { try await provider.synthesize(request) }
        stub.respond(status: 200, data: Data("not json".utf8))
        await expectServiceError(.emptyAudioData) { try await provider.synthesize(request) }
        stub.respond(status: 200, data: Data(#"{"choices":[{"message":{"audio":{"data":""}}}]}"#.utf8))
        await expectServiceError(.emptyAudioData) { try await provider.synthesize(request) }
        stub.respond(status: 200, data: Data(#"{"choices":[{"message":{"audio":{"data":"not base64!!"}}}]}"#.utf8))
        await expectServiceError(.emptyAudioData) { try await provider.synthesize(request) }
    }

    @Test
    func xunfeiErrorClassificationPreservesOrder() async throws {
        let stub = SynthesisStub()
        defer { stub.reset() }
        let provider = XunfeiTTSProvider(
            endpoint: "https://xunfei.example/v1/service/v1/tts",
            credentialProvider: { id in
                switch id {
                case "appId": return "app-1"
                case "apiKey": return "key-1"
                case "apiSecret": return "secret-1"
                default: return ""
                }
            },
            urlSession: stub.makeSession()
        )
        let request = TTSSynthesisRequest(text: "测试正文")

        // 非 2xx 不提前拦截：音频类型仍按音频返回。
        let audio = Data([0x49, 0x44, 0x33, 0x08])
        for status in [401, 402, 403, 429, 500] {
            stub.respond(status: status, data: audio, headers: ["Content-Type": "audio/mpeg"])
            let output = try await provider.synthesize(request)
            let artifact = try audioArtifact(from: output)
            #expect(artifact.audioData == audio)
            #expect(artifact.format == .mp3)
        }

        // 非音频、非 JSON 的文本正文：现有实现不按 HTTP 状态拦截，按原始字节返回。
        let textBody = Data("upstream text".utf8)
        stub.respond(status: 500, data: textBody, headers: ["Content-Type": "text/plain"])
        let rawText = try audioArtifact(from: try await provider.synthesize(request))
        #expect(rawText.audioData == textBody)
        #expect(rawText.format == .mp3)

        // JSON 业务码：字符串与数字分别识别。
        stub.respond(
            status: 500,
            data: Data(#"{"code":"10105","desc":"auth failed"}"#.utf8),
            headers: ["Content-Type": "application/json"]
        )
        await expectServiceError(.unauthorized("讯飞鉴权失败: auth failed (code: 10105)")) {
            try await provider.synthesize(request)
        }
        stub.respond(
            status: 200,
            data: Data(#"{"code":10106,"desc":"auth failed"}"#.utf8),
            headers: ["Content-Type": "application/json"]
        )
        await expectServiceError(.unauthorized("讯飞鉴权失败: auth failed (code: 10106)")) {
            try await provider.synthesize(request)
        }
        stub.respond(
            status: 200,
            data: Data(#"{"code":"10107","desc":"auth failed"}"#.utf8),
            headers: ["Content-Type": "application/json"]
        )
        await expectServiceError(.unauthorized("讯飞鉴权失败: auth failed (code: 10107)")) {
            try await provider.synthesize(request)
        }
        stub.respond(
            status: 200,
            data: Data(#"{"code":"10110","desc":"quota"}"#.utf8),
            headers: ["Content-Type": "application/json"]
        )
        await expectServiceError(.rateLimited("讯飞调用量已达限额: quota")) {
            try await provider.synthesize(request)
        }
        stub.respond(
            status: 200,
            data: Data(#"{"code":"10001","desc":"bad request"}"#.utf8),
            headers: ["Content-Type": "application/json"]
        )
        await expectServiceError(.serverError(statusCode: 10001, message: "bad request")) {
            try await provider.synthesize(request)
        }

        // 成功业务码 + base64 音频；空正文单独断言。
        let encodedAudio = Data([0x49, 0x44, 0x33, 0x09])
        stub.respond(
            status: 200,
            data: Data(#"{"code":"0","data":"\#(encodedAudio.base64EncodedString())"}"#.utf8),
            headers: ["Content-Type": "application/json"]
        )
        let decoded = try audioArtifact(from: try await provider.synthesize(request))
        #expect(decoded.audioData == encodedAudio)
        #expect(decoded.format == .mp3)

        // 成功业务码但音频不是有效 base64：保留现有兜底顺序。
        stub.respond(
            status: 200,
            data: Data(#"{"code":"0","data":"!!!"}"#.utf8),
            headers: ["Content-Type": "application/json"]
        )
        await expectServiceError(.serverError(statusCode: 0, message: "讯飞接口返回异常")) {
            try await provider.synthesize(request)
        }

        stub.respond(status: 200, data: Data(), headers: ["Content-Type": "application/json"])
        await expectServiceError(.emptyAudioData) { try await provider.synthesize(request) }
    }

    // MARK: - H03 共享发送入口

    @Test
    func transportRejectsNonHTTPResponse() {
        let url = URL(string: "https://stub.example/tts")!
        let plainResponse = URLResponse(
            url: url,
            mimeType: "audio/mpeg",
            expectedContentLength: 4,
            textEncodingName: nil
        )
        do {
            _ = try TTSHTTPTransport.validated(data: Data([0x01, 0x02, 0x03, 0x04]), response: plainResponse)
            Issue.record("非 HTTP 响应应抛出 networkFailure")
        } catch let error as TTSServiceError {
            #expect(error == .networkFailure("无效的 HTTP 响应"))
            #expect(error.errorDescription == "TTS 网络请求失败: 无效的 HTTP 响应")
        } catch {
            Issue.record("应抛出 TTSServiceError，实际 \(error)")
        }
    }

    @Test
    func underlyingNetworkErrorsPropagateUnchanged() async throws {
        let stub = SynthesisStub()
        defer { stub.reset() }
        let provider = FishTTSProvider(
            baseURL: "https://fish.example/v1/tts",
            apiKeyProvider: { "fish-key" },
            urlSession: stub.makeSession()
        )
        let request = TTSSynthesisRequest(text: "测试正文")

        for code in [URLError.Code.timedOut, URLError.Code.cancelled] {
            stub.fail(URLError(code))
            do {
                _ = try await provider.synthesize(request)
                Issue.record("应抛出 URLError.\(code)")
            } catch let error as URLError {
                #expect(error.code == code)
            } catch {
                Issue.record("应保持底层 URLError，实际 \(error)")
            }
        }
    }

    // MARK: - Helpers

    private func audioArtifact(from output: TTSSynthesisOutput) throws -> TTSAudioArtifact {
        guard case .audio(let artifact) = output else {
            throw ContractTestError.unexpectedOutput
        }
        return artifact
    }

    private func expectServiceError(
        _ expected: TTSServiceError,
        from operation: () async throws -> TTSSynthesisOutput
    ) async {
        do {
            _ = try await operation()
            Issue.record("应当抛出 \(expected)，实际成功返回")
        } catch let error as TTSServiceError {
            #expect(error == expected)
            #expect(error.errorDescription == expected.errorDescription)
        } catch {
            Issue.record("应当抛出 TTSServiceError，实际 \(error)")
        }
    }
}

/// 无法按 UTF-8 解码的错误正文，用于冻结各家的兜底文案。
private let undecodableBody = Data([0xFF, 0xFE])

private enum ContractTestError: Error {
    case unexpectedOutput
}

private struct RecordedSynthesisRequest: Sendable {
    let method: String
    let url: String
    let timeout: TimeInterval
    let headers: [String: String]
    let body: Data

    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    func jsonBody() throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }
}

private final class SynthesisStub: @unchecked Sendable {
    private enum Outcome {
        case response(status: Int, data: Data, headers: [String: String])
        case failure(Error)
    }

    private let lock = NSLock()
    private var recorded: [RecordedSynthesisRequest] = []
    private var outcome: Outcome = .response(status: 200, data: Data(), headers: [:])

    var requests: [RecordedSynthesisRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func respond(status: Int, data: Data = Data(), headers: [String: String] = [:]) {
        lock.lock()
        outcome = .response(status: status, data: data, headers: headers)
        lock.unlock()
    }

    func fail(_ error: Error) {
        lock.lock()
        outcome = .failure(error)
        lock.unlock()
    }

    func makeSession() -> URLSession {
        SynthesisStubURLProtocol.handler = { [self] request in
            try handle(request)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SynthesisStubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    func reset() {
        SynthesisStubURLProtocol.handler = nil
    }

    func handle(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let snapshot = RecordedSynthesisRequest(
            method: request.httpMethod ?? "",
            url: request.url?.absoluteString ?? "",
            timeout: request.timeoutInterval,
            headers: request.allHTTPHeaderFields ?? [:],
            body: Self.bodyData(from: request)
        )
        lock.lock()
        recorded.append(snapshot)
        let current = outcome
        lock.unlock()

        switch current {
        case .response(let status, let data, let headers):
            let url = request.url ?? URL(string: "https://stub.invalid")!
            let response = HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            )!
            return (response, data)
        case .failure(let error):
            throw error
        }
    }

    private static func bodyData(from request: URLRequest) -> Data {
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
}

private final class SynthesisStubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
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
