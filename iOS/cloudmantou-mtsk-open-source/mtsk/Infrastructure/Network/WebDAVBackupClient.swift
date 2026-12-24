//
//  WebDAVBackupClient.swift
//  mtsk
//
//  Created by Codex on 2026/5/10.
//

import Foundation
import Security

struct WebDAVBackupConfiguration: Equatable {
    let endpoint: String
    let username: String
    let password: String

    var isUsable: Bool {
        WebDAVBackupClient.resolveDirectory(from: endpoint) != nil
    }
}

struct WebDAVBackupUploadResult: Equatable {
    let finalURL: URL
    let statusCode: Int
}

struct WebDAVBackupRemoteFile: Identifiable, Hashable, Codable {
    let name: String
    let url: URL
    let size: Int64?
    let modifiedAt: Date?

    var id: String { url.absoluteString }

    var isLikelyBackup: Bool {
        let lowercasedName = name.lowercased()
        return lowercasedName.hasPrefix("backup")
            || lowercasedName.hasPrefix("mtsk-backup")
            || lowercasedName.hasSuffix(".mtskbackup")
            || lowercasedName.hasSuffix(".json")
    }
}

enum WebDAVBackupError: LocalizedError {
    case invalidEndpoint
    case insecureCredentialTransport
    case missingPassword
    case untrustedRemoteURL
    case invalidResponse
    case uploadFailed(Int, String)
    case listFailed(Int, String)
    case downloadFailed(Int, String)
    case deleteFailed(Int, String)
    case responseTooLarge(Int64)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "WebDAV 地址无效。"
        case .insecureCredentialTransport:
            return "WebDAV 用户名和密码只能通过 HTTPS 发送。"
        case .missingPassword:
            return "请填写 WebDAV 密码（坚果云需使用第三方应用密码）。"
        case .untrustedRemoteURL:
            return "WebDAV 返回了配置目录之外的地址，操作已取消。"
        case .invalidResponse:
            return "WebDAV 服务没有返回有效响应。"
        case .uploadFailed(let statusCode, let body):
            if body.isEmpty {
                return "WebDAV 上传失败，状态码 \(statusCode)。"
            }
            return "WebDAV 上传失败，状态码 \(statusCode)：\(body)"
        case .listFailed(let statusCode, let body):
            if body.isEmpty {
                return "WebDAV 列表读取失败，状态码 \(statusCode)。"
            }
            return "WebDAV 列表读取失败，状态码 \(statusCode)：\(body)"
        case .downloadFailed(let statusCode, let body):
            if body.isEmpty {
                return "WebDAV 下载失败，状态码 \(statusCode)。"
            }
            return "WebDAV 下载失败，状态码 \(statusCode)：\(body)"
        case .deleteFailed(let statusCode, let body):
            if body.isEmpty {
                return "WebDAV 删除失败，状态码 \(statusCode)。"
            }
            return "WebDAV 删除失败，状态码 \(statusCode)：\(body)"
        case .responseTooLarge(let limit):
            return "云端备份文件超过上限（\(limit / 1_048_576) MB），已取消下载。"
        }
    }
}

struct WebDAVBackupClient {
    struct ResolvedDirectory: Equatable {
        let url: URL
        let usedDefaultJianguoyunSubdirectory: Bool
    }

    static let defaultJianguoyunDirectoryName = "mtsk"
    private static let jianguoyunHosts: Set<String> = [
        "dav.jianguoyun.com",
        "dav.nutstore.net"
    ]
    private static let rfc3986AllowedCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=%"
    )

    var session: URLSession = .shared

    func upload(
        data: Data,
        suggestedFilename: String,
        configuration: WebDAVBackupConfiguration
    ) async throws -> WebDAVBackupUploadResult {
        guard let resolved = Self.resolveDirectory(from: configuration.endpoint),
              let policy = WebDAVURLTrustPolicy(endpoint: resolved.url) else {
            throw WebDAVBackupError.invalidEndpoint
        }

        let directory = resolved.url
        let endpoint = directory.appendingPathComponent(safeFilename(suggestedFilename), isDirectory: false)
        guard policy.allows(endpoint) else {
            throw WebDAVBackupError.invalidEndpoint
        }

        let credentials = try makeCredentials(for: configuration, policy: policy)

        let firstAttempt = try await performUpload(
            data: data,
            to: endpoint,
            policy: policy,
            credentials: credentials
        )
        if Self.isUploadSuccessStatus(firstAttempt.statusCode) {
            return try Self.validatedUploadResult(from: firstAttempt, fallbackURL: endpoint, policy: policy)
        }

        // Jianguoyun / Nutstore and standard WebDAV servers return 404 or 409 when
        // the target directory does not exist yet. Create missing collections via MKCOL
        // and retry PUT once.
        if firstAttempt.statusCode == 404 || firstAttempt.statusCode == 409 {
            let directoryReady = try await ensureDirectoryExists(
                directory,
                policy: policy,
                credentials: credentials
            )
            if directoryReady {
                let retryAttempt = try await performUpload(
                    data: data,
                    to: endpoint,
                    policy: policy,
                    credentials: credentials
                )
                if Self.isUploadSuccessStatus(retryAttempt.statusCode) {
                    return try Self.validatedUploadResult(from: retryAttempt, fallbackURL: endpoint, policy: policy)
                }
                throw WebDAVBackupError.uploadFailed(
                    retryAttempt.statusCode,
                    Self.conciseErrorBody(retryAttempt.body)
                )
            }
        }

        throw WebDAVBackupError.uploadFailed(
            firstAttempt.statusCode,
            Self.conciseErrorBody(firstAttempt.body)
        )
    }

    func listBackups(configuration: WebDAVBackupConfiguration) async throws -> [WebDAVBackupRemoteFile] {
        guard let resolved = Self.resolveDirectory(from: configuration.endpoint),
              let policy = WebDAVURLTrustPolicy(endpoint: resolved.url) else {
            throw WebDAVBackupError.invalidEndpoint
        }
        let endpoint = resolved.url

        var request = URLRequest(url: endpoint)
        request.httpMethod = "PROPFIND"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:">
          <d:prop>
            <d:displayname/>
            <d:getcontentlength/>
            <d:getlastmodified/>
            <d:resourcetype/>
          </d:prop>
        </d:propfind>
        """.utf8)
        let credentials = try makeCredentials(for: configuration, policy: policy)
        applyAuthorization(credentials?.authorizationHeader, policy: policy, to: &request)

        let redirectDelegate = WebDAVRedirectDelegate(policy: policy, credentials: credentials)
        let (data, response) = try await session.data(for: request, delegate: redirectDelegate)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw WebDAVBackupError.invalidResponse
        }
        guard let responseURL = httpResponse.url, policy.allows(responseURL) else {
            throw WebDAVBackupError.untrustedRemoteURL
        }
        if httpResponse.statusCode == 404 && resolved.usedDefaultJianguoyunSubdirectory {
            // Before the first upload, the auto-mapped Jianguoyun app folder (/dav/mtsk/)
            // does not exist yet. Treat 404 as an empty backup folder.
            return []
        }
        guard (200...299).contains(httpResponse.statusCode) || httpResponse.statusCode == 207 else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw WebDAVBackupError.listFailed(httpResponse.statusCode, Self.conciseErrorBody(body))
        }

        let parsedFiles: [WebDAVBackupRemoteFile] = WebDAVPropfindParser.parse(data: data, policy: policy)
        let backupFiles: [WebDAVBackupRemoteFile] = parsedFiles.filter { file in
            file.isLikelyBackup
        }
        let files = backupFiles.sorted(by: Self.sortRemoteFiles)
        return files
    }

    private static func sortRemoteFiles(
        _ lhs: WebDAVBackupRemoteFile,
        _ rhs: WebDAVBackupRemoteFile
    ) -> Bool {
        switch (lhs.modifiedAt, rhs.modifiedAt) {
        case let (left?, right?) where left != right:
            return left > right
        default:
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    func download(
        file: WebDAVBackupRemoteFile,
        configuration: WebDAVBackupConfiguration,
        maxBytes: Int64 = Int64(BackupConstants.maxDataBytes)
    ) async throws -> Data {
        guard let resolved = Self.resolveDirectory(from: configuration.endpoint),
              let policy = WebDAVURLTrustPolicy(endpoint: resolved.url) else {
            throw WebDAVBackupError.invalidEndpoint
        }
        guard policy.allows(file.url) else {
            throw WebDAVBackupError.untrustedRemoteURL
        }
        if let size = file.size, size > maxBytes {
            throw WebDAVBackupError.responseTooLarge(maxBytes)
        }

        var request = URLRequest(url: file.url)
        request.httpMethod = "GET"
        let credentials = try makeCredentials(for: configuration, policy: policy)
        applyAuthorization(credentials?.authorizationHeader, policy: policy, to: &request)

        let redirectDelegate = WebDAVRedirectDelegate(policy: policy, credentials: credentials)
        let (bytes, response) = try await session.bytes(for: request, delegate: redirectDelegate)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw WebDAVBackupError.invalidResponse
        }
        guard let responseURL = httpResponse.url, policy.allows(responseURL) else {
            throw WebDAVBackupError.untrustedRemoteURL
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            let body = try await Self.readBounded(bytes, limit: 4096, throwing: false)
            let bodyString = String(data: body, encoding: .utf8) ?? ""
            throw WebDAVBackupError.downloadFailed(httpResponse.statusCode, Self.conciseErrorBody(bodyString))
        }
        if httpResponse.expectedContentLength > maxBytes {
            throw WebDAVBackupError.responseTooLarge(maxBytes)
        }
        return try await Self.readBounded(bytes, limit: maxBytes, throwing: true)
    }

    /// Streams the body so an oversized or endless response is cut off instead of buffered whole.
    private static func readBounded(
        _ bytes: URLSession.AsyncBytes,
        limit: Int64,
        throwing: Bool
    ) async throws -> Data {
        var data = Data()
        for try await byte in bytes {
            if Int64(data.count) >= limit {
                if throwing { throw WebDAVBackupError.responseTooLarge(limit) }
                break
            }
            data.append(byte)
        }
        return data
    }

    func delete(file: WebDAVBackupRemoteFile, configuration: WebDAVBackupConfiguration) async throws {
        guard let resolved = Self.resolveDirectory(from: configuration.endpoint),
              let policy = WebDAVURLTrustPolicy(endpoint: resolved.url) else {
            throw WebDAVBackupError.invalidEndpoint
        }
        guard policy.allows(file.url) else {
            throw WebDAVBackupError.untrustedRemoteURL
        }

        var request = URLRequest(url: file.url)
        request.httpMethod = "DELETE"
        let credentials = try makeCredentials(for: configuration, policy: policy)
        applyAuthorization(credentials?.authorizationHeader, policy: policy, to: &request)

        let redirectDelegate = WebDAVRedirectDelegate(policy: policy, credentials: credentials)
        let (data, response) = try await session.data(for: request, delegate: redirectDelegate)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw WebDAVBackupError.invalidResponse
        }
        guard let responseURL = httpResponse.url, policy.allows(responseURL) else {
            throw WebDAVBackupError.untrustedRemoteURL
        }
        guard (200...299).contains(httpResponse.statusCode) || httpResponse.statusCode == 404 else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw WebDAVBackupError.deleteFailed(httpResponse.statusCode, Self.conciseErrorBody(body))
        }
    }

    private struct UploadAttempt {
        let statusCode: Int
        let body: String
        let finalURL: URL?
    }

    private func performUpload(
        data: Data,
        to endpoint: URL,
        policy: WebDAVURLTrustPolicy,
        credentials: WebDAVBasicCredentials?
    ) async throws -> UploadAttempt {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "PUT"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(String(data.count), forHTTPHeaderField: "Content-Length")
        applyAuthorization(credentials?.authorizationHeader, policy: policy, to: &request)

        let redirectDelegate = WebDAVRedirectDelegate(policy: policy, credentials: credentials)
        let (responseData, response) = try await session.upload(
            for: request,
            from: data,
            delegate: redirectDelegate
        )
        guard let httpResponse = response as? HTTPURLResponse else {
            throw WebDAVBackupError.invalidResponse
        }
        let body = String(data: responseData, encoding: .utf8) ?? ""
        return UploadAttempt(
            statusCode: httpResponse.statusCode,
            body: body,
            finalURL: httpResponse.url
        )
    }

    private static func isUploadSuccessStatus(_ statusCode: Int) -> Bool {
        (200...299).contains(statusCode)
    }

    private static func validatedUploadResult(
        from attempt: UploadAttempt,
        fallbackURL: URL,
        policy: WebDAVURLTrustPolicy
    ) throws -> WebDAVBackupUploadResult {
        let finalURL = attempt.finalURL ?? fallbackURL
        guard policy.allows(finalURL) else {
            throw WebDAVBackupError.untrustedRemoteURL
        }
        return WebDAVBackupUploadResult(finalURL: finalURL, statusCode: attempt.statusCode)
    }

    /// Creates missing parent and target directories via bottom-up MKCOL so we never
    /// issue MKCOL against system roots like `/` or Jianguoyun's `/dav/`.
    private func ensureDirectoryExists(
        _ directory: URL,
        policy: WebDAVURLTrustPolicy,
        credentials: WebDAVBasicCredentials?
    ) async throws -> Bool {
        guard let components = URLComponents(url: directory, resolvingAgainstBaseURL: true),
              let host = components.host?.lowercased(),
              let segments = WebDAVURLTrustPolicy.normalizedPathSegments(components.percentEncodedPath) else {
            return false
        }

        let minCreatableCount: Int
        if Self.isJianguoyunHost(host), segments.first?.lowercased() == "dav" {
            minCreatableCount = 2
        } else {
            minCreatableCount = 1
        }
        guard segments.count >= minCreatableCount else { return false }

        var pendingDepths: [Int] = []
        var currentDepth = segments.count

        while currentDepth >= minCreatableCount {
            guard let collectionURL = Self.collectionURL(
                for: segments.prefix(currentDepth),
                basedOn: components
            ) else {
                return false
            }

            let response = try await performMKCOL(
                at: collectionURL,
                rootPolicy: policy,
                credentials: credentials
            )
            if Self.isCollectionReadyStatus(response.statusCode) {
                break
            }
            if response.statusCode == 404 || response.statusCode == 409 {
                pendingDepths.append(currentDepth)
                currentDepth -= 1
                continue
            }
            if Self.shouldSurfaceMKCOLError(response.statusCode) {
                let concise = Self.conciseErrorBody(response.body)
                let detail = concise.isEmpty ? "创建目录失败（MKCOL）" : "创建目录失败（MKCOL）：\(concise)"
                throw WebDAVBackupError.uploadFailed(response.statusCode, detail)
            }
            return false
        }

        guard currentDepth >= minCreatableCount else { return false }

        for depth in pendingDepths.reversed() {
            guard let collectionURL = Self.collectionURL(
                for: segments.prefix(depth),
                basedOn: components
            ) else {
                return false
            }
            let response = try await performMKCOL(
                at: collectionURL,
                rootPolicy: policy,
                credentials: credentials
            )
            if Self.isCollectionReadyStatus(response.statusCode) {
                continue
            }
            if Self.shouldSurfaceMKCOLError(response.statusCode) {
                let concise = Self.conciseErrorBody(response.body)
                let detail = concise.isEmpty ? "创建目录失败（MKCOL）" : "创建目录失败（MKCOL）：\(concise)"
                throw WebDAVBackupError.uploadFailed(response.statusCode, detail)
            }
            return false
        }

        return true
    }

    private func performMKCOL(
        at collectionURL: URL,
        rootPolicy: WebDAVURLTrustPolicy,
        credentials: WebDAVBasicCredentials?
    ) async throws -> (statusCode: Int, body: String) {
        guard rootPolicy.allowsCollectionForCreation(collectionURL),
              let collectionPolicy = WebDAVURLTrustPolicy(endpoint: collectionURL) else {
            throw WebDAVBackupError.untrustedRemoteURL
        }

        var request = URLRequest(url: collectionURL)
        request.httpMethod = "MKCOL"
        applyAuthorization(credentials?.authorizationHeader, policy: collectionPolicy, to: &request)

        let redirectDelegate = WebDAVRedirectDelegate(policy: collectionPolicy, credentials: credentials)
        let (data, response) = try await session.data(for: request, delegate: redirectDelegate)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw WebDAVBackupError.invalidResponse
        }
        if let responseURL = httpResponse.url, !collectionPolicy.allows(responseURL) {
            throw WebDAVBackupError.untrustedRemoteURL
        }
        return (httpResponse.statusCode, String(data: data, encoding: .utf8) ?? "")
    }

    private static func isCollectionReadyStatus(_ statusCode: Int) -> Bool {
        // RFC 4918 §9.3.1: 201 Created means created; 405 Method Not Allowed means
        // the collection already exists at the request URI.
        (200...299).contains(statusCode) || statusCode == 405
    }

    private static func shouldSurfaceMKCOLError(_ statusCode: Int) -> Bool {
        statusCode == 401 || statusCode == 403 || statusCode == 429 || statusCode == 503
    }

    private static func collectionURL(
        for prefixSegments: ArraySlice<String>,
        basedOn baseComponents: URLComponents
    ) -> URL? {
        var components = baseComponents
        components.path = "/" + prefixSegments.joined(separator: "/") + "/"
        components.query = nil
        components.fragment = nil
        return components.url
    }

    private func safeFilename(_ filename: String) -> String {
        let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = trimmed.isEmpty ? "mtsk-backup.json" : trimmed
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        return fallback.components(separatedBy: invalid).joined(separator: "-")
    }

    static func resolveDirectory(from endpoint: String) -> ResolvedDirectory? {
        guard let parsed = parseURL(endpoint),
              var components = URLComponents(url: parsed, resolvingAgainstBaseURL: true),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(),
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.fragment == nil,
              let segments = WebDAVURLTrustPolicy.normalizedPathSegments(components.percentEncodedPath) else {
            return nil
        }

        var usedDefaultJianguoyunSubdirectory = false
        if isJianguoyunHost(host),
           segments.isEmpty || (segments.count == 1 && segments[0].lowercased() == "dav") {
            // Jianguoyun / Nutstore rejects PUT directly under `/dav/` with 404 ObjectNotFound.
            // Map the root server URL to an app-owned sync folder (`/dav/mtsk/`).
            components.percentEncodedPath = "/dav/\(defaultJianguoyunDirectoryName)/"
            usedDefaultJianguoyunSubdirectory = true
        } else if components.percentEncodedPath.isEmpty {
            components.percentEncodedPath = "/"
        } else if !components.percentEncodedPath.hasSuffix("/") {
            components.percentEncodedPath += "/"
        }

        guard let resolvedURL = components.url,
              WebDAVURLTrustPolicy(endpoint: resolvedURL) != nil else {
            return nil
        }
        return ResolvedDirectory(
            url: resolvedURL,
            usedDefaultJianguoyunSubdirectory: usedDefaultJianguoyunSubdirectory
        )
    }

    /// Returns a canonical directory URL string for credential scoping:
    /// lowercased scheme/host, default port stripped, normalized path segments with trailing `/`,
    /// and Jianguoyun root forms collapsed to `/dav/mtsk/`.
    static func canonicalDirectoryURLString(from endpoint: String) -> String? {
        guard let resolved = resolveDirectory(from: endpoint),
              var components = URLComponents(url: resolved.url, resolvingAgainstBaseURL: true),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              let segments = WebDAVURLTrustPolicy.normalizedPathSegments(components.percentEncodedPath) else {
            return nil
        }
        components.scheme = scheme
        components.host = host
        if (scheme == "https" && components.port == 443) || (scheme == "http" && components.port == 80) {
            components.port = nil
        }
        components.path = segments.isEmpty ? "/" : "/" + segments.joined(separator: "/") + "/"
        components.fragment = nil
        return components.url?.absoluteString
    }

    static func parseURL(_ raw: String, relativeTo base: URL? = nil) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed, relativeTo: base)?.absoluteURL {
            return url
        }
        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: rfc3986AllowedCharacters) else {
            return nil
        }
        return URL(string: encoded, relativeTo: base)?.absoluteURL
    }

    static func isJianguoyunHost(_ host: String) -> Bool {
        jianguoyunHosts.contains(host.lowercased())
    }

    static func conciseErrorBody(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasPrefix("<"),
           let parsed = WebDAVErrorXMLParser.parse(trimmed),
           !parsed.isEmpty {
            return parsed
        }
        if trimmed.count > 240 {
            return String(trimmed.prefix(240)) + "…"
        }
        return trimmed
    }

    private func makeCredentials(
        for configuration: WebDAVBackupConfiguration,
        policy: WebDAVURLTrustPolicy
    ) throws -> WebDAVBasicCredentials? {
        let user = configuration.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else { return nil }
        guard policy.allowsCredentialTransport else {
            throw WebDAVBackupError.insecureCredentialTransport
        }
        let host = policy.endpoint.host?.lowercased() ?? ""
        let password = Self.isJianguoyunHost(host)
            ? configuration.password.trimmingCharacters(in: .whitespacesAndNewlines)
            : configuration.password.trimmingCharacters(in: .newlines)
        guard !password.isEmpty else {
            throw WebDAVBackupError.missingPassword
        }
        let token = "\(user):\(password)"
        guard let encoded = token.data(using: .utf8)?.base64EncodedString() else { return nil }
        return WebDAVBasicCredentials(
            username: user,
            password: password,
            authorizationHeader: "Basic \(encoded)"
        )
    }

    private func applyAuthorization(
        _ authorization: String?,
        policy: WebDAVURLTrustPolicy,
        to request: inout URLRequest
    ) {
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        guard let authorization,
              let url = request.url,
              policy.allows(url) else {
            return
        }
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
    }
}

struct WebDAVURLTrustPolicy: Sendable {
    let endpoint: URL

    private let scheme: String
    private let host: String
    private let port: Int
    private let rootSegments: [String]

    var allowsCredentialTransport: Bool { scheme == "https" }

    init?(endpoint: URL) {
        guard let components = URLComponents(url: endpoint, resolvingAgainstBaseURL: true),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(),
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.fragment == nil,
              let port = Self.effectivePort(scheme: scheme, explicitPort: components.port),
              let rootSegments = Self.normalizedPathSegments(components.percentEncodedPath) else {
            return nil
        }

        self.endpoint = endpoint
        self.scheme = scheme
        self.host = host
        self.port = port
        self.rootSegments = rootSegments
    }

    func allows(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              components.scheme?.lowercased() == scheme,
              components.host?.lowercased() == host,
              Self.effectivePort(
                  scheme: components.scheme?.lowercased() ?? "",
                  explicitPort: components.port
              ) == port,
              components.user == nil,
              components.password == nil,
              components.fragment == nil,
              let candidateSegments = Self.normalizedPathSegments(components.percentEncodedPath),
              candidateSegments.count >= rootSegments.count else {
            return false
        }
        return Array(candidateSegments.prefix(rootSegments.count)) == rootSegments
    }

    func allowsBasicAuthentication(in space: URLProtectionSpace, requestURL: URL) -> Bool {
        allowsCredentialTransport &&
            !space.isProxy() &&
            space.authenticationMethod == NSURLAuthenticationMethodHTTPBasic &&
            space.protocol?.lowercased() == scheme &&
            space.host.lowercased() == host &&
            space.port == port &&
            allows(requestURL)
    }

    func allowsCollectionForCreation(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              components.scheme?.lowercased() == scheme,
              components.host?.lowercased() == host,
              Self.effectivePort(
                  scheme: components.scheme?.lowercased() ?? "",
                  explicitPort: components.port
              ) == port,
              components.user == nil,
              components.password == nil,
              components.fragment == nil,
              let candidateSegments = Self.normalizedPathSegments(components.percentEncodedPath),
              !candidateSegments.isEmpty,
              candidateSegments.count <= rootSegments.count else {
            return false
        }
        return Array(rootSegments.prefix(candidateSegments.count)) == candidateSegments
    }

    func resolve(href: String) -> URL? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let candidate: URL?
        if let absolute = WebDAVBackupClient.parseURL(trimmed), absolute.scheme != nil {
            candidate = absolute
        } else if trimmed.hasPrefix("//") {
            candidate = WebDAVBackupClient.parseURL("\(scheme):\(trimmed)")
        } else {
            candidate = WebDAVBackupClient.parseURL(trimmed, relativeTo: endpoint)
        }

        guard let candidate, allows(candidate) else { return nil }
        return candidate
    }

    func redirectRequest(_ request: URLRequest, authorization: String?) -> URLRequest? {
        guard let url = request.url, allows(url) else { return nil }
        var trustedRequest = request
        trustedRequest.setValue(nil, forHTTPHeaderField: "Authorization")
        if let authorization {
            trustedRequest.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        return trustedRequest
    }

    private static func effectivePort(scheme: String, explicitPort: Int?) -> Int? {
        if let explicitPort {
            return explicitPort
        }
        switch scheme {
        case "http": return 80
        case "https": return 443
        default: return nil
        }
    }

    static func normalizedPathSegments(_ percentEncodedPath: String) -> [String]? {
        var decodedPath = percentEncodedPath
        for _ in 0..<4 {
            guard let decoded = decodedPath.removingPercentEncoding else { return nil }
            if decoded == decodedPath { break }
            decodedPath = decoded
        }

        let serverCompatiblePath = decodedPath.replacingOccurrences(of: "\\", with: "/")
        var segments: [String] = []
        for rawSegment in serverCompatiblePath.split(separator: "/", omittingEmptySubsequences: true) {
            let segment = String(rawSegment)
            switch segment {
            case ".":
                continue
            case "..":
                guard !segments.isEmpty else { return nil }
                segments.removeLast()
            default:
                segments.append(segment)
            }
        }
        return segments
    }
}

private struct WebDAVBasicCredentials: Sendable {
    let username: String
    let password: String
    let authorizationHeader: String
}

private final class WebDAVRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let policy: WebDAVURLTrustPolicy
    private let credentials: WebDAVBasicCredentials?

    init(policy: WebDAVURLTrustPolicy, credentials: WebDAVBasicCredentials?) {
        self.policy = policy
        self.credentials = credentials
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(policy.redirectRequest(request, authorization: credentials?.authorizationHeader))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.previousFailureCount == 0,
              let credentials,
              let url = task.currentRequest?.url,
              policy.allowsBasicAuthentication(in: challenge.protectionSpace, requestURL: url) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let credential = URLCredential(
            user: credentials.username,
            password: credentials.password,
            persistence: .none
        )
        completionHandler(.useCredential, credential)
    }
}

private final class WebDAVPropfindParser: NSObject, XMLParserDelegate {
    private struct ResponseDraft {
        var href = ""
        var displayName = ""
        var size: Int64?
        var modifiedAt: Date?
        var isCollection = false
    }

    private var policy: WebDAVURLTrustPolicy
    private var drafts: [ResponseDraft] = []
    private var currentDraft: ResponseDraft?
    private var elementStack: [String] = []
    private var textBuffer = ""

    init(policy: WebDAVURLTrustPolicy) {
        self.policy = policy
    }

    static func parse(data: Data, policy: WebDAVURLTrustPolicy) -> [WebDAVBackupRemoteFile] {
        let delegate = WebDAVPropfindParser(policy: policy)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()

        var files: [WebDAVBackupRemoteFile] = []
        for draft in delegate.drafts {
            guard !draft.isCollection else { continue }

            var name = draft.displayName
            if name.isEmpty, let decodedHref = draft.href.removingPercentEncoding {
                if let lastSegment = decodedHref.split(separator: "/").last {
                    name = String(lastSegment)
                }
            }
            if name.isEmpty, let lastSegment = draft.href.split(separator: "/").last {
                name = String(lastSegment)
            }
            guard !name.isEmpty else { continue }
            guard let fileURL = delegate.policy.resolve(href: draft.href) else { continue }

            let file = WebDAVBackupRemoteFile(
                name: name,
                url: fileURL,
                size: draft.size,
                modifiedAt: draft.modifiedAt
            )
            files.append(file)
        }
        return files
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let normalized = normalize(elementName)
        elementStack.append(normalized)
        textBuffer = ""
        if normalized == "response" {
            currentDraft = ResponseDraft()
        } else if normalized == "collection" {
            currentDraft?.isCollection = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        textBuffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let normalized = normalize(elementName)
        let value = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if var draft = currentDraft {
            switch normalized {
            case "href":
                draft.href = value
            case "displayname":
                draft.displayName = value
            case "getcontentlength":
                draft.size = Int64(value)
            case "getlastmodified":
                draft.modifiedAt = Self.httpDateFormatter.date(from: value)
            default:
                break
            }
            currentDraft = draft
        }
        if normalized == "response", let draft = currentDraft {
            drafts.append(draft)
            currentDraft = nil
        }
        if !elementStack.isEmpty {
            elementStack.removeLast()
        }
        textBuffer = ""
    }

    private func normalize(_ elementName: String) -> String {
        elementName
            .split(separator: ":")
            .last
            .map { String($0).lowercased() }
            ?? elementName.lowercased()
    }

    private static let httpDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }()
}

private final class WebDAVErrorXMLParser: NSObject, XMLParserDelegate {
    private var exceptionText = ""
    private var messageText = ""
    private var textBuffer = ""

    static func parse(_ xml: String) -> String? {
        guard let data = xml.data(using: .utf8) else { return nil }
        let delegate = WebDAVErrorXMLParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { return nil }

        let exception = delegate.exceptionText.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = delegate.messageText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !exception.isEmpty && !message.isEmpty {
            return "\(exception): \(message)"
        }
        if !message.isEmpty {
            return message
        }
        if !exception.isEmpty {
            return exception
        }
        return nil
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        textBuffer = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        textBuffer += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let normalized = elementName
            .split(separator: ":")
            .last
            .map { String($0).lowercased() }
            ?? elementName.lowercased()
        let value = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty {
            switch normalized {
            case "exception":
                if exceptionText.isEmpty { exceptionText = value }
            case "message":
                if messageText.isEmpty { messageText = value }
            default:
                break
            }
        }
        textBuffer = ""
    }
}

struct WebDAVCredentialScope: Equatable, Hashable, Sendable {
    let canonicalDirectoryURL: String
    let username: String

    init?(endpoint: String, username: String) {
        guard let canonicalDirectory = WebDAVBackupClient.canonicalDirectoryURLString(from: endpoint) else {
            return nil
        }
        let normalizedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedUsername.isEmpty else {
            return nil
        }
        self.canonicalDirectoryURL = canonicalDirectory
        self.username = normalizedUsername
    }
}

protocol WebDAVSecretBackend: Sendable {
    func read(accountKey: String) -> String?
    @discardableResult
    func write(_ password: String, accountKey: String) -> Bool
    func delete(accountKey: String)
}

struct KeychainWebDAVSecretBackend: WebDAVSecretBackend {
    private static let service = "mtsk.webdav.password"

    func read(accountKey: String) -> String? {
        var query = baseQuery(account: accountKey)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let password = String(data: data, encoding: .utf8) else {
            return nil
        }
        return password
    }

    @discardableResult
    func write(_ password: String, accountKey: String) -> Bool {
        let query = baseQuery(account: accountKey)
        guard !password.isEmpty else {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }

        let value = [kSecValueData as String: Data(password.utf8)]
        let status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }

        var item = query
        item[kSecValueData as String] = value[kSecValueData as String]
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    func delete(accountKey: String) {
        SecItemDelete(baseQuery(account: accountKey) as CFDictionary)
    }

    /// 全量重置删除所有 WebDAV 密码，不影响购买权益使用的钥匙串服务。
    @discardableResult
    static func removeAll() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account
        ]
    }
}

struct WebDAVCredentialVault: Sendable {
    private static let keyComponentAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static let keychain = WebDAVCredentialVault(backend: KeychainWebDAVSecretBackend())

    let backend: WebDAVSecretBackend

    func password(
        for endpoint: String,
        username: String,
        allowLegacyFallback: Bool = true,
        migrateLegacyIfFound: Bool = true
    ) -> String {
        guard let scope = WebDAVCredentialScope(endpoint: endpoint, username: username) else {
            return ""
        }
        let scopedKey = Self.scopedAccountKey(for: scope)
        if let direct = backend.read(accountKey: scopedKey), !direct.isEmpty {
            return direct
        }
        guard allowLegacyFallback else {
            return ""
        }
        let legacyKeys = Self.legacyAccountKeys(
            for: endpoint,
            canonicalDirectoryURL: scope.canonicalDirectoryURL
        )
        for legacyKey in legacyKeys {
            if let legacyPassword = backend.read(accountKey: legacyKey), !legacyPassword.isEmpty {
                if migrateLegacyIfFound && backend.write(legacyPassword, accountKey: scopedKey) {
                    for keyToRemove in legacyKeys {
                        backend.delete(accountKey: keyToRemove)
                    }
                }
                return legacyPassword
            }
        }
        return ""
    }

    func save(password: String, for endpoint: String, username: String) {
        guard let scope = WebDAVCredentialScope(endpoint: endpoint, username: username) else {
            return
        }
        let scopedKey = Self.scopedAccountKey(for: scope)
        let saved: Bool
        if password.isEmpty {
            backend.delete(accountKey: scopedKey)
            saved = true
        } else {
            saved = backend.write(password, accountKey: scopedKey)
        }
        guard saved else { return }
        for legacyKey in Self.legacyAccountKeys(
            for: endpoint,
            canonicalDirectoryURL: scope.canonicalDirectoryURL
        ) {
            backend.delete(accountKey: legacyKey)
        }
    }

    static func scopedAccountKey(for scope: WebDAVCredentialScope) -> String {
        let encodedUser = percentEncodeKeyComponent(scope.username)
        let encodedDirectory = percentEncodeKeyComponent(scope.canonicalDirectoryURL)
        return "v2:u=\(encodedUser)&d=\(encodedDirectory)"
    }

    static func legacyAccountKeys(for endpoint: String, canonicalDirectoryURL: String) -> [String] {
        var keys: [String] = []
        func appendUnique(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !keys.contains(trimmed) else { return }
            keys.append(trimmed)
        }

        appendUnique(canonicalDirectoryURL)
        let trimmedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if let resolved = WebDAVBackupClient.resolveDirectory(from: trimmedEndpoint) {
            appendUnique(resolved.url.absoluteString)
            if let components = URLComponents(url: resolved.url, resolvingAgainstBaseURL: true),
               let scheme = components.scheme?.lowercased(),
               let host = components.host?.lowercased(),
               WebDAVBackupClient.isJianguoyunHost(host),
               let segments = WebDAVURLTrustPolicy.normalizedPathSegments(components.percentEncodedPath),
               segments.map({ $0.lowercased() }) == ["dav", WebDAVBackupClient.defaultJianguoyunDirectoryName.lowercased()] {
                let effectivePort = ((scheme == "https" && components.port == 443) || (scheme == "http" && components.port == 80))
                    ? nil
                    : components.port
                let portSuffix = effectivePort.map { ":\($0)" } ?? ""
                let origin = "\(scheme)://\(host)\(portSuffix)"
                appendUnique("\(origin)/dav/")
                appendUnique("\(origin)/dav")
                appendUnique("\(origin)/")
                appendUnique(origin)
                appendUnique("\(origin)/dav/\(WebDAVBackupClient.defaultJianguoyunDirectoryName)")
            }
        }
        appendUnique(trimmedEndpoint)
        if trimmedEndpoint.hasSuffix("/") {
            appendUnique(String(trimmedEndpoint.dropLast()))
        } else if !trimmedEndpoint.isEmpty {
            appendUnique(trimmedEndpoint + "/")
        }
        return keys
    }

    private static func percentEncodeKeyComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: keyComponentAllowed) ?? value
    }
}

enum WebDAVCredentialStore {
    static let legacyScopeKey = "webdav.legacyCredentialScope.v1"
    private static let legacyScopeLock = NSLock()

    /// Capture the existing account before a restore can replace its endpoint or username.
    /// An empty value also records a decision: the previous account could not be identified.
    static func rememberLegacyScope(in defaults: UserDefaults) {
        legacyScopeLock.withLock {
            guard defaults.object(forKey: legacyScopeKey) == nil else { return }
            let scope = WebDAVCredentialScope(
                endpoint: defaults.string(forKey: "webdav.endpoint") ?? "",
                username: defaults.string(forKey: "webdav.username") ?? ""
            )
            defaults.set(scope.map(WebDAVCredentialVault.scopedAccountKey(for:)) ?? "", forKey: legacyScopeKey)
        }
    }

    static func canMigrateLegacyPassword(for endpoint: String, username: String, defaults: UserDefaults = .standard) -> Bool {
        rememberLegacyScope(in: defaults)
        guard let requested = WebDAVCredentialScope(endpoint: endpoint, username: username) else { return false }
        return defaults.string(forKey: legacyScopeKey) == WebDAVCredentialVault.scopedAccountKey(for: requested)
    }

    static func password(
        for endpoint: String,
        username: String,
        allowLegacyFallback: Bool = true,
        migrateLegacyIfFound: Bool = true
    ) -> String {
        WebDAVCredentialVault.keychain.password(
            for: endpoint,
            username: username,
            allowLegacyFallback: allowLegacyFallback && canMigrateLegacyPassword(for: endpoint, username: username),
            migrateLegacyIfFound: migrateLegacyIfFound
        )
    }

    static func save(password: String, for endpoint: String, username: String) {
        WebDAVCredentialVault.keychain.save(
            password: password,
            for: endpoint,
            username: username
        )
    }
}

/// Manages the WebDAV form's in-memory password bound strictly to a canonical
/// `(server directory, username)` scope so switching servers, subdirectories,
/// or accounts never carries over or persists a prior credential.
struct WebDAVCredentialFormState: Equatable, Sendable {
    private(set) var password: String = ""
    private(set) var boundScope: WebDAVCredentialScope?
    private(set) var isConfirmedSaved: Bool = false

    mutating func loadInitial(
        endpoint: String,
        username: String,
        vault: WebDAVCredentialVault = .keychain,
        allowLegacyFallback: Bool = true
    ) {
        guard let targetScope = WebDAVCredentialScope(endpoint: endpoint, username: username) else {
            password = ""
            boundScope = nil
            isConfirmedSaved = false
            return
        }
        let saved = vault.password(
            for: endpoint,
            username: username,
            allowLegacyFallback: allowLegacyFallback,
            migrateLegacyIfFound: true
        )
        password = saved
        boundScope = targetScope
        isConfirmedSaved = !saved.isEmpty
    }

    @discardableResult
    mutating func handleEndpointChange(
        _ endpoint: String,
        username: String,
        vault: WebDAVCredentialVault = .keychain
    ) -> Bool {
        transitionScope(endpoint: endpoint, username: username, vault: vault)
    }

    @discardableResult
    mutating func handleUsernameChange(
        _ username: String,
        endpoint: String,
        vault: WebDAVCredentialVault = .keychain
    ) -> Bool {
        transitionScope(endpoint: endpoint, username: username, vault: vault)
    }

    mutating func updatePassword(
        _ newPassword: String,
        endpoint: String,
        username: String
    ) {
        let targetScope = WebDAVCredentialScope(endpoint: endpoint, username: username)
        if newPassword == password && boundScope == targetScope {
            return
        }
        password = newPassword
        boundScope = targetScope
        isConfirmedSaved = false
    }

    /// Toggling auto-sync must never persist an unconfirmed draft or mismatched password.
    mutating func handleAutoSyncToggle() {
        // Intentionally no-op for credential persistence.
    }

    func displayedPassword(endpoint: String, username: String) -> String {
        let targetScope = WebDAVCredentialScope(endpoint: endpoint, username: username)
        if let targetScope {
            return boundScope == targetScope ? password : ""
        }
        return boundScope == nil ? password : ""
    }

    func configuration(endpoint: String, username: String) -> WebDAVBackupConfiguration {
        let targetScope = WebDAVCredentialScope(endpoint: endpoint, username: username)
        let safePassword: String
        if let targetScope, boundScope == targetScope {
            safePassword = password
        } else {
            safePassword = ""
        }
        return WebDAVBackupConfiguration(
            endpoint: endpoint,
            username: username,
            password: safePassword
        )
    }

    mutating func commitConfirmedPassword(
        for configuration: WebDAVBackupConfiguration,
        vault: WebDAVCredentialVault = .keychain
    ) {
        guard !configuration.password.isEmpty,
              let confirmedScope = WebDAVCredentialScope(
                  endpoint: configuration.endpoint,
                  username: configuration.username
              ) else {
            return
        }
        vault.save(
            password: configuration.password,
            for: configuration.endpoint,
            username: configuration.username
        )
        if boundScope == confirmedScope && password == configuration.password {
            isConfirmedSaved = true
        }
    }

    private mutating func transitionScope(
        endpoint: String,
        username: String,
        vault: WebDAVCredentialVault
    ) -> Bool {
        let targetScope = WebDAVCredentialScope(endpoint: endpoint, username: username)
        if let targetScope, boundScope == targetScope {
            return false
        }
        guard let targetScope else {
            let changed = boundScope != nil || !password.isEmpty
            password = ""
            boundScope = nil
            isConfirmedSaved = false
            return changed
        }
        // Only reuse explicit account-scoped credentials when switching servers, subdirectories,
        // or usernames; never fall back to legacy unscoped endpoint entries during a switch.
        let saved = vault.password(
            for: endpoint,
            username: username,
            allowLegacyFallback: false,
            migrateLegacyIfFound: false
        )
        password = saved
        boundScope = targetScope
        isConfirmedSaved = !saved.isEmpty
        return true
    }
}

/// Manages an in-progress WebDAV server setup or edit form backed by `WebDAVCredentialFormState`,
/// clearing any in-memory password immediately whenever the endpoint directory or username changes.
struct WebDAVServerDraftState: Equatable, Sendable {
    private(set) var endpoint: String
    private(set) var username: String
    private(set) var credentialState: WebDAVCredentialFormState

    init(
        endpoint: String,
        username: String,
        vault: WebDAVCredentialVault = .keychain,
        allowLegacyFallback: Bool = false
    ) {
        self.endpoint = endpoint
        self.username = username
        var state = WebDAVCredentialFormState()
        state.loadInitial(
            endpoint: endpoint,
            username: username,
            vault: vault,
            allowLegacyFallback: allowLegacyFallback
        )
        self.credentialState = state
    }

    var trimmedEndpoint: String {
        endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedUsername: String {
        username.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isUsable: Bool {
        WebDAVBackupClient.resolveDirectory(from: trimmedEndpoint) != nil
    }

    var password: String {
        credentialState.displayedPassword(endpoint: trimmedEndpoint, username: trimmedUsername)
    }

    mutating func updateEndpoint(_ newEndpoint: String, vault: WebDAVCredentialVault = .keychain) {
        guard newEndpoint != endpoint else { return }
        endpoint = newEndpoint
        credentialState.handleEndpointChange(trimmedEndpoint, username: trimmedUsername, vault: vault)
    }

    mutating func updateUsername(_ newUsername: String, vault: WebDAVCredentialVault = .keychain) {
        guard newUsername != username else { return }
        username = newUsername
        credentialState.handleUsernameChange(trimmedUsername, endpoint: trimmedEndpoint, vault: vault)
    }

    mutating func updatePassword(_ newPassword: String) {
        credentialState.updatePassword(newPassword, endpoint: trimmedEndpoint, username: trimmedUsername)
    }

    func configuration() -> WebDAVBackupConfiguration {
        credentialState.configuration(endpoint: trimmedEndpoint, username: trimmedUsername)
    }
}

extension Notification.Name {
    static let webDAVConnectionTargetDidChange = Notification.Name("mtsk.webdav.connectionTargetDidChange")
}

/// 统一规范化 WebDAV 连接作用域（含匿名连接），并在切换服务器目录或账号时强制暂停自动上传、清理旧调度时间与通知远端状态失效。
enum WebDAVConnectionChangeGuard {
    struct ConnectionChangeResult: Equatable, Sendable {
        let targetChanged: Bool
        let didPauseAutoSync: Bool
        let didChangeSchedule: Bool
        let previousEndpoint: String
        let previousUsername: String
        let previousAutoSync: Bool?
        let previousLastAutoSyncAt: Double?
        let previousScopeKey: String
        let newScopeKey: String
    }

    static func normalizedScopeKey(endpoint: String, username: String) -> String {
        let canonicalDirectory = WebDAVBackupClient.canonicalDirectoryURLString(from: endpoint)
            ?? endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(canonicalDirectory)|\(normalizedUsername)"
    }

    static func didConnectionTargetChange(
        currentEndpoint: String,
        currentUsername: String,
        newEndpoint: String,
        newUsername: String
    ) -> Bool {
        normalizedScopeKey(endpoint: currentEndpoint, username: currentUsername)
            != normalizedScopeKey(endpoint: newEndpoint, username: newUsername)
    }

    static func evaluate(
        endpoint: String? = nil,
        username: String? = nil,
        in defaults: UserDefaults
    ) -> (currentEndpoint: String, currentUsername: String, resolvedEndpoint: String, resolvedUsername: String, targetChanged: Bool) {
        let currentEndpoint = defaults.string(forKey: "webdav.endpoint") ?? ""
        let currentUsername = defaults.string(forKey: "webdav.username") ?? ""
        let resolvedEndpoint = endpoint ?? currentEndpoint
        let resolvedUsername = username ?? currentUsername
        let targetChanged = didConnectionTargetChange(
            currentEndpoint: currentEndpoint,
            currentUsername: currentUsername,
            newEndpoint: resolvedEndpoint,
            newUsername: resolvedUsername
        )
        return (currentEndpoint, currentUsername, resolvedEndpoint, resolvedUsername, targetChanged)
    }

    /// 唯一写入顺序：
    /// 1. 保留旧凭据作用域；
    /// 2. 若目录或账号实质变化：先暂停自动上传、清理 `webdav.lastAutoSyncAt`，并阻止同包 `incomingAutoSync` 重新开启；
    /// 3. 再写入新连接字段（缺省 `nil` 保留现值）；
    /// 4. 实质变化时广播 `.webDAVConnectionTargetDidChange` 使远端列表/预览失效；
    /// 5. 按需刷新后台调度。
    @discardableResult
    static func applyConnectionChange(
        endpoint: String? = nil,
        username: String? = nil,
        intervalHours: Int? = nil,
        restoreStrategy: String? = nil,
        incomingAutoSync: Bool? = nil,
        writeFalseAutoSyncWhenUnset: Bool = false,
        in defaults: UserDefaults,
        postTargetChangeNotification: Bool = true,
        scheduleWhenStandard: Bool = true
    ) -> ConnectionChangeResult {
        let plan = evaluate(endpoint: endpoint, username: username, in: defaults)
        let previousAutoSync = defaults.object(forKey: "webdav.autoSync") as? Bool
        let previousLastAutoSyncAt = defaults.object(forKey: "webdav.lastAutoSyncAt") as? Double
        let previousScopeKey = normalizedScopeKey(endpoint: plan.currentEndpoint, username: plan.currentUsername)
        let newScopeKey = normalizedScopeKey(endpoint: plan.resolvedEndpoint, username: plan.resolvedUsername)
        let isTouchingAccount = endpoint != nil || username != nil

        if isTouchingAccount || plan.targetChanged {
            WebDAVCredentialStore.rememberLegacyScope(in: defaults)
        }

        var didPauseAutoSync = false
        var didChangeSchedule = false

        if plan.targetChanged {
            if previousAutoSync == true {
                defaults.set(false, forKey: "webdav.autoSync")
                didPauseAutoSync = true
                didChangeSchedule = true
            } else if writeFalseAutoSyncWhenUnset && previousAutoSync != false {
                defaults.set(false, forKey: "webdav.autoSync")
                didChangeSchedule = true
            }
            if previousLastAutoSyncAt != nil {
                defaults.removeObject(forKey: "webdav.lastAutoSyncAt")
            }
        }

        if let endpoint {
            defaults.set(endpoint, forKey: "webdav.endpoint")
        }
        if let username {
            defaults.set(username, forKey: "webdav.username")
        }
        if let intervalHours {
            let clamped = min(168, max(1, intervalHours))
            if defaults.object(forKey: "webdav.autoSyncIntervalHours") as? Int != clamped {
                didChangeSchedule = true
            }
            defaults.set(clamped, forKey: "webdav.autoSyncIntervalHours")
        }
        if let restoreStrategy, BackupRestoreMergeStrategy(rawValue: restoreStrategy) != nil {
            defaults.set(restoreStrategy, forKey: "webdav.restoreStrategy")
        }
        if !plan.targetChanged, let incomingAutoSync {
            if previousAutoSync != incomingAutoSync {
                didChangeSchedule = true
            }
            defaults.set(incomingAutoSync, forKey: "webdav.autoSync")
        }

        if plan.targetChanged && postTargetChangeNotification {
            NotificationCenter.default.post(
                name: .webDAVConnectionTargetDidChange,
                object: nil,
                userInfo: ["defaults": defaults, "scopeKey": newScopeKey]
            )
        }
        if scheduleWhenStandard && defaults === UserDefaults.standard && (plan.targetChanged || didChangeSchedule) {
            Task { @MainActor in
                WebDAVBackgroundSyncScheduler.shared.scheduleFromCurrentSettings()
            }
        }

        return ConnectionChangeResult(
            targetChanged: plan.targetChanged,
            didPauseAutoSync: didPauseAutoSync,
            didChangeSchedule: didChangeSchedule,
            previousEndpoint: plan.currentEndpoint,
            previousUsername: plan.currentUsername,
            previousAutoSync: previousAutoSync,
            previousLastAutoSyncAt: previousLastAutoSyncAt,
            previousScopeKey: previousScopeKey,
            newScopeKey: newScopeKey
        )
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
