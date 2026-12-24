import Foundation

/// Bounded memoization owned by a single content invocation, never persisted.
/// Uses the effective outgoing request, including cookies and signed headers.
final class ChapterCommentRequestReuse: @unchecked Sendable {
    struct Key: Hashable {
        let url: String
        let method: String
        let body: Data?
        let headers: [String]
        let policy: LegadoHTTPPolicy
    }
    private let lock = NSLock()
    private var responses: [Key: LegadoHTTPResponse] = [:]
    private var bytes = 0

    static func key(for request: URLRequest, policy: LegadoHTTPPolicy) -> Key? {
        guard request.httpMethod == "GET", let url = request.url,
              url.scheme == "https", !policy.forbidCache,
              url.user == nil, url.password == nil, request.httpBodyStream == nil else { return nil }
        let summaries: Set<String> = [
            "/argus/api/v1/chapterreview/getchapterrepagesummary",
            "/argus/api/v1/assembly/getchapteractivity",
            "/argus/api/v1/chapterreview/getchapterendchapterreview"
        ]
        guard (url.host == "druidv6.if.qidian.com" && summaries.contains(url.path))
                || url.path == "/bubbles/api/get-bubble" else { return nil }
        let headers = (request.allHTTPHeaderFields ?? [:]).map {
            "\($0.key.lowercased()):\($0.value)"
        }.sorted()
        return Key(url: url.absoluteString, method: "GET", body: request.httpBody, headers: headers, policy: policy)
    }

    func response(for key: Key) -> LegadoHTTPResponse? {
        lock.lock(); defer { lock.unlock() }
        return responses[key]
    }

    func store(_ response: LegadoHTTPResponse, for key: Key) {
        guard response.statusCode == 200, response.finalURL == key.url,
              !response.headers.keys.contains(where: { $0.lowercased() == "set-cookie" }),
              response.data.count <= 512 * 1_024 else { return }
        if let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] {
            // These APIs use code=0 for success. No response without an explicit
            // success code, or with an authentication/business failure, is reused.
            let code = (json["code"] ?? json["Code"]) as? NSNumber
            guard code?.intValue == 0 else { return }
        } else {
            guard key.url.contains("/bubbles/api/get-bubble"),
                  let text = String(data: response.data, encoding: .utf8),
                  text.contains("<svg"), text.contains("</svg>") else { return }
        }
        lock.lock(); defer { lock.unlock() }
        guard responses[key] == nil, responses.count < 16,
              bytes + response.data.count <= 2 * 1_024 * 1_024 else { return }
        responses[key] = response
        bytes += response.data.count
    }
}
