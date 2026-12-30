import Foundation
import Testing
@testable import mtsk

/// H05 / R2 构造入口清点配套：明文 HTTP 许可与脚本运行时行为基线。
/// 只锁定现状，不改生产代码：`.public` 构建下明文 http 的敏感头与 Cookie
/// 被剥离、脚本 Cookie 读写被拒绝；`.capability` 构建下放行；脚本网络默认
/// 超时取 `environment.requestTimeout`。
@Suite("HTTPTTS 明文许可与脚本运行时", .serialized)
struct HTTPTTSInsecureHTTPPolicyTests {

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

    private final class CapturingURLProtocol: URLProtocol, @unchecked Sendable {
        private static let lock = NSLock()
        private static var captured: [URLRequest] = []

        static func reset() { lock.withLock { captured = [] } }
        static func requests() -> [URLRequest] { lock.withLock { captured } }

        override class func canInit(with request: URLRequest) -> Bool {
            guard let scheme = request.url?.scheme?.lowercased() else { return false }
            return scheme == "http" || scheme == "https"
        }

        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Self.lock.withLock { Self.captured.append(request) }
            guard let url = request.url,
                  let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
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

    private final class LockedRequestBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [URLRequest] = []

        func append(_ request: URLRequest) { lock.withLock { storage.append(request) } }
        func values() -> [URLRequest] { lock.withLock { storage } }
    }

    private func makeEnvironment(
        _ flavor: BuildFlavor,
        requestTimeout: TimeInterval = 60,
        javaScriptTimeout: TimeInterval = 3
    ) -> AppEnvironment {
        AppEnvironment(
            buildFlavor: flavor,
            maxSearchConcurrency: 1,
            maxChapterPageCount: 1,
            requestTimeout: requestTimeout,
            javaScriptTimeout: javaScriptTimeout
        )
    }

    private func makeCookieEnvironment() throws -> (
        suite: String,
        defaults: UserDefaults,
        credentials: InMemoryCredentialStore,
        cookieManager: CookieManager
    ) {
        let suite = "tts-insecure-http-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let credentials = InMemoryCredentialStore()
        let cookieManager = CookieManager(userDefaults: defaults, secureStore: credentials)
        return (suite, defaults, credentials, cookieManager)
    }

    private func makeProfile(
        endpoint: String,
        url: String,
        header: String? = nil
    ) -> TTSProviderProfile {
        let rule = LegadoHTTPTTSRule(
            id: 1101,
            name: "明文语音包",
            url: url,
            contentType: "audio/mpeg",
            header: header
        )
        return TTSProviderProfile(
            name: "明文语音包",
            kind: .httpTTS,
            endpoint: endpoint,
            voice: "voiceA",
            synthesisOptions: TTSSynthesisOptions(speed: 1.0, format: .mp3),
            voicePackConfig: TTSVoicePackConfig(
                origin: .legadoHTTPTTS,
                httpRule: rule,
                availableVoices: []
            )
        )
    }

    private func makeSource(_ url: String) throws -> LegadoBookSource {
        let json = "{\"bookSourceName\":\"plain-http\",\"bookSourceUrl\":\"\(url)\",\"enabled\":true}"
        return try JSONDecoder().decode(LegadoBookSource.self, from: Data(json.utf8))
    }

    private func makeRuntime(
        environment: AppEnvironment,
        cookieManager: CookieManager,
        httpBridge: @escaping (URLRequest, Bool, Bool) throws -> (HTTPURLResponse, Data)
    ) -> JSRuntime {
        JSRuntime(
            environment: environment,
            cryptoBridge: CryptoBridge(),
            cookieManager: cookieManager,
            httpBridgeHandler: httpBridge
        )
    }

    private func makeAnalyzer(runtime: JSRuntime) -> LegadoRuleAnalyzer {
        LegadoRuleAnalyzer(
            htmlXPathParser: HTMLXPathParser(),
            jsonPathParser: JSONPathParser(),
            javaScriptRuntime: runtime,
            urlNormalizer: URLNormalizer()
        )
    }

    /// 合成一条指向明文 http 端点的原生请求，返回桩记录到的 URLRequest。
    private func runNativeSynthesis(flavor: BuildFlavor) async throws -> URLRequest {
        CapturingURLProtocol.reset()
        let env = try makeCookieEnvironment()
        defer { env.defaults.removePersistentDomain(forName: env.suite) }

        let profile = makeProfile(
            endpoint: "http://tts.example.test",
            url: "http://tts.example.test/synth?text={{speakText}}",
            header: #"{"Authorization":"Bearer secret-token"}"#
        )
        let ownerKey = "httpTts:\(profile.id.uuidString)"
        let seeded = env.cookieManager.jar(for: CookieOwner(sourceKey: ownerKey))
            .setCookie(for: "http://tts.example.test/", cookieString: "sid=abc")
        #expect(seeded)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CapturingURLProtocol.self]
        let provider = HTTPTTSProvider(
            profile: profile,
            secureStore: env.credentials,
            urlSession: URLSession(configuration: configuration),
            cookieManager: env.cookieManager,
            environment: makeEnvironment(flavor)
        )
        _ = try await provider.synthesize(
            TTSSynthesisRequest(text: "你好", speed: 1.0, format: .mp3, profileID: profile.id)
        )
        let requests = CapturingURLProtocol.requests()
        #expect(requests.count == 1)
        return try #require(requests.first)
    }

    // MARK: - 环境许可

    @Test func environmentInsecureHTTPPermissionMatchesBuildFlavor() {
        #expect(makeEnvironment(.public).allowsInsecureHTTP == false)
        #expect(makeEnvironment(.capability).allowsInsecureHTTP == true)
    }

    // MARK: - 原生请求

    @Test func publicBuildStripsCredentialsFromPlainHTTPNativeRequest() async throws {
        let request = try await runNativeSynthesis(flavor: .public)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
    }

    @Test func capabilityBuildKeepsCredentialsOnPlainHTTPNativeRequest() async throws {
        let request = try await runNativeSynthesis(flavor: .capability)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret-token")
        #expect((request.value(forHTTPHeaderField: "Cookie") ?? "").contains("sid=abc"))
    }

    // MARK: - 脚本运行时：网络许可与超时

    @Test func scriptAjaxStripsCredentialsAndUsesEnvironmentTimeoutInPublicBuild() throws {
        let env = try makeCookieEnvironment()
        defer { env.defaults.removePersistentDomain(forName: env.suite) }
        let box = LockedRequestBox()
        let runtime = makeRuntime(
            environment: makeEnvironment(.public, requestTimeout: 12),
            cookieManager: env.cookieManager,
            httpBridge: { request, _, _ in
                box.append(request)
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/plain"]
                )!
                return (response, Data("ok".utf8))
            }
        )
        let source = try makeSource("http://tts.example.test")
        let params = LegadoRuntimeParams(
            key: nil,
            page: 1,
            baseURL: "http://tts.example.test",
            book: [:],
            chapter: [:],
            filters: [:],
            source: source
        )
        _ = try makeAnalyzer(runtime: runtime).evaluateLegadoJS(
            script: "java.ajax('http://tts.example.test/ping', {Authorization: 'Bearer script-token'});",
            result: nil,
            params: params
        )
        let request = try #require(box.values().first)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.timeoutInterval == 12)
    }

    @Test func scriptAjaxKeepsCredentialsInCapabilityBuild() throws {
        let env = try makeCookieEnvironment()
        defer { env.defaults.removePersistentDomain(forName: env.suite) }
        let box = LockedRequestBox()
        let runtime = makeRuntime(
            environment: makeEnvironment(.capability, requestTimeout: 12),
            cookieManager: env.cookieManager,
            httpBridge: { request, _, _ in
                box.append(request)
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/plain"]
                )!
                return (response, Data("ok".utf8))
            }
        )
        let source = try makeSource("http://tts.example.test")
        let params = LegadoRuntimeParams(
            key: nil,
            page: 1,
            baseURL: "http://tts.example.test",
            book: [:],
            chapter: [:],
            filters: [:],
            source: source
        )
        _ = try makeAnalyzer(runtime: runtime).evaluateLegadoJS(
            script: "java.ajax('http://tts.example.test/ping', {Authorization: 'Bearer script-token'});",
            result: nil,
            params: params
        )
        let request = try #require(box.values().first)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer script-token")
        #expect(request.timeoutInterval == 12)
    }

    // MARK: - 脚本运行时：明文源 Cookie 读写许可

    @Test func scriptCookieAccessToPlainHTTPSourceFollowsBuildFlavor() throws {
        let env = try makeCookieEnvironment()
        defer { env.defaults.removePersistentDomain(forName: env.suite) }
        let source = try makeSource("http://tts.example.test")
        let params = LegadoRuntimeParams(
            key: nil,
            page: 1,
            baseURL: "http://tts.example.test",
            book: [:],
            chapter: [:],
            filters: [:],
            source: source
        )

        func run(_ flavor: BuildFlavor) throws -> (written: String, read: String) {
            let runtime = makeRuntime(
                environment: makeEnvironment(flavor),
                cookieManager: env.cookieManager,
                httpBridge: { request, _, _ in
                    let response = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: [:]
                    )!
                    return (response, Data())
                }
            )
            let analyzer = makeAnalyzer(runtime: runtime)
            let written = try analyzer.evaluateLegadoJS(
                script: "String(cookie.setCookie('http://tts.example.test/', 'sid=abc'))",
                result: nil,
                params: params
            )
            let read = try analyzer.evaluateLegadoJS(
                script: "cookie.getCookie('http://tts.example.test/')",
                result: nil,
                params: params
            )
            return (String(describing: written), String(describing: read))
        }

        let publicResult = try run(.public)
        #expect(publicResult.written == "false")
        #expect(publicResult.read == "")

        let capabilityResult = try run(.capability)
        #expect(capabilityResult.written == "true")
        #expect(capabilityResult.read.contains("sid=abc"))
    }
}
