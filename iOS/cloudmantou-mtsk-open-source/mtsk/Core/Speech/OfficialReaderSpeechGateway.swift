import Foundation
import os

struct OfficialReaderSpeechCatalog: Codable, Equatable, Sendable {
    struct Models: Codable, Equatable, Sendable {
        let speakerRecognition: [String]
        let speechSynthesis: String
    }
    struct Voice: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let language: String
        let gender: String?
        let castingHint: String?

        var castingAttributes: [String: String] {
            var result = ["id": id, "language": language, "gender": gender ?? "unknown"]
            if let castingHint { result["castingHint"] = castingHint }
            return result
        }
    }
    let version: Int
    let displayName: String
    let officialServiceEnabled: Bool
    let models: Models
    let defaultVoice: String
    let voices: [Voice]
}

struct OfficialReaderSpeechConfig: Codable, Equatable, Sendable {
    static let roleModel = "mimo-v2.6-flash"
    static let synthesisModel = "mimo-v2.5-tts"
    static let defaultBaseURL = "https://api.xiaomimimo.com/v1"
    let rolesEndpoint: URL
    let ttsEndpoint: URL
    let catalog: OfficialReaderSpeechCatalog
    let rolesModel: String
    let ttsModel: String

    init(rolesEndpoint rawRolesEndpoint: String, ttsEndpoint rawTTSEndpoint: String,
         catalog: OfficialReaderSpeechCatalog, rolesModel: String, ttsModel: String) throws {
        guard let rolesEndpoint = Self.completionsURL(rawRolesEndpoint),
              let ttsEndpoint = Self.completionsURL(rawTTSEndpoint),
              Self.isValidConfiguration(
                rolesModel: rolesModel,
                ttsModel: ttsModel,
                rolesEndpoint: rolesEndpoint,
                ttsEndpoint: ttsEndpoint,
                catalog: catalog
              )
        else { throw OfficialReaderSpeechError.invalidConfiguration }
        self.rolesEndpoint = rolesEndpoint
        self.ttsEndpoint = ttsEndpoint
        self.catalog = catalog
        self.rolesModel = rolesModel
        self.ttsModel = ttsModel
    }

    var isValid: Bool {
        Self.isValidConfiguration(
            rolesModel: rolesModel,
            ttsModel: ttsModel,
            rolesEndpoint: rolesEndpoint,
            ttsEndpoint: ttsEndpoint,
            catalog: catalog
        )
    }

    private static func isValidConfiguration(
        rolesModel: String,
        ttsModel: String,
        rolesEndpoint: URL,
        ttsEndpoint: URL,
        catalog: OfficialReaderSpeechCatalog
    ) -> Bool {
        guard catalog.version == 1, !catalog.displayName.isEmpty,
              (1...32).contains(catalog.models.speakerRecognition.count),
              rolesModel == Self.roleModel, ttsModel == Self.synthesisModel,
              catalog.models.speakerRecognition.contains(rolesModel),
              !catalog.officialServiceEnabled || catalog.models.speakerRecognition == [Self.roleModel],
              Self.completionsURL(rolesEndpoint.absoluteString) == rolesEndpoint,
              Self.completionsURL(ttsEndpoint.absoluteString) == ttsEndpoint,
              catalog.models.speechSynthesis == ttsModel, !ttsModel.isEmpty,
              (1...128).contains(catalog.voices.count),
              catalog.voices.allSatisfy({ !$0.id.isEmpty && $0.id.utf8.count <= 128 && !$0.language.isEmpty }),
              Set(catalog.voices.map(\.id)).count == catalog.voices.count,
              catalog.voices.contains(where: { $0.id == catalog.defaultVoice })
        else { return false }
        return true
    }

    // The public catalog and the credential must independently agree on the full destination.
    static func completionsURL(_ raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw), url.scheme == "https", let host = url.host,
              !host.isEmpty, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              !url.pathComponents.contains(".."), !raw.contains("%"), !raw.contains("\\") else { return nil }
        if url.path.hasSuffix("/chat/completions") { return url }
        let base = url.path.isEmpty || url.path == "/" ? url.appendingPathComponent("v1") : url
        return base.appendingPathComponent("chat").appendingPathComponent("completions")
    }

    func voiceID(for saved: String?) throws -> String {
        guard let saved, !saved.isEmpty else { return catalog.defaultVoice }
        if catalog.voices.contains(where: { $0.id == saved }) { return saved }
        let migrated = MiMoTTSProvider.apiVoiceName(for: saved)
        guard catalog.voices.contains(where: { $0.id == migrated }) else { throw OfficialReaderSpeechError.voiceUnavailable }
        return migrated
    }

    func synthesisProfile(_ profile: TTSProviderProfile) throws -> TTSProviderProfile {
        var resolved = profile
        resolved.model = ttsModel
        resolved.voice = try voiceID(for: profile.voice)
        return resolved
    }

    static func fetch() async throws -> Self {
        try await OfficialReaderSpeechWebsite.shared.fetchCatalog()
    }
}

struct OfficialReaderSpeechAccess: Codable, Equatable, Sendable {
    let baseURL: String
    let apiKey: String

    static func fetch() async throws -> Self {
        try await OfficialReaderSpeechWebsite.shared.fetchAccess()
    }
}

enum OfficialReaderSpeechError: LocalizedError, Equatable {
    case configurationUnavailable, invalidConfiguration, unavailable, voiceUnavailable, accessUnavailable, invalidResponse, response(Int)
    var errorDescription: String? {
        switch self {
        case .configurationUnavailable, .accessUnavailable: String(localized: "暂时无法读取官方模型。")
        case .invalidConfiguration: String(localized: "官方模型目录无效，请稍后重试。")
        case .unavailable: String(localized: "官方听书服务尚未开放。")
        case .voiceUnavailable: String(localized: "已选声音暂不可用，请重新选择。")
        case .invalidResponse: String(localized: "官方模型返回的内容无效。")
        case .response(429): String(localized: "官方听书额度暂已用尽，请稍后重试。")
        case .response(let status): String(localized: "官方听书服务暂不可用（\(status)）。")
        }
    }
}

actor OfficialReaderSpeechGateway {
    enum Operation: String { case roles, tts }
    static let persistedConfigKey = "com.mtsk.speech.official_config.website.v1"
    static let shared = OfficialReaderSpeechGateway()

    private let loadConfig: @Sendable () async throws -> OfficialReaderSpeechConfig
    private let loadAccess: @Sendable () async throws -> OfficialReaderSpeechAccess
    private let send: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let credentialStore: (any SecureCredentialStoring)?
    private let configDefaults: UserDefaults?

    private var cachedConfig: OfficialReaderSpeechConfig?
    private var persistedConfigLoaded = false
    private var cachedAccess: OfficialReaderSpeechAccess?
    private var persistedAccessLoaded = false
    private var loading: Task<OfficialReaderSpeechConfig, Error>?
    private var accessInFlight: Task<OfficialReaderSpeechAccess, Error>?
    private var authRefreshInFlight: (
        failedKey: String?,
        task: Task<(config: OfficialReaderSpeechConfig, access: OfficialReaderSpeechAccess), Error>
    )?
    private let logger = Logger(subsystem: "com.mtsk.readaloud", category: "official-gateway")

    init(
        loadConfig: @escaping @Sendable () async throws -> OfficialReaderSpeechConfig = { try await OfficialReaderSpeechConfig.fetch() },
        loadAccess: @escaping @Sendable () async throws -> OfficialReaderSpeechAccess = { try await OfficialReaderSpeechAccess.fetch() },
        send: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
            try await OfficialReaderSpeechGateway.transport.data(for: request)
        },
        credentialStore: (any SecureCredentialStoring)? = nil,
        configDefaults: UserDefaults? = nil
    ) {
        self.loadConfig = loadConfig
        self.loadAccess = loadAccess
        self.send = send
        self.credentialStore = credentialStore
        self.configDefaults = configDefaults
    }
    private static let transport = makePrivateSession()

    func configuration(refresh: Bool = false) async throws -> OfficialReaderSpeechConfig {
        if !refresh {
            if let cachedConfig { return cachedConfig }
            if !persistedConfigLoaded {
                persistedConfigLoaded = true
                if let data = configDefaults?.data(forKey: Self.persistedConfigKey),
                   let persisted = try? JSONDecoder().decode(OfficialReaderSpeechConfig.self, from: data),
                   persisted.isValid {
                    cachedConfig = persisted
                    return persisted
                }
            }
        }
        if let loading { return try await loading.value }
        let task = Task { try await loadConfig() }
        loading = task
        defer { loading = nil }
        let config = try await task.value
        cachedConfig = config
        persistedConfigLoaded = true
        if let encoded = try? JSONEncoder().encode(config) {
            configDefaults?.set(encoded, forKey: Self.persistedConfigKey)
        }
        return config
    }

    func perform(_ operation: Operation, config: OfficialReaderSpeechConfig, data: Data) async throws -> Data {
        guard config.catalog.officialServiceEnabled else { throw OfficialReaderSpeechError.unavailable }
        var activeConfig = config
        var endpoint = operation == .roles ? activeConfig.rolesEndpoint : activeConfig.ttsEndpoint

        var (access, fromCache) = try await currentAccess(forceRefresh: false)
        var resolvedKey = Self.validatedKey(from: access, matching: endpoint)
        if resolvedKey == nil {
            guard fromCache else {
                throw OfficialReaderSpeechError.invalidConfiguration
            }
            logger.info("Cached official access endpoint mismatch; refreshing from the website")
            let refreshed = try await refreshCredentials(afterFailedKey: nil, fallbackConfig: activeConfig)
            activeConfig = refreshed.config
            guard activeConfig.catalog.officialServiceEnabled else { throw OfficialReaderSpeechError.unavailable }
            endpoint = operation == .roles ? activeConfig.rolesEndpoint : activeConfig.ttsEndpoint
            access = refreshed.access
            guard let checked = Self.validatedKey(from: access, matching: endpoint) else {
                throw OfficialReaderSpeechError.invalidConfiguration
            }
            resolvedKey = checked
        }

        guard let key = resolvedKey else {
            throw OfficialReaderSpeechError.invalidConfiguration
        }
        if !fromCache {
            persistAccess(access)
        }

        let (body, status) = try await sendRequest(endpoint: endpoint, key: key, data: data)
        if status == 401 || status == 403 {
            logger.warning("Official provider rejected cached key with HTTP \(status, privacy: .public); refreshing from the website")
            let refreshed = try await refreshCredentials(afterFailedKey: key, fallbackConfig: activeConfig)
            let refreshedConfig = refreshed.config
            guard refreshedConfig.catalog.officialServiceEnabled else { throw OfficialReaderSpeechError.unavailable }
            let refreshedEndpoint = operation == .roles ? refreshedConfig.rolesEndpoint : refreshedConfig.ttsEndpoint
            guard let refreshedKey = Self.validatedKey(from: refreshed.access, matching: refreshedEndpoint) else {
                throw OfficialReaderSpeechError.invalidConfiguration
            }
            guard refreshedKey != key || refreshedEndpoint != endpoint else {
                throw OfficialReaderSpeechError.response(status)
            }
            persistAccess(refreshed.access)
            let (retryBody, retryStatus) = try await sendRequest(endpoint: refreshedEndpoint, key: refreshedKey, data: data)
            guard (200..<300).contains(retryStatus) else { throw OfficialReaderSpeechError.response(retryStatus) }
            guard retryBody.count <= (operation == .roles ? 1_000_000 : 24 * 1024 * 1024) else {
                throw OfficialReaderSpeechError.invalidResponse
            }
            try Task.checkCancellation()
            return retryBody
        }

        guard (200..<300).contains(status) else { throw OfficialReaderSpeechError.response(status) }
        guard body.count <= (operation == .roles ? 1_000_000 : 24 * 1024 * 1024) else {
            throw OfficialReaderSpeechError.invalidResponse
        }
        try Task.checkCancellation()
        return body
    }

    private func sendRequest(endpoint: URL, key: String, data: Data) async throws -> (Data, Int) {
        try Task.checkCancellation()
        var request = URLRequest(url: endpoint, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "api-key")
        request.httpBody = data
        let (body, response) = try await send(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (body, status)
    }

    private func currentAccess(forceRefresh: Bool) async throws -> (access: OfficialReaderSpeechAccess, fromCache: Bool) {
        if !forceRefresh {
            if let cachedAccess {
                return (cachedAccess, true)
            }
            if !persistedAccessLoaded {
                persistedAccessLoaded = true
                if let data = credentialStore?.data(for: SensitiveCredentialAccount.officialSpeechWebsiteAccess.rawValue),
                   let persisted = try? JSONDecoder().decode(OfficialReaderSpeechAccess.self, from: data),
                   Self.isSyntacticallyValidAccess(persisted) {
                    cachedAccess = persisted
                    return (persisted, true)
                }
            }
        }
        let fresh = try await fetchAccessSingleFlight()
        return (fresh, false)
    }

    private func fetchAccessSingleFlight() async throws -> OfficialReaderSpeechAccess {
        if let accessInFlight { return try await accessInFlight.value }
        let task = Task { try await loadAccess() }
        accessInFlight = task
        defer { accessInFlight = nil }
        let fresh = try await task.value
        if Self.isSyntacticallyValidAccess(fresh) {
            cachedAccess = fresh
            persistedAccessLoaded = true
        }
        return fresh
    }

    private func refreshCredentials(
        afterFailedKey failedKey: String?,
        fallbackConfig: OfficialReaderSpeechConfig
    ) async throws -> (config: OfficialReaderSpeechConfig, access: OfficialReaderSpeechAccess) {
        if let failedKey,
           let cachedAccess,
           Self.isSyntacticallyValidAccess(cachedAccess),
           Self.trimmedKey(cachedAccess.apiKey) != failedKey {
            return (cachedConfig ?? fallbackConfig, cachedAccess)
        }
        if let existing = authRefreshInFlight, existing.failedKey == failedKey {
            return try await existing.task.value
        }
        let task = Task<(config: OfficialReaderSpeechConfig, access: OfficialReaderSpeechAccess), Error> {
            async let refreshedConfig: OfficialReaderSpeechConfig? = try? await self.configuration(refresh: true)
            let refreshedAccess = try await self.fetchAccessSingleFlight()
            let resolvedConfig = (await refreshedConfig) ?? fallbackConfig
            return (resolvedConfig, refreshedAccess)
        }
        authRefreshInFlight = (failedKey, task)
        defer {
            if authRefreshInFlight?.failedKey == failedKey {
                authRefreshInFlight = nil
            }
        }
        return try await task.value
    }

    private func persistAccess(_ access: OfficialReaderSpeechAccess) {
        guard Self.isSyntacticallyValidAccess(access) else { return }
        cachedAccess = access
        persistedAccessLoaded = true
        if let encoded = try? JSONEncoder().encode(access) {
            credentialStore?.save(
                encoded,
                for: SensitiveCredentialAccount.officialSpeechWebsiteAccess.rawValue,
                accessibility: .afterFirstUnlockThisDeviceOnly
            )
        }
    }

    private static func trimmedKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isSyntacticallyValidAccess(_ access: OfficialReaderSpeechAccess) -> Bool {
        let key = trimmedKey(access.apiKey)
        return OfficialReaderSpeechConfig.completionsURL(access.baseURL) != nil
            && !key.isEmpty
            && key.utf8.count <= 2048
            && !key.contains(where: { $0.isWhitespace || $0.isNewline })
    }

    private static func validatedKey(from access: OfficialReaderSpeechAccess, matching endpoint: URL) -> String? {
        let key = trimmedKey(access.apiKey)
        guard OfficialReaderSpeechConfig.completionsURL(access.baseURL) == endpoint,
              !key.isEmpty,
              key.utf8.count <= 2048,
              !key.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            return nil
        }
        return key
    }

    static func makePrivateSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: OfficialSpeechRedirectPolicy(), delegateQueue: nil)
    }
}

private final class OfficialSpeechRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
