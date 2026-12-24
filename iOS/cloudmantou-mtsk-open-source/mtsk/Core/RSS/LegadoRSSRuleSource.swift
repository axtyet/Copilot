//
//  LegadoRSSRuleSource.swift
//  mtsk
//
//  Created by Codex on 2026/5/10.
//

import Foundation

struct LegadoRSSRuleSource: Codable, Hashable, Identifiable {
    var id: String { sourceUrl }

    var sourceUrl: String
    var sourceName: String
    var sourceIcon: String?
    var sourceGroup: String?
    var sourceComment: String?
    var enabled: Bool?
    var jsLib: String?
    var enabledCookieJar: Bool?
    var concurrentRate: String?
    var header: String?
    var loginUrl: String?
    var loginUi: String?
    var loginCheckJs: String?
    var coverDecodeJs: String?
    var sortUrl: String?
    var singleUrl: Bool?
    var articleStyle: Int?
    var ruleArticles: String?
    var ruleNextPage: String?
    var ruleTitle: String?
    var rulePubDate: String?
    var ruleDescription: String?
    var ruleImage: String?
    var ruleLink: String?
    var ruleContent: String?
    var contentWhitelist: String?
    var contentBlacklist: String?
    var style: String?
    var enableJs: Bool?
    var loadWithBaseUrl: Bool?
    var injectJs: String?
    var shouldOverrideUrlLoading: String?
    var variableComment: String?
    var lastUpdateTime: Int64?
    var customOrder: Int?

    init(
        sourceUrl: String,
        sourceName: String,
        sourceIcon: String? = nil,
        sourceGroup: String? = nil,
        sourceComment: String? = nil,
        enabled: Bool? = nil,
        jsLib: String? = nil,
        enabledCookieJar: Bool? = nil,
        concurrentRate: String? = nil,
        header: String? = nil,
        loginUrl: String? = nil,
        loginUi: String? = nil,
        loginCheckJs: String? = nil,
        coverDecodeJs: String? = nil,
        sortUrl: String? = nil,
        singleUrl: Bool? = nil,
        articleStyle: Int? = nil,
        ruleArticles: String? = nil,
        ruleNextPage: String? = nil,
        ruleTitle: String? = nil,
        rulePubDate: String? = nil,
        ruleDescription: String? = nil,
        ruleImage: String? = nil,
        ruleLink: String? = nil,
        ruleContent: String? = nil,
        contentWhitelist: String? = nil,
        contentBlacklist: String? = nil,
        style: String? = nil,
        enableJs: Bool? = nil,
        loadWithBaseUrl: Bool? = nil,
        injectJs: String? = nil,
        shouldOverrideUrlLoading: String? = nil,
        variableComment: String? = nil,
        lastUpdateTime: Int64? = nil,
        customOrder: Int? = nil
    ) {
        self.sourceUrl = sourceUrl
        self.sourceName = sourceName
        self.sourceIcon = sourceIcon
        self.sourceGroup = sourceGroup
        self.sourceComment = sourceComment
        self.enabled = enabled
        self.jsLib = jsLib
        self.enabledCookieJar = enabledCookieJar
        self.concurrentRate = concurrentRate
        self.header = header
        self.loginUrl = loginUrl
        self.loginUi = loginUi
        self.loginCheckJs = loginCheckJs
        self.coverDecodeJs = coverDecodeJs
        self.sortUrl = sortUrl
        self.singleUrl = singleUrl
        self.articleStyle = articleStyle
        self.ruleArticles = ruleArticles
        self.ruleNextPage = ruleNextPage
        self.ruleTitle = ruleTitle
        self.rulePubDate = rulePubDate
        self.ruleDescription = ruleDescription
        self.ruleImage = ruleImage
        self.ruleLink = ruleLink
        self.ruleContent = ruleContent
        self.contentWhitelist = contentWhitelist
        self.contentBlacklist = contentBlacklist
        self.style = style
        self.enableJs = enableJs
        self.loadWithBaseUrl = loadWithBaseUrl
        self.injectJs = injectJs
        self.shouldOverrideUrlLoading = shouldOverrideUrlLoading
        self.variableComment = variableComment
        self.lastUpdateTime = lastUpdateTime
        self.customOrder = customOrder
    }

    var loginBookSource: LegadoBookSource {
        LegadoBookSource(
            bookSourceUrl: sourceUrl,
            bookSourceName: sourceName,
            bookSourceGroup: sourceGroup,
            bookSourceType: SourceScalar.int(0),
            bookUrlPattern: nil,
            customOrder: customOrder.map { SourceScalar.int($0) },
            enabled: SourceScalar.bool(enabled ?? true),
            enabledExplore: nil,
            enabledCookieJar: SourceScalar.bool(enabledCookieJar ?? true),
            concurrentRate: concurrentRate,
            jsLib: jsLib,
            header: header,
            loginUrl: loginUrl,
            loginUi: loginUi,
            loginCheckJs: loginCheckJs,
            coverDecodeJs: coverDecodeJs,
            bookSourceComment: sourceComment,
            variableComment: variableComment,
            lastUpdateTime: lastUpdateTime.map { SourceScalar.int(Int($0)) },
            respondTime: nil,
            weight: nil,
            exploreUrl: nil,
            exploreScreen: nil,
            ruleExplore: nil,
            searchUrl: sourceUrl,
            ruleSearch: nil,
            ruleBookInfo: nil,
            ruleToc: nil,
            ruleContent: nil
        )
    }
}

struct LegadoRSSRuleLoadResult {
    let feedInfo: LegadoRSSFeedInfo
    let nextPageURL: String?
}

enum LegadoRSSRuleEngineError: LocalizedError {
    case invalidURL(String)
    case invalidResponse
    case noArticles
    case sourceDisabled(String)
    case loginRequired(String?)
    case filteredByContentRule(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let value):
            return "RSS 规则源地址无效：\(value)"
        case .invalidResponse:
            return "RSS 规则源没有返回有效 HTTP 响应。"
        case .noArticles:
            return "RSS 规则源未解析到条目。"
        case .sourceDisabled(let name):
            return "RSS 规则源已停用：\(name)。"
        case .loginRequired(let loginURL):
            if let loginURL, !loginURL.isEmpty {
                return "RSS 规则源需要登录：\(loginURL)"
            }
            return "RSS 规则源需要登录。"
        case .filteredByContentRule(let url):
            return "RSS 正文地址被白名单/黑名单规则拦截：\(url)"
        }
    }
}

struct LegadoRSSRuleEngine {
    var session: URLSession = .shared
    let analyzer: LegadoRuleAnalyzer
    let urlNormalizer = URLNormalizer()

    func loadArticles(
        source: LegadoRSSRuleSource,
        page: Int = 1,
        startURL: String? = nil
    ) async throws -> LegadoRSSRuleLoadResult {
        guard source.enabled != false else {
            throw LegadoRSSRuleEngineError.sourceDisabled(source.sourceName.nonEmpty ?? source.sourceUrl)
        }
        let rawTargetURL = startURL?.nonEmpty ?? source.sortUrl?.nonEmpty ?? source.sourceUrl
        let targetURL = Self.applyPage(rawTargetURL, page: page)
        let response = try await loadText(urlString: targetURL, source: source)
        try validateLoginIfNeeded(source: source, response: response, actionID: "rssLoginCheck")
        if source.ruleArticles?.nonEmpty == nil {
            let parsed = try LegadoRSSAdapter.parse(xmlData: Data(response.text.utf8))
            return LegadoRSSRuleLoadResult(feedInfo: parsed, nextPageURL: nil)
        }

        let params = runtimeParams(source: source, baseURL: response.finalURL, page: page, extras: ["actionID": "rssArticles"])
        var ruleArticles = source.ruleArticles
        var shouldReverse = false
        if let raw = ruleArticles?.nonEmpty, raw.hasPrefix("-") {
            shouldReverse = true
            ruleArticles = String(raw.dropFirst())
        }
        let nodes = try analyzer.nodes(
            rule: ruleArticles,
            content: response.text,
            baseURL: response.finalURL,
            params: params
        )
        let nextPageURL = try resolveNextPageURL(source: source, response: response, params: params)
        var entries = try nodes.enumerated().compactMap { index, node -> LegadoRSSEntry? in
            let title = try analyzer.string(rule: source.ruleTitle, node: node, params: params)
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let link = try analyzer.string(rule: source.ruleLink, node: node, params: params, isURL: true)
            let rawImage = try analyzer.string(rule: source.ruleImage, node: node, params: params, isURL: true)
            let image = try decodeCoverIfNeeded(rawImage, source: source, params: params)
            let description = try analyzer.string(rule: source.ruleDescription, node: node, params: params, preferHTML: true)
            let pubDateText = try analyzer.string(rule: source.rulePubDate, node: node, params: params)
            let id = link.nonEmpty ?? "\(source.sourceUrl)::\(index)::\(title)"
            return LegadoRSSEntry(
                id: id,
                title: title,
                link: link.nonEmpty,
                description: description.nonEmpty,
                content: nil,
                pubDate: LegadoRSSRuleEngine.parseDate(pubDateText),
                imageURL: image.nonEmpty,
                enclosureURL: nil,
                enclosureType: nil,
                author: nil,
                categories: source.sourceGroup?.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? [],
                kind: .article
            )
        }
        if shouldReverse {
            entries.reverse()
        }
        guard !entries.isEmpty else { throw LegadoRSSRuleEngineError.noArticles }
        return LegadoRSSRuleLoadResult(
            feedInfo: LegadoRSSFeedInfo(
                title: source.sourceName.nonEmpty ?? source.sourceUrl,
                description: source.sourceComment,
                link: source.sourceUrl,
                imageURL: source.sourceIcon,
                lastBuildDate: Date(),
                entries: entries
            ),
            nextPageURL: nextPageURL
        )
    }

    func loadContent(article: RSSArticleRecord, source: LegadoRSSRuleSource) async throws -> String {
        guard let link = article.link?.nonEmpty ?? source.sourceUrl.nonEmpty else {
            throw LegadoRSSRuleEngineError.invalidURL(article.link ?? source.sourceUrl)
        }
        guard contentURLIsAllowed(link, source: source) else {
            throw LegadoRSSRuleEngineError.filteredByContentRule(link)
        }
        let response = try await loadText(urlString: link, source: source)
        try validateLoginIfNeeded(source: source, response: response, actionID: "rssContentLoginCheck")
        guard let ruleContent = source.ruleContent?.nonEmpty else {
            return decorateContent(response.text, source: source)
        }
        let params = runtimeParams(
            source: source,
            baseURL: response.finalURL,
            page: 1,
            extras: [
                "actionID": "rssContent",
                "article": [
                    "title": article.title,
                    "link": article.link ?? "",
                    "description": article.summary ?? ""
                ],
                "rssArticle": [
                    "title": article.title,
                    "link": article.link ?? "",
                    "description": article.summary ?? ""
                ]
            ]
        )
        let root = LegadoRuleNode(value: response.text, baseURL: response.finalURL)
        let content = try analyzer.string(rule: ruleContent, node: root, params: params, preferHTML: true)
        return decorateContent(content, source: source)
    }

    private func resolveNextPageURL(
        source: LegadoRSSRuleSource,
        response: RSSRuleLoadedText,
        params: LegadoRuntimeParams
    ) throws -> String? {
        guard let rule = source.ruleNextPage?.nonEmpty else { return nil }
        if rule.uppercased() == "PAGE" {
            return source.sortUrl?.nonEmpty ?? source.sourceUrl
        }
        let root = LegadoRuleNode(value: response.text, baseURL: response.finalURL)
        let value = try analyzer.string(rule: rule, node: root, params: params, isURL: true)
        return value.nonEmpty
    }

    private func loadText(urlString: String, source: LegadoRSSRuleSource) async throws -> RSSRuleLoadedText {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw LegadoRSSRuleEngineError.invalidURL(urlString)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        for (field, value) in headerMap(from: source.header) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        if source.enabledCookieJar != false,
           let cookieHeader = RSSRuleCookieStore.cookieHeader(for: source.sourceUrl, requestURL: url) {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LegadoRSSRuleEngineError.invalidResponse
        }
        if source.enabledCookieJar != false {
            RSSRuleCookieStore.store(response: http, dataURL: url, sourceURL: source.sourceUrl)
        }
        let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))))
            ?? ""
        return RSSRuleLoadedText(text: text, finalURL: http.url?.absoluteString ?? url.absoluteString)
    }

    private func validateLoginIfNeeded(source: LegadoRSSRuleSource, response: RSSRuleLoadedText, actionID: String) throws {
        guard let js = source.loginCheckJs?.nonEmpty, source.enableJs != false else { return }
        let params = runtimeParams(source: source, baseURL: response.finalURL, page: 1, extras: ["actionID": actionID])
        let value = try analyzer.evaluateLegadoJS(script: js, result: response.text, params: params)
        let text = String(describing: value).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["", "false", "0", "null", "undefined"].contains(text) {
            throw LegadoRSSRuleEngineError.loginRequired(source.loginUrl?.nonEmpty ?? source.loginUi?.nonEmpty)
        }
    }

    private func decodeCoverIfNeeded(_ image: String, source: LegadoRSSRuleSource, params: LegadoRuntimeParams) throws -> String {
        guard let js = source.coverDecodeJs?.nonEmpty, source.enableJs != false, image.nonEmpty != nil else {
            return image
        }
        let value = try analyzer.evaluateLegadoJS(script: js, result: image, params: params)
        return String(describing: value).nonEmpty ?? image
    }

    private func decorateContent(_ content: String, source: LegadoRSSRuleSource) -> String {
        if let style = source.style?.nonEmpty {
            return """
            <style>
            \(style)
            </style>
            \(content)
            """
        }
        if content.range(of: "<style\\b", options: [.regularExpression, .caseInsensitive]) != nil {
            return content
        }
        return """
        <style>
        img{max-width:100% !important; width:auto; height:auto;}
        video{object-fit:fill; max-width:100% !important; width:auto; height:auto;}
        body{word-wrap:break-word; height:auto; max-width:100%; width:auto; font: -apple-system-body;}
        </style>
        \(content)
        """
    }

    private func contentURLIsAllowed(_ url: String, source: LegadoRSSRuleSource) -> Bool {
        if matchesAny(url, rawRules: source.contentBlacklist) {
            return false
        }
        guard let whitelist = source.contentWhitelist?.nonEmpty else {
            return true
        }
        return matchesAny(url, rawRules: whitelist)
    }

    private func matchesAny(_ url: String, rawRules: String?) -> Bool {
        guard let rawRules = rawRules?.nonEmpty else { return false }
        return rawRules
            .split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .contains { rule in
                if url.hasPrefix(rule) {
                    return true
                }
                return url.range(of: rule, options: .regularExpression) != nil
            }
    }

    private func runtimeParams(
        source: LegadoRSSRuleSource,
        baseURL: String,
        page: Int,
        extras: [String: Any]
    ) -> LegadoRuntimeParams {
        LegadoRuntimeParams(
            key: nil,
            page: page,
            baseURL: baseURL,
            book: [:],
            chapter: [:],
            filters: [:],
            source: pseudoBookSource(from: source),
            extras: extras
        )
    }

    private func pseudoBookSource(from source: LegadoRSSRuleSource) -> LegadoBookSource {
        LegadoBookSource(
            bookSourceUrl: source.sourceUrl,
            bookSourceName: source.sourceName,
            bookSourceGroup: source.sourceGroup,
            bookSourceType: SourceScalar.int(0),
            bookUrlPattern: nil,
            customOrder: source.customOrder.map { SourceScalar.int($0) },
            enabled: SourceScalar.bool(source.enabled ?? true),
            enabledExplore: nil,
            enabledCookieJar: SourceScalar.bool(source.enabledCookieJar ?? true),
            concurrentRate: source.concurrentRate,
            jsLib: source.jsLib,
            header: source.header,
            loginUrl: source.loginUrl,
            loginUi: source.loginUi,
            loginCheckJs: source.loginCheckJs,
            coverDecodeJs: source.coverDecodeJs,
            bookSourceComment: source.sourceComment,
            variableComment: source.variableComment,
            lastUpdateTime: source.lastUpdateTime.map { SourceScalar.int(Int($0)) },
            respondTime: nil,
            weight: nil,
            exploreUrl: nil,
            exploreScreen: nil,
            ruleExplore: nil,
            searchUrl: nil,
            ruleSearch: nil,
            ruleBookInfo: nil,
            ruleToc: nil,
            ruleContent: nil
        )
    }

    private func headerMap(from raw: String?) -> [String: String] {
        guard let raw = raw?.nonEmpty else { return [:] }
        if let data = raw.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return object.reduce(into: [String: String]()) { partial, entry in
                partial[entry.key] = String(describing: entry.value)
            }
        }
        return raw
            .components(separatedBy: .newlines)
            .reduce(into: [String: String]()) { partial, line in
                let parts = line.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { return }
                partial[parts[0].trimmingCharacters(in: .whitespaces)] = parts[1].trimmingCharacters(in: .whitespaces)
            }
    }

    static func parseDate(_ value: String) -> Date? {
        guard let raw = value.nonEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: raw) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for pattern in ["EEE, dd MMM yyyy HH:mm:ss zzz", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"] {
            formatter.dateFormat = pattern
            if let date = formatter.date(from: raw) { return date }
        }
        return nil
    }

    private static func applyPage(_ url: String, page: Int) -> String {
        let value = String(max(page, 1))
        return url
            .replacingOccurrences(of: "{{page}}", with: value)
            .replacingOccurrences(of: "{page}", with: value)
            .replacingOccurrences(of: "<page>", with: value)
            .replacingOccurrences(of: "%page%", with: value)
    }
}

private struct RSSRuleLoadedText {
    let text: String
    let finalURL: String
}

private enum RSSRuleCookieStore {
    private static let key = "rss.rule.cookies"

    static func cookieHeader(for sourceURL: String, requestURL: URL) -> String? {
        let cookies = load()[sourceURL] ?? []
        let now = Date()
        return cookies.compactMap { stored in
            guard stored.matches(url: requestURL, now: now) else { return nil }
            return "\(stored.name)=\(stored.value)"
        }
        .joined(separator: "; ")
        .nonEmpty
    }

    static func store(response: HTTPURLResponse, dataURL: URL, sourceURL: String) {
        let headerFields = response.allHeaderFields.reduce(into: [String: String]()) { partial, entry in
            guard let key = entry.key as? String else { return }
            partial[key] = String(describing: entry.value)
        }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: dataURL)
        guard !cookies.isEmpty else { return }
        var all = load()
        var bucket = all[sourceURL] ?? []
        for cookie in cookies {
            let stored = StoredRSSCookie(cookie: cookie, fallbackURL: dataURL)
            bucket.removeAll { $0.name == stored.name && $0.domain == stored.domain && $0.path == stored.path }
            bucket.append(stored)
        }
        all[sourceURL] = bucket
        save(all)
    }

    private static func load() -> [String: [StoredRSSCookie]] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let value = try? JSONDecoder().decode([String: [StoredRSSCookie]].self, from: data) else {
            return [:]
        }
        return value
    }

    private static func save(_ value: [String: [StoredRSSCookie]]) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

private struct StoredRSSCookie: Codable, Hashable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let expiresAt: Date?

    init(cookie: HTTPCookie, fallbackURL: URL) {
        name = cookie.name
        value = cookie.value
        domain = cookie.domain.isEmpty ? (fallbackURL.host ?? "") : cookie.domain
        path = cookie.path.isEmpty ? "/" : cookie.path
        expiresAt = cookie.expiresDate
    }

    func matches(url: URL, now: Date) -> Bool {
        if let expiresAt, expiresAt < now {
            return false
        }
        guard let host = url.host?.lowercased(), !domain.isEmpty else {
            return false
        }
        let normalizedDomain = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let domainMatches = host == normalizedDomain || host.hasSuffix(".\(normalizedDomain)")
        return domainMatches && url.path.hasPrefix(path)
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
