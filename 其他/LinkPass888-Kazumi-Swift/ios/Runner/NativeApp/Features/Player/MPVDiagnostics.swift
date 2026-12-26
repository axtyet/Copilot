import Foundation

struct MPVDiagnostics {
    struct Event {
        var receipt: String?
        var line: String?
        var errorText: String?
    }

    private let nonErrorLimit: Int
    private let perSourceLimit: Int
    private var receivedFirstEvent = false
    private var nonErrorCount = 0
    private var sourceCounts: [String: Int] = [:]
    private var seenLines: Set<String> = []
    private var reportedLimit = false

    init(nonErrorLimit: Int = 48, perSourceLimit: Int = 24) {
        self.nonErrorLimit = max(0, nonErrorLimit)
        self.perSourceLimit = max(0, perSourceLimit)
    }

    mutating func resetPlayback() {
        nonErrorCount = 0
        sourceCounts.removeAll(keepingCapacity: true)
        seenLines.removeAll(keepingCapacity: true)
        reportedLimit = false
    }

    mutating func receive(prefix: String, level: String, text: String) -> Event {
        let safePrefix = Self.safePrefix(prefix)
        let safeLevel = ["fatal", "error", "warn", "info", "v", "debug", "trace"].contains(level) ? level : "?"
        var event = Event()
        if !receivedFirstEvent {
            receivedFirstEvent = true
            event.receipt = String(localized: "内核日志已收到：[\(String(describing: safePrefix))] 级别=\(String(describing: safeLevel))")
        }

        let isError = level == "error" || level == "fatal"
        let source = Self.diagnosticSource(prefix)
        guard isError || level == "warn" || (source != nil && ["info", "v"].contains(level)) else {
            return event
        }
        let modules = prefix.lowercased().split(separator: "/")
        guard !modules.contains("http"), !modules.contains("https") else { return event }
        let normalized = Self.normalized(text)
        guard !Self.matches(Self.httpDump, normalized) else { return event }
        let safeText = Self.sanitizeNormalized(normalized, skipHTTPDumpCheck: true)
        guard !safeText.isEmpty else { return event }
        let line = "[\(safePrefix)] \(safeLevel) \(safeText)"
        if isError {
            event.line = line
            event.errorText = safeText
            return event
        }

        guard !Self.matches(Self.frameNoise, text), !seenLines.contains(line) else { return event }
        let family = source ?? "other"
        guard nonErrorCount < nonErrorLimit, sourceCounts[family, default: 0] < perSourceLimit else {
            if !reportedLimit {
                reportedLimit = true
                event.line = String(localized: "内核诊断已限流（保留错误）")
            }
            return event
        }
        nonErrorCount += 1
        sourceCounts[family, default: 0] += 1
        seenLines.insert(line)
        event.line = line
        return event
    }

    static func sanitize(_ text: String) -> String {
        sanitizeNormalized(normalized(text), skipHTTPDumpCheck: false)
    }

    private static func sanitizeNormalized(_ normalized: String, skipHTTPDumpCheck: Bool) -> String {
        if (!skipHTTPDumpCheck && matches(httpDump, normalized)) || matches(secrets, normalized) {
            return String(localized: "[敏感诊断已隐藏]")
        }
        var result = urls.stringByReplacingMatches(
            in: normalized, range: NSRange(normalized.startIndex..., in: normalized), withTemplate: String(localized: "[URL已隐藏]")
        )
        result = result.components(separatedBy: .controlCharacters.union(.newlines))
            .joined(separator: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return result.count > 600 ? String(result.prefix(600)) + "…" : result
    }

    private static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: #"\r"#, with: "\r")
            .replacingOccurrences(of: #"\n"#, with: "\n")
            .components(separatedBy: .controlCharacters.subtracting(.newlines))
            .joined(separator: " ")
    }

    private static func diagnosticSource(_ prefix: String) -> String? {
        guard safePrefix(prefix) == prefix else { return nil }
        for source in ["vd", "vo/libmpv", "libmpv_render", "hwdec"] {
            if prefix == source || prefix.hasPrefix(source + "/") { return source }
        }
        return nil
    }

    private static func safePrefix(_ prefix: String) -> String {
        matches(prefixSyntax, prefix) ? prefix : "未知"
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static let prefixSyntax = try! NSRegularExpression(pattern: #"\A[a-z0-9_/-]{1,80}\z"#)
    private static let urls = try! NSRegularExpression(
        pattern: #"(?i)(?:(?:[a-z][a-z0-9+.-]*:)?//|[a-z][a-z0-9+.-]*:\\/\\/|https?%3a%2f%2f)[^\s<>"]+"#
    )
    private static let httpDump = try! NSRegularExpression(
        pattern: #"(?im)\b(?:http[-_ ]header(?:s|[-_ ]fields)?|(?:request|response)[-_ ]headers?|header[-_ ]fields)\b|\b(?:request|response|headers?)\s*[:=]|\b(?:send(?:ing)?|recv|received|read|write)\s+headers?\b|\b(?:GET|HEAD|POST|PUT|PATCH|DELETE|OPTIONS|CONNECT|TRACE)\s+\S+\s+HTTP/\d|\bHTTP/\d(?:\.\d)?\s+\d{3}|\b(?:Cookie|Set-Cookie|Authorization|Proxy-Authorization|Host|User-Agent|Referer|Referrer|Location|Accept(?:-[a-z]+)?|Content-[a-z-]+|Connection|X-[a-z0-9_-]+)\s*["']?\s*[:=]|(?:^|[\r\n])\s*(?:\[[^\]\r\n]*\]\s*)?[<>]?\s*[a-z][a-z0-9_]*(?:-[a-z0-9_]+)+:\s*\S"#
    )
    private static let secrets = try! NSRegularExpression(
        pattern: #"(?i)\b(?:[a-z0-9_-]*(?:token|secret|signature|credential|api[-_]?key|session[-_]?id|password|passwd)[a-z0-9_-]*|sig|auth|key)\s*["']?\s*[:=]|\b(?:Bearer|Basic)\s+\S+|\beyJ[a-z0-9_-]+\.[a-z0-9_-]+\.[a-z0-9_-]+\b"#
    )
    private static let frameNoise = try! NSRegularExpression(
        pattern: #"(?i)\b(?:frame\s+(?:pts|time|\d)|pts\s*[:=]|draw(?:ing)?\s+frame|render(?:ing)?\s+frame|vsync|video\s+pts)"#
    )
}
