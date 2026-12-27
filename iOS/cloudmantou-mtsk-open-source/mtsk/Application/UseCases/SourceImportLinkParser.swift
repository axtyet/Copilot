import Foundation

/// 统一解析香色 / 阅读 / 红笺书源的一键导入链接、直链和二维码文本。
enum SourceImportPayload: Equatable, Sendable {
    case remoteURL(String)
    case inlineJSON(String)
}

enum SourceImportLinkParser {
    static let supportedDeepLinkSchemes: Set<String> = [
        "mtsk", "legado", "yuedu", "xiangse", "xsreader"
    ]

    static let supportedFileExtensions: Set<String> = [
        "xbs", "json", "js"
    ]

    private static let deepLinkQueryKeys = [
        "src", "url", "source", "bookSource", "link"
    ]

    private static let extractableSchemePrefixes = [
        "yuedu://", "legado://", "xiangse://", "xsreader://", "mtsk://", "https://", "http://"
    ]

    /// 判断 URL 是否属于书源一键导入协议（含 `yuedu://booksource/importonline?src=...`、
    /// `legado://import/bookSource?src=...`、`mtsk://import?src=...`、`xiangse://...`、`xsreader://...`）。
    static func isSupportedDeepLink(_ url: URL) -> Bool {
        extractRemoteURL(fromDeepLink: url) != nil
    }

    /// 判断是否为可直接一键导入的 HTTP(S) 书源直链（例如 `.xbs` / `.json` / `.js`）。
    static func isDirectSourceFileURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        let ext = url.pathExtension.lowercased()
        return supportedFileExtensions.contains(ext)
    }

    /// 从自定义协议深度链接中提取真正的书源下载 URL。
    static func extractRemoteURL(fromDeepLink url: URL) -> String? {
        extractRemoteURL(fromDeepLinkString: url.absoluteString, parsedURL: url)
    }

    /// 校验剪贴板文本是否包含可解析的书源链接或 JSON，供首页与书源管理页共用。
    static func validatedClipboardText(_ raw: String?) -> (text: String?, errorMessage: String?) {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return (nil, String(localized: "剪贴板为空"))
        }
        guard parse(trimmed) != nil else {
            return (nil, String(localized: "剪贴板未检测到有效的书源链接或 JSON"))
        }
        return (trimmed, nil)
    }

    private static func extractRemoteURL(fromDeepLinkString rawString: String, parsedURL: URL? = nil) -> String? {
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let schemeEnd = trimmed.range(of: "://") else { return nil }
        let scheme = String(trimmed[..<schemeEnd.lowerBound]).lowercased()
        guard supportedDeepLinkSchemes.contains(scheme) else {
            return nil
        }

        let effectiveURL = parsedURL ?? makeURL(from: trimmed)
        // 排除语音包专用链接，避免抢占 VoicePackImportParser。
        if let effectiveURL, VoicePackImportParser.isSupportedVoicePackDeepLink(effectiveURL) {
            return nil
        }

        let afterScheme = String(trimmed[schemeEnd.upperBound...])
        let beforeQuery = afterScheme.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? afterScheme
        let hostAndPathParts = beforeQuery.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        let host = (effectiveURL?.host ?? hostAndPathParts.first.map(String.init) ?? "").lowercased()
        let path = (effectiveURL?.path ?? (hostAndPathParts.count > 1 ? "/\(hostAndPathParts[1])" : "")).lowercased()

        var candidateFromQuery: String? { remoteURLFromQuery(from: trimmed, keys: deepLinkQueryKeys) }

        switch scheme {
        case "mtsk":
            guard host == "import" || path.contains("import") else { return nil }
            return candidateFromQuery

        case "yuedu", "legado":
            // 兼容：
            // - yuedu://booksource/importonline?src=...
            // - legado://import/bookSource?src=...
            // - legado://import/importonline?src=...
            let isSourceRoute = host == "import"
                || host == "booksource"
                || host == "importonline"
                || path.contains("booksource")
                || path.contains("importonline")
                || path.contains("import")
            guard isSourceRoute else { return nil }
            return candidateFromQuery

        case "xiangse", "xsreader":
            // 路径中的直链拥有自己的查询参数，不能把其中的 url 或 src 当成外层参数。
            if let direct = normalizedHTTPURL(afterScheme) {
                return direct
            }
            let pathEnd = afterScheme.firstIndex(of: "?") ?? afterScheme.endIndex
            for prefix in ["https://", "http://", "https%3a%2f%2f", "http%3a%2f%2f"] {
                if let range = afterScheme.range(of: prefix, options: .caseInsensitive, range: afterScheme.startIndex..<pathEnd),
                   let valid = normalizedHTTPURL(String(afterScheme[range.lowerBound...])) {
                    return valid
                }
            }
            return candidateFromQuery

        default:
            return nil
        }
    }

    /// 解析任意扫码、剪贴板或输入框文本。
    static func parse(_ rawText: String) -> SourceImportPayload? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. 直接就是 JSON 书源文本
        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
            || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) {
            return .inlineJSON(trimmed)
        }

        return parseLink(in: trimmed, explicitOnly: false)
    }

    static func parseExplicitSourceLink(_ rawText: String) -> SourceImportPayload? {
        parseLink(in: rawText, explicitOnly: true)
    }

    private static func parseLink(in text: String, explicitOnly: Bool) -> SourceImportPayload? {
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            // 保留文件名中的空格，仅在文件扩展名后的空白处分离分享说明。
            var candidate = extractEmbeddedLinkCandidate(from: trimmed) ?? stripWrappingPunctuation(trimmed)
            if let end = candidate.range(of: #"\.(?:json|js|xbs|txt)(?=\s)"#, options: [.regularExpression, .caseInsensitive]),
               !candidate[..<end.lowerBound].contains("?") {
                candidate = String(candidate[..<end.upperBound])
            }
            if let remote = extractRemoteURL(fromDeepLinkString: candidate) {
                return .remoteURL(remote)
            }
            if let direct = normalizedHTTPURL(candidate), let url = URL(string: direct),
               !explicitOnly || isDirectSourceFileURL(url) {
                return .remoteURL(direct)
            }
        }
        return nil
    }

    /// 根据 URL 和响应头推断书源文件扩展名（支持 .xbs / .json / .js / .txt）。
    /// 当 URL 与响应头均未显式给出扩展名时，返回中性扩展名 `"dat"`，交由 `ImportSourcesUseCase`
    /// 按 UTF-8 JSON → GB18030 JSON → JS 脚本 → XBS 二进制的顺序自动识别，避免误把无扩展名 JS/GBK 书源短路成 XBS。
    static func resolvedFileExtension(url: URL, response: HTTPURLResponse?, data: Data) -> String {
        let pathExt = url.pathExtension.lowercased()
        if supportedFileExtensions.contains(pathExt) {
            return pathExt
        }
        if let disposition = response?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() {
            if disposition.contains(".xbs") { return "xbs" }
            if disposition.contains(".js\"") || disposition.hasSuffix(".js") || disposition.contains(".js;") { return "js" }
            if disposition.contains(".json") { return "json" }
            if disposition.contains(".txt") { return "txt" }
        }
        return "dat"
    }

    private static func remoteURLFromQuery(from urlString: String, keys: [String]) -> String? {
        guard let questionIndex = urlString.firstIndex(of: "?") else { return nil }
        let query = String(urlString[urlString.index(after: questionIndex)...])
        guard !query.isEmpty else { return nil }

        // 按出现顺序读取外层参数。未转义直链之后的 & 属于内嵌网址。
        for field in query.split(separator: "&") {
            guard let separator = field.firstIndex(of: "=") else { continue }
            let key = String(field[..<separator]).removingPercentEncoding ?? ""
            guard keys.contains(where: { $0.caseInsensitiveCompare(key) == .orderedSame }) else { continue }
            let start = field.index(after: separator)
            let value = field[start...].trimmingCharacters(in: .whitespacesAndNewlines)
            if value.lowercased().hasPrefix("https://") || value.lowercased().hasPrefix("http://") {
                return normalizedHTTPURL(String(query[start...]))
            }
            if let decoded = normalizedHTTPURL(value) { return decoded }
        }
        return nil
    }

    private static func stripWrappingPunctuation(_ token: String) -> String {
        token.trimmingCharacters(in: CharacterSet(charactersIn: "()[]<>\"'，。；！？、"))
    }

    private static func extractEmbeddedLinkCandidate(from token: String) -> String? {
        var earliest: Range<String.Index>?
        for prefix in extractableSchemePrefixes {
            if let range = token.range(of: prefix, options: .caseInsensitive) {
                if earliest == nil || range.lowerBound < earliest!.lowerBound {
                    earliest = range
                }
            }
        }
        guard let earliest else { return nil }
        let link = String(token[earliest.lowerBound...])
        if earliest.lowerBound == token.startIndex {
            return link.trimmingCharacters(in: CharacterSet(charactersIn: "，。；！？、"))
        }
        return stripWrappingPunctuation(link)
    }

    private static func normalizedHTTPURL(_ raw: String?) -> String? {
        guard var candidate = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !candidate.isEmpty else { return nil }

        // 仅当协议头本身处于百分号编码状态（如 `https%3A%2F%2F...`）时才解码，
        // 避免破坏已合法 URL 的 `%2F`/`%26`/`%2B`/`%20` 等参数编码。
        for _ in 0..<2 {
            let lower = candidate.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                break
            }
            guard let decoded = candidate.removingPercentEncoding, decoded != candidate else {
                break
            }
            candidate = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let lower = candidate.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else {
            return nil
        }

        guard let encodedURL = makeURL(from: candidate),
              let scheme = encodedURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = encodedURL.host,
              !host.isEmpty else {
            return nil
        }

        return rewriteRawRepositoryURLIfNeeded(encodedURL).absoluteString
    }

    /// 兼容未转义中文、空格或方括号的 URL，同时保留已有 `%XX` 编码不被二次编码。
    private static func makeURL(from raw: String) -> URL? {
        if let direct = URL(string: raw),
           !raw.unicodeScalars.contains(where: { $0.value > 0x7F || $0 == " " }) {
            return direct
        }
        let encoded = percentEncodePreservingExistingEscapes(raw)
        return URL(string: encoded) ?? URL(string: raw)
    }

    private static func percentEncodePreservingExistingEscapes(_ input: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=%")
        var result = ""
        result.reserveCapacity(input.utf8.count)
        let bytes = Array(input.utf8)
        var i = 0
        while i < bytes.count {
            let byte = bytes[i]
            if byte == 0x25, i + 2 < bytes.count,
               isASCIIHexDigit(bytes[i + 1]), isASCIIHexDigit(bytes[i + 2]) {
                result.append("%")
                result.append(Character(UnicodeScalar(bytes[i + 1])))
                result.append(Character(UnicodeScalar(bytes[i + 2])))
                i += 3
                continue
            }
            // 方括号在路径/查询中（非 IPv6 host）常导致 URL(string:) 失败；仅保留合法 ASCII URL 字符。
            if byte < 0x80,
               byte != 0x5B, byte != 0x5D,
               allowed.contains(UnicodeScalar(byte)) {
                result.append(Character(UnicodeScalar(byte)))
            } else {
                result.append(String(format: "%%%02X", byte))
            }
            i += 1
        }
        return result
    }

    private static func isASCIIHexDigit(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte)
    }

    /// 将指向具体书源文件的 GitHub / Gitee `blob` 页面链接自动转为原始文件直链。
    private static func rewriteRawRepositoryURLIfNeeded(_ url: URL) -> URL {
        let ext = url.pathExtension.lowercased()
        guard supportedFileExtensions.contains(ext) || ext == "txt" else {
            return url
        }
        let host = (url.host ?? "").lowercased()
        let components = url.pathComponents
        // pathComponents: ["/", owner, repo, "blob", ref, ...filePath]
        guard components.count >= 6, components[3] == "blob" else {
            return url
        }
        let owner = components[1]
        let repo = components[2]
        let rest = components.dropFirst(4).joined(separator: "/")
        if host == "github.com" || host == "www.github.com" {
            return makeURL(from: "https://raw.githubusercontent.com/\(owner)/\(repo)/\(rest)") ?? url
        }
        if host == "gitee.com" || host == "www.gitee.com" {
            return makeURL(from: "https://gitee.com/\(owner)/\(repo)/raw/\(rest)") ?? url
        }
        return url
    }
}
