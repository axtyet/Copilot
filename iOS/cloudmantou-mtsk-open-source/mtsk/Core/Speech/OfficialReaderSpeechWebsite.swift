import CryptoKit
import DeviceCheck
import Foundation

actor OfficialReaderSpeechWebsite {
    static let shared = OfficialReaderSpeechWebsite(configurationURL: nil)
    private static let keyIDDefaultsKey = "com.mtsk.speech.app-attest-key-id"
    private static let session = OfficialReaderSpeechGateway.makePrivateSession()

    private struct Envelope<Value: Decodable>: Decodable {
        let code: Int
        let data: Value?
    }

    private struct Challenge: Decodable {
        let challenge: String
    }

    private struct Proof: Encodable {
        let challenge: String
        let keyId: String
        let attestation: Data?
        let assertion: Data?
    }

    private enum VerificationError: Error {
        case unknownKey
    }

    private let configURL: URL?
    private let transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let attestationService = DCAppAttestService.shared
    private let defaults = UserDefaults.standard

    init(
        configurationURL: String?,
        transport: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
            try await OfficialReaderSpeechWebsite.session.data(for: $0)
        }
    ) {
        configURL = Self.parseConfigurationURL(configurationURL)
        self.transport = transport
    }

    static func isConfigured() -> Bool { false }

    static let unavailableInSelfBuiltMessage = String(
        localized: "官方听书服务已移除。请使用系统语音或已配置的自定义语音。"
    )

    private static func parseConfigurationURL(_ value: String?) -> URL? {
        guard let value,
              let components = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { return nil }
        return components.url
    }

    func fetchCatalog() async throws -> OfficialReaderSpeechConfig {
        guard let configURL else { throw OfficialReaderSpeechError.configurationUnavailable }
        let config = try await send(URLRequest(url: configURL), unavailable: .configurationUnavailable)
            as OfficialReaderSpeechConfig
        let mimoEndpoint = OfficialReaderSpeechConfig.completionsURL(OfficialReaderSpeechConfig.defaultBaseURL)
        guard config.isValid, config.rolesEndpoint == mimoEndpoint, config.ttsEndpoint == mimoEndpoint else {
            throw OfficialReaderSpeechError.invalidConfiguration
        }
        return config
    }

    func fetchAccess() async throws -> OfficialReaderSpeechAccess {
        guard let configURL, attestationService.isSupported else { throw OfficialReaderSpeechError.accessUnavailable }
        if let savedKey = defaults.string(forKey: Self.keyIDDefaultsKey) {
            do {
                return try await exchange(keyID: savedKey, register: false, configURL: configURL)
            } catch VerificationError.unknownKey {
                // The server no longer knows this installation key.
            } catch let error as DCError where error.code == .invalidKey {
                // App Attest keys are device-local and don't survive reinstall.
            }
            defaults.removeObject(forKey: Self.keyIDDefaultsKey)
        }
        return try await exchange(keyID: attestationService.generateKey(), register: true, configURL: configURL)
    }

    private func exchange(keyID: String, register: Bool, configURL: URL) async throws -> OfficialReaderSpeechAccess {
        let challengeURL = configURL.appendingPathComponent("challenge")
        let challenge = try await send(URLRequest(url: challengeURL), unavailable: .accessUnavailable) as Challenge
        let clientDataHash = Data(SHA256.hash(data: Data(challenge.challenge.utf8)))
        let proof: Proof
        if register {
            let attestation = try await attestationService.attestKey(keyID, clientDataHash: clientDataHash)
            defaults.set(keyID, forKey: Self.keyIDDefaultsKey)
            proof = Proof(challenge: challenge.challenge, keyId: keyID, attestation: attestation, assertion: nil)
        } else {
            let assertion = try await attestationService.generateAssertion(keyID, clientDataHash: clientDataHash)
            proof = Proof(challenge: challenge.challenge, keyId: keyID, attestation: nil, assertion: assertion)
        }

        var request = URLRequest(url: configURL, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(proof)
        let access = try await send(request, unavailable: .accessUnavailable) as OfficialReaderSpeechAccess
        guard access.baseURL == OfficialReaderSpeechConfig.defaultBaseURL else {
            throw OfficialReaderSpeechError.invalidConfiguration
        }
        return access
    }

    private func send<Value: Decodable>(_ request: URLRequest, unavailable: OfficialReaderSpeechError) async throws -> Value {
        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse, data.count <= 65_536 else {
            throw OfficialReaderSpeechError.invalidResponse
        }
        if http.statusCode == 429 { throw OfficialReaderSpeechError.response(429) }
        let envelope = try? JSONDecoder().decode(Envelope<Value>.self, from: data)
        if http.statusCode == 401, envelope?.code == 40119 {
            throw VerificationError.unknownKey
        }
        guard (200..<300).contains(http.statusCode), envelope?.code == 0, let value = envelope?.data else {
            throw unavailable
        }
        return value
    }
}
