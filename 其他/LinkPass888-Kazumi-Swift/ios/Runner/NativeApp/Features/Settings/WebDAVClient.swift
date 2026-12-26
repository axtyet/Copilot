import Foundation

struct WebDAVClient: Sendable {
    static let directoryName = "kazumiSync"
    static let backupFileName = "kazumi_backup.json"

    struct Payload: Codable, Sendable {
        var version: Int = 1
        var exportedAt: Date = Date()
        var entries: [LibraryEntry]
        var history: [WatchRecord]
        var danmakuRules: String = ""

        var legacyCollectMergedAt: Date?

        var removedEntries: [RemovedEntry] = []

        init(
            entries: [LibraryEntry],
            history: [WatchRecord],
            danmakuRules: String = "",
            legacyCollectMergedAt: Date? = nil,
            removedEntries: [RemovedEntry] = []
        ) {
            self.entries = entries
            self.history = history
            self.danmakuRules = danmakuRules
            self.legacyCollectMergedAt = legacyCollectMergedAt
            self.removedEntries = removedEntries
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
            exportedAt = try container.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date()
            entries = try container.decodeIfPresent([LibraryEntry].self, forKey: .entries) ?? []
            history = try container.decodeIfPresent([WatchRecord].self, forKey: .history) ?? []
            danmakuRules = try container.decodeIfPresent(String.self, forKey: .danmakuRules) ?? ""
            legacyCollectMergedAt = try container.decodeIfPresent(Date.self, forKey: .legacyCollectMergedAt)
            removedEntries = try container.decodeIfPresent([RemovedEntry].self, forKey: .removedEntries) ?? []
        }

        func matches(_ other: Payload) -> Bool {
            switch (legacyCollectMergedAt, other.legacyCollectMergedAt) {
            case (nil, nil):
                break
            case let (mine?, theirs?):
                guard abs(mine.timeIntervalSince(theirs)) < 1 else { return false }
            default:
                return false
            }
            guard danmakuRules == other.danmakuRules else { return false }
            guard entries.count == other.entries.count,
                  history.count == other.history.count else { return false }
            guard entries.map(\.id).sorted() == other.entries.map(\.id).sorted() else { return false }
            guard removedEntries.map(\.id).sorted() == other.removedEntries.map(\.id).sorted(),
                  Self.sameInstants(removedEntries.map(\.removedAt), other.removedEntries.map(\.removedAt))
            else { return false }
            guard history.map(\.id).sorted() == other.history.map(\.id).sorted() else { return false }
            guard Self.sameInstants(entries.map(\.updatedAt), other.entries.map(\.updatedAt)) else { return false }
            return Self.sameInstants(history.map(\.updatedAt), other.history.map(\.updatedAt))
        }

        private static func sameInstants(_ lhs: [Date], _ rhs: [Date]) -> Bool {
            guard lhs.count == rhs.count else { return false }
            return zip(lhs, rhs).allSatisfy { pair in abs(pair.0.timeIntervalSince(pair.1)) < 1 }
        }
    }

    enum WebDAVError: Error, LocalizedError, Sendable {
        case notConfigured
        case invalidURL(String)
        case unauthorized
        case notFound
        case emptyBackup
        case badStatus(Int)
        case decoding(String)
        case notReadableBack

        var errorDescription: String? {
            switch self {
            case .notConfigured: String(localized: "请先填写 WebDAV 服务器地址")
            case .invalidURL(let url): String(localized: "WebDAV 地址无效：\(url)")
            case .unauthorized: String(localized: "认证失败，请检查用户名与密码")
            case .notFound: String(localized: "服务器上还没有备份，先点「立即备份」上传一份")
            case .emptyBackup: String(localized: "云盘上的备份文件是空的（0 字节），里面没有数据可恢复。")
            case .badStatus(let status): String(localized: "服务器出错了（\(status)），请稍后再试。")
            case .decoding(let message): message
            case .notReadableBack:
                String(localized: "文件已经写上去了，但读回来核对不上，这次不算备份成功。")
            }
        }

        var logDescription: String {
            switch self {
            case .badStatus(let status): String(localized: "服务器返回 HTTP \(status)")
            case .emptyBackup: String(localized: "云盘上的备份文件是 0 字节")
            case .decoding(let message): message
            default: errorDescription ?? ""
            }
        }
    }

    private final class HTTPDateParser: @unchecked Sendable {
        static let shared = HTTPDateParser()

        private let lock = NSLock()
        private let primary: DateFormatter
        private let fallback: DateFormatter

        private init() {
            let locale = Locale(identifier: "en_US_POSIX")
            let gmt = TimeZone(secondsFromGMT: 0)

            let primary = DateFormatter()
            primary.locale = locale
            primary.timeZone = gmt
            primary.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            self.primary = primary

            let fallback = DateFormatter()
            fallback.locale = locale
            fallback.timeZone = gmt
            fallback.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
            self.fallback = fallback
        }

        func parse(_ text: String) -> Date? {
            lock.lock()
            defer { lock.unlock() }
            if let date = primary.date(from: text) { return date }
            return fallback.date(from: text)
        }
    }

    private let baseURLString: String
    private let user: String
    private let password: String

    @MainActor
    init(settings: SettingsStore) {
        self.baseURLString = settings.webDAVURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.user = settings.webDAVUser.trimmingCharacters(in: .whitespacesAndNewlines)
        self.password = settings.webDAVPassword
    }

    init(url: String, user: String, password: String) {
        self.baseURLString = url.trimmingCharacters(in: .whitespacesAndNewlines)
        self.user = user.trimmingCharacters(in: .whitespacesAndNewlines)
        self.password = password
    }

    func upload(_ payload: Payload) async throws {
        let folder = try folderURL()
        try await ensureDirectory(folder)
        let target = folder.appending(path: Self.backupFileName)
        var request = try authorizedRequest(url: target, method: "PUT")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        let body = try Self.encoder().encode(payload)
        request.httpBody = body
        let (_, response) = try await KazumiNetworkPolicy.requestSession.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        KazumiLogBuffer.shared.append(
            String(localized: "WebDAV PUT \(Self.backupFileName) 发出 \(body.count) 字节，HTTP \(status)"),
            category: .network
        )
        try Self.validate(response)
    }

    func download() async throws -> Payload {
        let target = try folderURL().appending(path: Self.backupFileName)
        var request = try authorizedRequest(url: target, method: "GET")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await KazumiNetworkPolicy.requestSession.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        KazumiLogBuffer.shared.append(
            String(localized: "WebDAV GET \(Self.backupFileName) 收到 \(data.count) 字节，HTTP \(status)"),
            category: .network
        )
        try Self.validate(response)
        guard !data.isEmpty else { throw WebDAVError.emptyBackup }
        guard Self.looksLikeJSON(data) else {
            throw WebDAVError.decoding(String(localized: "云盘上的那个文件不是备份文件（开头不是 JSON），可能是登录页或错误页。"))
        }
        do {
            return try Self.decoder().decode(Payload.self, from: data)
        } catch let decoding as DecodingError {
            switch decoding {
            case .dataCorrupted:
                throw WebDAVError.decoding(String(localized: "云盘上的备份文件不是有效的备份（可能不是本应用写的，或者文件已损坏）。"))
            case .keyNotFound, .typeMismatch, .valueNotFound:
                throw WebDAVError.decoding(String(localized: "备份文件格式跟当前版本对不上（缺少或多余的字段）。"))
            default:
                throw WebDAVError.decoding(String(localized: "备份文件读取失败，格式不对。"))
            }
        } catch {
            throw WebDAVError.decoding(String(localized: "备份文件读取失败，格式不对。"))
        }
    }

    func rawDownload(path: String) async throws -> Data? {
        let base = try folderURL()
        var target = base
        for part in path.split(separator: "/") {
            target.append(path: String(part))
        }
        let request = try authorizedRequest(url: target, method: "GET")
        let (data, response) = try await KazumiNetworkPolicy.requestSession.session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 404 { return nil }
        try Self.validate(response)
        return data
    }

    func uploadRaw(path: String, data: Data, contentType: String = "application/json") async throws {
        let base = try folderURL()
        try await ensureDirectory(base)
        var target = base
        let parts = path.split(separator: "/")
        for part in parts.dropLast() {
            target.append(path: String(part), directoryHint: .isDirectory)
            try await ensureDirectory(target)
        }
        if let last = parts.last { target.append(path: String(last)) }
        var request = try authorizedRequest(url: target, method: "PUT")
        request.setValue(contentType, forHTTPHeaderField: "content-type")
        request.httpBody = data
        let (_, response) = try await KazumiNetworkPolicy.requestSession.session.data(for: request)
        try Self.validate(response)
    }

    func listFolder(path: String) async throws -> [String] {
        let base = try folderURL()
        var target = base
        for part in path.split(separator: "/") {
            target.append(path: String(part), directoryHint: .isDirectory)
        }
        var request = try authorizedRequest(url: target, method: "PROPFIND")
        request.setValue("1", forHTTPHeaderField: "depth")
        request.setValue("application/xml", forHTTPHeaderField: "content-type")
        let (data, response) = try await KazumiNetworkPolicy.requestSession.session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 404 { return [] }
        try Self.validate(response)
        return Self.hrefs(in: data).filter { !$0.hasSuffix("/") }
    }

    func modifiedFiles(path: String) async throws -> [(name: String, modified: Date)] {
        let base = try folderURL()
        var target = base
        for part in path.split(separator: "/") {
            target.append(path: String(part), directoryHint: .isDirectory)
        }
        var request = try authorizedRequest(url: target, method: "PROPFIND")
        request.setValue("1", forHTTPHeaderField: "depth")
        request.setValue("application/xml", forHTTPHeaderField: "content-type")
        let (data, response) = try await KazumiNetworkPolicy.requestSession.session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 404 { return [] }
        try Self.validate(response)
        return Self.fileEntries(in: data)
    }

    func newestLegacyModified() async throws -> Date? {
        var newest: Date?
        for folder in [WebDAVLegacy.historyFolder, WebDAVLegacy.shieldFolder] {
            for entry in try await modifiedFiles(path: folder) where entry.name.hasSuffix(".json") {
                if newest == nil || entry.modified > newest! { newest = entry.modified }
            }
        }
        return newest
    }

    private static func fileEntries(in xml: Data) -> [(name: String, modified: Date)] {
        guard let text = String(data: xml, encoding: .utf8) else { return [] }
        var results: [(name: String, modified: Date)] = []
        var name: String?
        var modified: Date?
        for token in text.components(separatedBy: "<") {
            guard let end = token.firstIndex(of: ">") else { continue }
            let tag = token[..<end]
            let value = String(token[token.index(after: end)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let localName = (tag.hasPrefix("/") ? tag.dropFirst() : tag).split(separator: ":").last ?? ""
            if tag.hasPrefix("/") {
                if localName == "response", let entryName = name, let entryDate = modified {
                    results.append((entryName, entryDate))
                }
                if localName == "response" {
                    name = nil
                    modified = nil
                }
                continue
            }
            if localName == "href" {
                let decoded = value.removingPercentEncoding ?? value
                name = decoded.split(separator: "/").last.map(String.init)
            } else if localName == "getlastmodified" {
                modified = Self.httpDate(value)
            }
        }
        return results
    }

    private static func httpDate(_ text: String) -> Date? {
        HTTPDateParser.shared.parse(text)
    }

        func modifiedDate(path: String) async throws -> Date? {
            let base = try folderURL()
            var target = base
            let parts = path.split(separator: "/")
            for (index, part) in parts.enumerated() {
                let last = index == parts.count - 1
                target.append(path: String(part), directoryHint: last ? .notDirectory : .isDirectory)
            }
            var request = try authorizedRequest(url: target, method: "PROPFIND")
            request.setValue("0", forHTTPHeaderField: "depth")
            request.setValue("application/xml", forHTTPHeaderField: "content-type")
            let (data, response) = try await KazumiNetworkPolicy.requestSession.session.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode == 404 { return nil }
            try Self.validate(response)
            return Self.fileEntries(in: data).first?.modified
        }

    private static func hrefs(in xml: Data) -> [String] {
        guard let text = String(data: xml, encoding: .utf8) else { return [] }
        var names: [String] = []
        var rest = Substring(text)
        while let open = rest.range(of: ":href>") {
            guard let close = rest[open.upperBound...].range(of: "</") else { break }
            let raw = rest[open.upperBound..<close.lowerBound]
            rest = rest[close.upperBound...]
            let decoded = raw.removingPercentEncoding ?? String(raw)
            let name = decoded.split(separator: "/").last.map(String.init) ?? ""
            if !name.isEmpty { names.append(name) }
        }
        return names
    }

    func uploadAndVerify(_ payload: Payload) async throws {
        try await upload(payload)
        var lastError: Error = WebDAVError.notReadableBack
        for attempt in 1...3 {
            do {
                let readBack = try await download()
                guard readBack.matches(payload) else {
                    lastError = WebDAVError.notReadableBack
                    continue
                }
                return
            } catch {
                lastError = error
            }
            if attempt < 3 {
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
        throw lastError
    }

    func ping() async throws {
        let raw = baseURLString
        guard !raw.isEmpty else { throw WebDAVError.notConfigured }
        guard var url = URL(string: raw) else { throw WebDAVError.invalidURL(raw) }
        if !url.absoluteString.hasSuffix("/") {
            url.append(path: "")
        }
        var request = try authorizedRequest(url: url, method: "PROPFIND")
        request.setValue("0", forHTTPHeaderField: "depth")
        request.setValue("application/xml", forHTTPHeaderField: "content-type")
        let (_, response) = try await KazumiNetworkPolicy.requestSession.session.data(for: request)
        try Self.validate(response)
    }

    // MARK: - 内部

    private func folderURL() throws -> URL {
        let raw = baseURLString
        guard !raw.isEmpty else { throw WebDAVError.notConfigured }
        guard var base = URL(string: raw) else { throw WebDAVError.invalidURL(raw) }
        if !base.absoluteString.hasSuffix("/") {
            base.append(path: "")
        }
        return base.appending(path: Self.directoryName, directoryHint: .isDirectory)
    }

    private func ensureDirectory(_ url: URL) async throws {
        var request = try authorizedRequest(url: url, method: "MKCOL")
        request.setValue("0", forHTTPHeaderField: "content-length")
        let (_, response) = try await KazumiNetworkPolicy.requestSession.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { return }
        switch http.statusCode {
        case 200..<300, 301, 405, 409:
            return
        default:
            try Self.validate(response)
        }
    }

    private func authorizedRequest(url: URL, method: String) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        if !user.isEmpty {
            let token = Data("\(user):\(password)".utf8).base64EncodedString()
            request.setValue("Basic \(token)", forHTTPHeaderField: "authorization")
        }
        return request
    }

    private static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        switch http.statusCode {
        case 200..<300, 201, 204:
            return
        case 401, 403:
            throw WebDAVError.unauthorized
        case 404:
            throw WebDAVError.notFound
        default:
            throw WebDAVError.badStatus(http.statusCode)
        }
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func looksLikeJSON(_ data: Data) -> Bool {
        let whitespace: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D]
        return data.first { !whitespace.contains($0) } == 0x7B
    }
}
