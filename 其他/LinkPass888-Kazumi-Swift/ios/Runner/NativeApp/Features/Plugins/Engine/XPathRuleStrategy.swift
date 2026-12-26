import Foundation
import Fuzi
import os


struct XPathRuleStrategy: Sendable {
    private static let queryComponentAllowed: CharacterSet = {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return allowed
    }()

    private static let captchaRegexCacheLimit = 64
    private static let captchaRegexCache = OSAllocatedUnfairLock<[String: NSRegularExpression]>(initialState: [:])

    private static let attrContainsPattern = try! NSRegularExpression(
        pattern: #"@([A-Za-z_][\w:.-]*)\s*\*=\s*('[^']*'|"[^"]*")"#
    )
    private static let attrPrefixPattern = try! NSRegularExpression(
        pattern: #"@([A-Za-z_][\w:.-]*)\s*\^=\s*('[^']*'|"[^"]*")"#
    )
    private static let attrSuffixPattern = try! NSRegularExpression(
        pattern: #"@([A-Za-z_][\w:.-]*)\s*\$=\s*('[^']*'|"[^"]*")"#
    )

    nonisolated static func normalizeXPath(_ expression: String) -> String {
        guard expression.contains("*=") || expression.contains("^=") || expression.contains("$=") else {
            return expression
        }
        var result = expression
        if result.contains("*=") {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = attrContainsPattern.stringByReplacingMatches(
                in: result, options: [], range: range, withTemplate: "contains(@$1, $2)"
            )
        }
        if result.contains("^=") {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = attrPrefixPattern.stringByReplacingMatches(
                in: result, options: [], range: range, withTemplate: "starts-with(@$1, $2)"
            )
        }
        if result.contains("$=") {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = attrSuffixPattern.stringByReplacingMatches(
                in: result,
                options: [],
                range: range,
                withTemplate: "substring(@$1, string-length(@$1) - string-length($2) + 1) = $2"
            )
        }
        return result
    }

    nonisolated static func contextRelativeSelector(_ expression: String) -> String {
        let normalized = normalizeXPath(expression)
        return normalized.hasPrefix("//") ? "." + normalized : normalized
    }

    func prepareSearchRequest(_ config: RuleExecutionConfig, keyword: String) throws -> PreparedRuleRequest {
        let encodedKeyword = encodeQueryComponent(keyword)
        let queryURL = config.searchUrl.replacingOccurrences(of: "@keyword", with: encodedKeyword)
        guard let components = URLComponents(string: queryURL),
              !(components.scheme ?? "").isEmpty,
              !(components.host ?? "").isEmpty else {
            throw XPathRuleFormatError(
                message: String(localized: "搜索 URL 无效: \(String(describing: queryURL))"),
                kind: .invalidUrl
            )
        }
        if !config.usePost {
            return PreparedRuleRequest(method: "GET", url: queryURL, includeCookies: true)
        }
        var base = components
        base.percentEncodedQuery = nil
        base.query = nil
        var body: [String: JSONValue] = [:]
        for item in components.queryItems ?? [] {
            body[item.name] = .string(item.value ?? "")
        }
        return PreparedRuleRequest(
            method: "POST",
            url: base.string ?? queryURL,
            bodyType: .form,
            body: .object(body),
            includeCookies: true
        )
    }

    func prepareChapterRequest(_ config: RuleExecutionConfig, source: String) throws -> PreparedRuleRequest {
        let url = EpisodeURL.normalize(baseUrl: config.baseUrl, raw: source)
        guard let components = URLComponents(string: url),
              !(components.scheme ?? "").isEmpty,
              !(components.host ?? "").isEmpty else {
            throw XPathRuleFormatError(
                message: String(localized: "选集 URL 无效: \(String(describing: url))"),
                kind: .invalidUrl
            )
        }
        return PreparedRuleRequest(method: "GET", url: url)
    }

    func parseSearch(
        _ raw: String,
        config: RuleExecutionConfig,
        includeFragments: Bool = true
    ) throws -> RuleSearchParseResult {
        let html = try documentElement(raw)
        defer { withExtendedLifetime(html) {} }
        let root = html.root
        if detectsCaptchaChallenge(raw, config: config.antiCrawlerConfig, htmlElement: root) {
            throw RuleError.captchaRequired(plugin: config.pluginName)
        }

        var items: [SearchItem] = []
        var fragments: [String] = []
        var diagnostics: [String] = []
        let searchListExpr = Self.normalizeXPath(config.searchList)
        let nodes = try runSelector(.searchList, expression: config.searchList) {
            Array(root.xpath(searchListExpr))
        }
        let searchName = Self.contextRelativeSelector(config.searchName)
        let searchResult = Self.contextRelativeSelector(config.searchResult)

        for (index, node) in nodes.enumerated() {
            do {
                let name = try runSelector(.searchName, expression: config.searchName) { () -> Fuzi.XMLElement? in
                    node.xpath(searchName).first
                }?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let source = try runSelector(.searchResult, expression: config.searchResult) { () -> Fuzi.XMLElement? in
                    node.xpath(searchResult).first
                }?.attr("href")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if name.isEmpty || source.isEmpty {
                    diagnostics.append(String(localized: "搜索节点 \(String(describing: index)) 缺少名称或来源，已跳过"))
                    continue
                }
                items.append(SearchItem(name: name, src: source))
                if includeFragments {
                    fragments.append(fragment(node))
                }
            } catch let error as XPathRuleFormatError {
                throw error
            } catch {
                diagnostics.append(String(localized: "搜索节点 \(String(describing: index)) 解析失败: \(String(describing: error.localizedDescription))"))
            }
        }

        return RuleSearchParseResult(items: items, matchedFragments: fragments, diagnostics: diagnostics)
    }

    func parseChapters(_ raw: String, config: RuleExecutionConfig) throws -> RuleChapterParseResult {
        let html = try documentElement(raw)
        defer { withExtendedLifetime(html) {} }
        let root = html.root
        var roads: [Road] = []
        var diagnostics: [String] = []
        let chapterRoadsExpr = Self.normalizeXPath(config.chapterRoads)
        let roadNodes = try runSelector(.chapterRoads, expression: config.chapterRoads) {
            Array(root.xpath(chapterRoadsExpr))
        }
        let preparedBase = EpisodeURL.prepareBase(config.baseUrl)
        let chapterResult = Self.contextRelativeSelector(config.chapterResult)

        for (roadIndex, roadNode) in roadNodes.enumerated() {
            do {
                var urls: [String] = []
                var names: [String] = []
                let episodeNodes = try runSelector(.chapterResult, expression: config.chapterResult) {
                    Array(roadNode.xpath(chapterResult))
                }
                for (episodeIndex, episode) in episodeNodes.enumerated() {
                    let source = episode.attr("href")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if source.isEmpty {
                        diagnostics.append(String(localized: "线路 \(String(describing: roadIndex)) 的剧集节点 \(String(describing: episodeIndex)) 缺少 URL，已跳过"))
                        continue
                    }
                    let name = removeWhitespace(episode.stringValue)
                    urls.append(EpisodeURL.normalize(base: preparedBase, raw: source))
                    names.append(name.isEmpty ? String(localized: "第\(String(describing: episodeIndex + 1))集") : name)
                }
                if urls.isEmpty {
                    diagnostics.append(String(localized: "线路 \(String(describing: roadIndex)) 没有有效剧集，已跳过"))
                    continue
                }
                roads.append(Road(
                    name: String(localized: "播放线路\(String(describing: roads.count + 1))"),
                    data: urls,
                    identifier: names
                ))
            } catch let error as XPathRuleFormatError {
                throw error
            } catch {
                diagnostics.append(String(localized: "线路节点 \(String(describing: roadIndex)) 解析失败: \(String(describing: error.localizedDescription))"))
            }
        }

        return RuleChapterParseResult(roads: roads, diagnostics: diagnostics)
    }
    func detectsCaptchaChallenge(
        _ raw: String,
        config: AntiCrawlerConfig,
        htmlElement: Fuzi.XMLElement? = nil
    ) -> Bool {
        guard config.enabled else { return false }
        let detectValue = config.captchaDetectValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !detectValue.isEmpty {
            switch config.captchaDetectType {
            case .text:
                return raw.contains(detectValue)
            case .regex:
                guard let regex = Self.compiledCaptchaRegex(for: detectValue) else {
                    return false
                }
                let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
                return regex.firstMatch(in: raw, options: [], range: range) != nil
            case .xpath:
                let parsed = htmlElement == nil ? (try? documentElement(raw)) : nil
                defer { withExtendedLifetime(parsed) {} }
                guard let root = htmlElement ?? parsed?.root else { return false }
                let node: Fuzi.XMLElement? = try? runSelector(.captchaDetectValue, expression: detectValue) {
                    root.xpath(detectValue).first
                }
                return node != nil
            }
        }

        let parsedFallback = htmlElement == nil ? (try? documentElement(raw)) : nil
        defer { withExtendedLifetime(parsedFallback) {} }
        guard let root = htmlElement ?? parsedFallback?.root else { return false }
        let fallbackSelectors: [(XPathRuleField, String)] = [
            (.captchaImage, config.captchaImage),
            (.captchaButton, config.captchaButton)
        ]
        for (field, expression) in fallbackSelectors {
            if expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            let node: Fuzi.XMLElement? = try? runSelector(field, expression: expression) {
                root.xpath(expression).first
            }
            if node != nil { return true }
        }
        return false
    }

    // MARK: - Helpers

    private static func compiledCaptchaRegex(for pattern: String) -> NSRegularExpression? {
        if let cached = captchaRegexCache.withLock({ $0[pattern] }) {
            return cached
        }
        guard let compiled = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else {
            return nil
        }
        captchaRegexCache.withLock { cache in
            if cache.count >= captchaRegexCacheLimit {
                cache.removeAll(keepingCapacity: true)
            }
            cache[pattern] = compiled
        }
        return compiled
    }

    struct ParsedHTML {
        let document: HTMLDocument
        let root: Fuzi.XMLElement
    }

    private func documentElement(_ raw: String) throws -> ParsedHTML {
        do {
            let document = try HTMLDocument(data: Data(raw.utf8))
            guard let root = document.root else {
                throw XPathRuleFormatError(message: String(localized: "HTML 响应没有根节点"), kind: .invalidDocument)
            }
            return ParsedHTML(document: document, root: root)
        } catch let error as XPathRuleFormatError {
            throw error
        } catch {
            throw XPathRuleFormatError(
                message: String(localized: "HTML 响应解析失败"),
                kind: .invalidDocument,
                cause: String(describing: error)
            )
        }
    }

    private func runSelector<T>(_ field: XPathRuleField, expression: String, query: () throws -> T) throws -> T {
        if expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw XPathRuleFormatError(
                message: String(localized: "\(String(describing: field.label)) XPath 不能为空"),
                kind: .invalidSelector,
                field: field,
                expression: expression
            )
        }
        do {
            return try query()
        } catch {
            throw XPathRuleFormatError(
                message: String(localized: "\(String(describing: field.label)) XPath 无效: \(String(describing: expression))"),
                kind: .invalidSelector,
                field: field,
                expression: expression,
                cause: String(describing: error)
            )
        }
    }

    private func fragment(_ node: Fuzi.XMLElement) -> String {
        node.rawXML
    }

    private func removeWhitespace(_ value: String) -> String {
        String(value.filter { !$0.isWhitespace && $0 != "\u{3000}" })
    }

    private func encodeQueryComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: Self.queryComponentAllowed) ?? value
    }
}
