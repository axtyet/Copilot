import Combine
import Foundation
import SwiftSoup

struct ReaderDictionaryRule: Codable, Equatable, Identifiable, Sendable {
    let name: String
    let urlRule: String
    let showRule: String
    var enabled: Bool
    var id: String { name }

    var site: String { requestURL(for: "word")?.host ?? "" }

    func requestURL(for word: String) -> URL? {
        let marker = #"\{\{\s*key\s*\}\}"#
        guard word.utf16.count <= 256, let placeholder = urlRule.range(of: marker, options: .regularExpression),
              let scheme = urlRule.range(of: "://"),
              let authorityEnd = urlRule[scheme.upperBound...].firstIndex(where: { "/?#".contains($0) }),
              placeholder.lowerBound > authorityEnd, !urlRule.contains(","), !urlRule.contains("%{") else { return nil }
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let encoded = word.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
        let address = urlRule.replacingOccurrences(of: marker, with: encoded, options: .regularExpression)
        guard let components = URLComponents(string: address), components.scheme?.lowercased() == "https",
              components.host?.isEmpty == false, components.user == nil, components.password == nil,
              let url = components.url else { return nil }
        return url
    }

    private var selector: String? {
        let rule = showRule.trimmingCharacters(in: .whitespacesAndNewlines)
        if rule.isEmpty { return nil }
        guard rule.hasPrefix("@css:") else { return nil }
        let css = rule.dropFirst(5)
        return (css.hasSuffix("@text") ? String(css.dropLast(5)) : String(css))
            .trimmingCharacters(in: .whitespacesAndNewlines).nonEmptySingleLine
    }

    var isSupported: Bool {
        guard requestURL(for: "word") != nil else { return false }
        if showRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        guard let selector, !selector.contains("@"), !selector.contains("{{"), !selector.contains("<"),
              selector.utf16.count <= 512 else { return false }
        return (try? SwiftSoup.parse("<body></body>").select(selector)) != nil
    }

    func definition(in html: String) throws -> String {
        let document = try SwiftSoup.parse(html)
        let text = try selector.map { try document.select($0).text() } ?? document.body()?.text() ?? ""
        guard !text.isEmpty else { throw ReaderError.parserFailure("没有找到释义。") }
        return String(text.prefix(12_000))
    }

    func lookup(word: String) async throws -> String {
        guard let url = requestURL(for: word) else { throw ReaderError.invalidRequestInfo }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (bytes, response) = try await session.bytes(for: URLRequest(url: url, timeoutInterval: 18),
                                                       delegate: DictionaryRedirectPolicy(host: url.host))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              response.url?.scheme?.lowercased() == "https" else {
            throw ReaderError.networkFailure("词典站点未返回可读内容。")
        }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < ReaderFilterURLImporter.maxPayloadBytes else {
                throw ReaderError.parserFailure("词典返回内容过大。")
            }
            data.append(byte)
        }
        return try definition(in: String(decoding: data, as: UTF8.self))
    }

    struct Preview: Identifiable {
        let id = UUID()
        let rules: [ReaderDictionaryRule]
        let skipped: Int
    }

    static func preview(_ data: Data) throws -> Preview {
        guard data.count <= ReaderFilterURLImporter.maxPayloadBytes else {
            throw LocalBookImportError.invalid("词典规则文件过大。")
        }
        let json = try JSONSerialization.jsonObject(with: data)
        let items = (json as? [Any]) ?? [json]
        var names = Set<String>()
        let rules = items.compactMap { item -> ReaderDictionaryRule? in
            guard let entry = item as? [String: Any], let name = (entry["name"] as? String)?.nonEmptySingleLine,
                  let url = entry["urlRule"] as? String else { return nil }
            let rule = ReaderDictionaryRule(name: name, urlRule: url, showRule: entry["showRule"] as? String ?? "",
                                            enabled: entry["enabled"] as? Bool ?? true)
            return rule.isSupported && names.insert(name).inserted ? rule : nil
        }
        return .init(rules: rules, skipped: items.count - rules.count)
    }
}

private final class DictionaryRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let host: String?

    init(host: String?) { self.host = host }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        request.url?.scheme == "https" && request.url?.host == host ? request : nil
    }
}

@MainActor
final class ReaderDictionaryRuleStore: ObservableObject {
    static let shared = ReaderDictionaryRuleStore()
    private let key = "reader.dictionaryRules.v1"
    private let defaults: UserDefaults
    @Published var rules: [ReaderDictionaryRule] {
        didSet {
            if let data = try? JSONEncoder().encode(rules) { defaults.set(data, forKey: key) }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        rules = defaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([ReaderDictionaryRule].self, from: $0) } ?? []
    }

    func importRules(_ incoming: [ReaderDictionaryRule]) {
        var updated = rules
        var names = Set(rules.map(\.id))
        updated.append(contentsOf: incoming.filter { names.insert($0.id).inserted })
        rules = updated
    }
}
