//
//  LegadoAnalyzeURLRuntime.swift
//  mtsk
//
//  Created by Codex on 2026/4/24.
//

import Foundation
import CoreFoundation
import Darwin

struct LegadoScriptEvaluator {
    let evaluate: (_ script: String, _ result: Any?, _ params: LegadoRuntimeParams) throws -> Any
    let executionContext: LegadoJavaExecutionContext

    init(
        executionContext: LegadoJavaExecutionContext = .analyzeRule,
        evaluate: @escaping (_ script: String, _ result: Any?, _ params: LegadoRuntimeParams) throws -> Any
    ) {
        self.executionContext = executionContext
        self.evaluate = evaluate
    }
}

struct LegadoAnalyzeURLRuntime {
    private let urlNormalizer: URLNormalizer
    private let scriptEvaluator: LegadoScriptEvaluator
    private let headerScriptEvaluator: LegadoScriptEvaluator
    private let cookieManager: CookieManager

    // MARK: - Static compiled regex
    private static let pageVariantRegex = try! NSRegularExpression(pattern: #"<([^<>]+)>"#)
    private static let requestJSRegex = try! NSRegularExpression(pattern: #"<js>([\s\S]*?)</js>|@js:([\s\S]*)"#, options: [.caseInsensitive])
    private static let inlineJSRegex = try! NSRegularExpression(pattern: #"\{\{([\s\S]*?)\}\}"#)

    init(
        urlNormalizer: URLNormalizer,
        scriptEvaluator: LegadoScriptEvaluator,
        headerScriptEvaluator: LegadoScriptEvaluator? = nil,
        cookieManager: CookieManager = .shared
    ) {
        self.urlNormalizer = urlNormalizer
        self.scriptEvaluator = scriptEvaluator
        self.headerScriptEvaluator = headerScriptEvaluator ?? scriptEvaluator
        self.cookieManager = cookieManager
    }

    func build(
        ruleURL rawRuleURL: String?,
        context: LegadoActionContext,
        extraHeaders: [String: String] = [:],
        forcedWebJs: String? = nil,
        forcedSourceRegex: String? = nil,
        replaceSourceHeaders: Bool = false,
        defaultMethod: HTTPMethod = .get
    ) throws -> RequestDescriptor {
        try build(
            ruleURL: rawRuleURL,
            source: context.source,
            baseURL: context.baseURL,
            params: context.runtimeParams,
            resultURL: context.resultURL,
            extraHeaders: extraHeaders,
            forcedWebJs: forcedWebJs,
            forcedSourceRegex: forcedSourceRegex,
            replaceSourceHeaders: replaceSourceHeaders,
            debugStage: context.actionID,
            defaultMethod: defaultMethod
        )
    }

    func build(
        ruleURL rawRuleURL: String?,
        source: LegadoBookSource,
        baseURL: String,
        params: LegadoRuntimeParams,
        resultURL: String?,
        extraHeaders: [String: String] = [:],
        forcedWebJs: String? = nil,
        forcedSourceRegex: String? = nil,
        replaceSourceHeaders: Bool = false,
        debugStage: String? = nil,
        defaultMethod: HTTPMethod = .get
    ) throws -> RequestDescriptor {
        let effectiveSource = runtimeSource(source, params: params)
        let fallbackURL = sanitizedLegacyMultilineURL(resultURL, preserveJavaScript: false)
        var ruleURL = sanitizedLegacyMultilineURL(rawRuleURL, preserveJavaScript: true) ?? ""
        if ruleURL.isEmpty {
            guard let fallbackURL, !fallbackURL.isEmpty else {
                throw ReaderError.invalidRequestInfo
            }
            ruleURL = fallbackURL
        }

        if isJavaScriptRequestRule(ruleURL) {
            let output = try scriptEvaluator.evaluate(ruleURL, fallbackURL ?? "", params)
            if let text = output as? String {
                let expanded = try prepareResolvedRuleURL(text, params: params, resultURL: fallbackURL)
                return try descriptor(
                    fromRuleURL: expanded,
                    source: effectiveSource,
                    baseURL: baseURL,
                    params: params,
                    baseHeaders: try mergedHeaders(
                        source: effectiveSource,
                        extraHeaders: extraHeaders,
                        params: params,
                        replaceSourceHeaders: replaceSourceHeaders
                    ),
                    forcedWebJs: forcedWebJs,
                    forcedSourceRegex: forcedSourceRegex,
                    debugStage: debugStage,
                    defaultMethod: defaultMethod
                )
            }
            return try descriptor(
                from: output,
                source: effectiveSource,
                baseURL: baseURL,
                params: params,
                resultURL: fallbackURL,
                baseHeaders: try mergedHeaders(
                    source: effectiveSource,
                    extraHeaders: extraHeaders,
                    params: params,
                    replaceSourceHeaders: replaceSourceHeaders
                ),
                forcedWebJs: forcedWebJs,
                forcedSourceRegex: forcedSourceRegex,
                debugStage: debugStage,
                defaultMethod: defaultMethod
            )
        }

        ruleURL = try prepareResolvedRuleURL(ruleURL, params: params, resultURL: fallbackURL)

        return try descriptor(
            fromRuleURL: ruleURL,
            source: effectiveSource,
            baseURL: baseURL,
            params: params,
            baseHeaders: try mergedHeaders(
                source: effectiveSource,
                extraHeaders: extraHeaders,
                params: params,
                replaceSourceHeaders: replaceSourceHeaders
            ),
            forcedWebJs: forcedWebJs,
            forcedSourceRegex: forcedSourceRegex,
            debugStage: debugStage,
            defaultMethod: defaultMethod
        )
    }

    private func descriptor(
        fromRuleURL ruleURL: String,
        source: LegadoBookSource,
        baseURL: String,
        params: LegadoRuntimeParams,
        baseHeaders: [String: String],
        forcedWebJs: String?,
        forcedSourceRegex: String?,
        debugStage: String?,
        defaultMethod: HTTPMethod
    ) throws -> RequestDescriptor {
        let (urlPart, optionObject) = splitURLOptions(ruleURL)
        let initialURLSyntax = normalizeLegadoURLSyntax(urlPart)
        guard !LegadoSourceActionRunner.isUnresolvedExploreMenu(initialURLSyntax.url) else {
            throw ReaderError.invalidSource("发现菜单未解析为具体分类 URL")
        }
        var resolvedURL = try resolvedRequestURL(initialURLSyntax.url, baseURL: baseURL, sourceURL: source.bookSourceUrl)

        var headers = baseHeaders
        var proxy = takeProxyHeader(from: &headers)
        var method = initialURLSyntax.method ?? defaultMethod
        var queryItems: [String: String] = [:]
        var bodyParams: [String: String] = [:]
        var bodyData: Data?
        var charset: String?
        var retryCount: Int?
        var sourceRegex: String?
        var overrideURLRegex: String?
        var webJs = forcedWebJs
        var useWebView = false
        var webViewDelay: TimeInterval = 0
        var webViewSkipUrls: [String] = []
        var webViewSkipUrlsUnless: [String] = []
        var webViewFinishOnCommit = false
        var forbidCookie = false
        var forbidCache = false
        var allowsInsecureSSL = false
        var cacheTime: TimeInterval?
        var uploadType: String?
        var uploadServerID: Int?
        var uploadOrigin: String?
        var multipartBodyParams: [String: String] = [:]
        var multipartFileFields: [MultipartFileDescriptor] = []
        var multipartFileRequestFields: [String] = []
        var binaryResponseMode = false
        var timeout: TimeInterval?
        var followRedirects: Bool?
        var bodyJs: String?
        var dnsIp: String?

        if let optionObject {
            if let js = stringValue(optionObject["js"]).nonBlank {
                let output = try scriptEvaluator.evaluate(js, resolvedURL, params)
                let candidate = stringValue(output)
                if !candidate.isEmpty {
                    let candidateSyntax = normalizeLegadoURLSyntax(candidate)
                    if let candidateMethod = candidateSyntax.method {
                        method = candidateMethod
                    }
                    resolvedURL = try resolvedRequestURL(candidateSyntax.url, baseURL: baseURL, sourceURL: source.bookSourceUrl)
                }
            }

            charset = stringValue(optionObject["charset"]).nonBlank
            retryCount = intValue(optionObject["retry"])
            // UrlOption.type 同时被部分书源用作二进制响应模式和 multipart Content-Type。
            // 含有 "/" 的值按 Content-Type 处理，避免把普通文本响应误转为 hex。
            let rawType = stringValue(optionObject["type"]).nonBlank ?? ""
            binaryResponseMode = isBinaryResponseType(rawType)
            uploadServerID = intValue(optionObject["serverID"])
            uploadOrigin = stringValue(optionObject["origin"]).nonBlank
            if let optionMethod = httpMethodValue(optionObject["method"] ?? optionObject["Method"]) {
                method = optionMethod
            }
            if boolValue(optionObject["POST"]) == true {
                method = .post
            }
            if let optionHeaders = optionObject["headers"] ?? optionObject["header"] ?? optionObject["httpHeaders"] {
                headers.merge(dictionaryToStrings(optionHeaders)) { _, new in new }
            }
            // Android AnalyzeUrl treats `proxy` as a source/request option,
            // not as an HTTP header.  Remove the pseudo-header before the
            // request reaches URLSession while preserving it as transport
            // configuration.
            if let sourceProxy = takeProxyHeader(from: &headers) {
                proxy = sourceProxy
            }
            headers = try resolveDynamicHeaders(headers, params: params, result: resolvedURL)
            let httpParams = dictionaryToStrings(optionObject["httpParams"])
            let bodyValue = optionObject["body"]
            if method == .post, isMultipartRequest(type: nil, body: bodyValue) {
                let multipart = multipartComponents(from: bodyValue, charset: charset)
                // ★ 仅在 multipart 场景下将 type 作为 Content-Type（Android AnalyzeUrl.upload 语义）
                uploadType = rawType.isEmpty ? nil : rawType
                multipartBodyParams = multipart.bodyParams.isEmpty ? httpParams : multipart.bodyParams
                multipartFileFields = multipart.fileFields
                multipartFileRequestFields = multipart.fileRequestFields
                bodyParams = multipartBodyParams
            } else if let body = stringValue(bodyValue).nonBlank, method == .post {
                // AnalyzeUrl analyzes a plain `key=value&...` body as form
                // fields when no explicit JSON/XML/content type is present.
                // Structured payloads and explicitly typed bodies remain raw.
                let bodyText = analyzedPostBody(body, charset: charset, headers: headers)
                bodyData = bodyText.data(using: stringEncoding(for: charset) ?? .utf8)
                applyDefaultContentType(body: bodyText, charset: charset, headers: &headers)
            } else if method == .post, !httpParams.isEmpty {
                // ★ 对标 Android encodeParams(fieldsTxt, charset, isQuery=false)
                // 区分 charset=null(检测已编码) / "escape"(escape编码) / 具体字符集
                let encodedBody = encodeFormParams(httpParams, charset: charset)
                bodyData = encodedBody.data(using: stringEncoding(for: charset) ?? .utf8)
                bodyParams = httpParams
                applyDefaultContentType(body: encodedBody, charset: charset, headers: &headers)
            } else if method == .get, !httpParams.isEmpty {
                // ★ t8 对齐：GET query 参数走 LegadoParamEncoder.encode(isQuery:true)
                //
                // Android 调用链：
                //   AnalyzeUrl.analyzeQuery(url) → encodeParams(fieldsTxt, charset, isQuery=true)
                //   → queryEncoder.encode()（保留 query 特殊字符，检测已编码）
                let encodedQuery = encodeQueryParams(httpParams, charset: charset)
                // 将编码后的 query 字符串拼接到 URL（而非使用 queryItems 自动编码）
                if !encodedQuery.isEmpty {
                    resolvedURL = appendQuery(encodedQuery, to: resolvedURL)
                }
                queryItems = [:] // 已手动编码并拼接到 URL，queryItems 留空避免重复编码
            }
            sourceRegex = stringValue(optionObject["sourceRegex"]).nonBlank ?? sourceRegex
            overrideURLRegex = stringValue(optionObject["overrideUrlRegex"] ?? optionObject["overrideURLRegex"]).nonBlank ?? overrideURLRegex
            webJs = stringValue(optionObject["webJs"] ?? optionObject["webJS"] ?? optionObject["webViewJs"]).nonBlank ?? webJs
            useWebView = androidUseWebView(optionObject["webView"] ?? optionObject["useWebView"])
            webViewSkipUrls = stringArray(optionObject["webViewSkipUrls"] ?? optionObject["webViewSkipUrl"])
            webViewSkipUrlsUnless = stringArray(optionObject["webViewSkipUrlsUnless"] ?? optionObject["webViewSkipUrlUnless"])
            webViewFinishOnCommit = boolValue(optionObject["webViewFinishOnCommit"]) ?? webViewFinishOnCommit
            if let delayMilliseconds = timeIntervalValue(optionObject["webViewDelayTime"]) {
                webViewDelay = max(delayMilliseconds, 0) / 1000
            } else {
                webViewDelay = timeIntervalValue(optionObject["webViewJsDelay"]) ?? webViewDelay
            }
            forbidCookie = boolValue(optionObject["forbidCookie"]) ?? forbidCookie
            forbidCache = boolValue(optionObject["forbidCache"]) ?? forbidCache
            allowsInsecureSSL = boolValue(optionObject["forbidCert"] ?? optionObject["ignoreCert"] ?? optionObject["allowInsecureSSL"]) ?? allowsInsecureSSL
            cacheTime = timeIntervalValue(optionObject["cacheTime"]) ?? cacheTime
            if let proxyStr = stringValue(optionObject["proxy"]).nonBlank {
                proxy = ProxyConfig(url: proxyStr)
            }
            if let optionProxy = takeProxyHeader(from: &headers) {
                proxy = optionProxy
            }
            if let timeoutMillis = Self.parseRequestTimeoutMillis(optionObject["timeout"]) {
                timeout = Double(timeoutMillis) / 1000.0
            }
            if let redirects = Self.parseBooleanOption(optionObject["followRedirects"]) {
                followRedirects = redirects
            }
            bodyJs = stringValue(optionObject["bodyJs"]).nonBlank
            if let rawDnsIp = stringValue(optionObject["dnsIp"] ?? optionObject["resolveIp"]).nonBlank {
                let trimmed = rawDnsIp.trimmingCharacters(in: .whitespacesAndNewlines)
                _ = try Self.parseDnsIpAddresses(trimmed)
                try Self.validateDnsIpProxyCompatibility(proxy: proxy, dnsIp: trimmed)
                dnsIp = trimmed
            }
        }

        // 聚合源的 data 桥地址（书山聚合、大灰狼聚合等）靠 URL 选项里的 type 让响应按字节
        // 返回十六进制串，详情/目录脚本再用 hexDecodeToString(result) 还原 JSON。从书架、历史
        // 等入口重新请求时只剩去掉选项的展示地址，type 丢失后响应变成普通文本，脚本对空串
        // JSON.parse 会抛 Unexpected EOF。规则本身明确需要十六进制响应时，补回二进制响应模式。
        if !binaryResponseMode,
           resolvedURL.lowercased().hasPrefix("data:"),
           Self.sourceRulesDecodeHexResponse(source) {
            binaryResponseMode = true
        }

        // Android AnalyzeUrl selects BackstageWebView only from the URL option
        // `webView`. ContentRule.webJs/sourceRegex reach that WebView through
        // getStrResponseAwait(jsStr:sourceRegex:) and are ignored for plain
        // HTTP, so neither may switch the request to WebView or filter an
        // HTTP response here.
        if useWebView {
            sourceRegex = sourceRegex ?? forcedSourceRegex
        }

        // ★ 对标 Android AnalyzeUrl.upload()：从注册表解析 fileRequest 占位符
        let resolvedFileUploadContext = FileUploadRegistry.shared.resolveAll(for: multipartFileRequestFields)

        return RequestDescriptor(
            url: resolvedURL,
            method: method,
            headers: headers,
            queryItems: queryItems,
            bodyParams: bodyParams,
            bodyData: bodyData,
            uploadType: uploadType,
            uploadServerID: uploadServerID,
            uploadOrigin: uploadOrigin,
            binaryResponseMode: binaryResponseMode,
            fileUploadContext: resolvedFileUploadContext,
            multipartBodyParams: multipartBodyParams,
            multipartFileFields: multipartFileFields,
            multipartFileRequestFields: multipartFileRequestFields,
            charset: charset,
            retryCount: retryCount,
            forbidCookie: forbidCookie,
            forbidCache: forbidCache,
            allowsInsecureSSL: allowsInsecureSSL,
            cacheTime: cacheTime,
            sourceRegex: sourceRegex,
            useWebView: useWebView,
            webViewJs: webJs,
            webViewJsDelay: webViewDelay,
            webViewSkipUrls: webViewSkipUrls,
            webViewSkipUrlsUnless: webViewSkipUrlsUnless,
            webViewFinishOnCommit: webViewFinishOnCommit,
            overrideURLRegex: overrideURLRegex,
            sourceConcurrencyKey: source.bookSourceUrl,
            concurrentRate: source.concurrentRate,
            debugStage: debugStage,
            proxy: proxy,
            timeout: timeout,
            followRedirects: followRedirects,
            bodyJs: bodyJs,
            dnsIp: dnsIp
        )
    }

    private func resolvedRuleURL(_ path: String, baseURL: String, sourceURL: String) -> String {
        if let rawCollectionQueryURL = rawRelativeCollectionQueryURL(baseURL: baseURL, path: path) {
            return rawCollectionQueryURL
        }
        let resolved = urlNormalizer.absoluteURL(base: baseURL, path: path) ?? path
        if isAbsoluteURL(resolved) {
            return resolved
        }
        if let rawCollectionQueryURL = rawRelativeCollectionQueryURL(baseURL: sourceURL, path: path) {
            return rawCollectionQueryURL
        }
        let fallback = urlNormalizer.absoluteURL(base: sourceURL, path: path) ?? resolved
        return fallback
    }

    private func rawRelativeCollectionQueryURL(baseURL: String, path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/"),
              let queryIndex = trimmed.firstIndex(of: "?") else {
            return nil
        }
        let query = trimmed[trimmed.index(after: queryIndex)...]
        guard query.contains("[") || query.contains("]") || query.contains("{") || query.contains("}") else {
            return nil
        }
        guard let components = URLComponents(string: baseURL),
              let scheme = components.scheme,
              let host = components.host else {
            return nil
        }
        var authority = "\(scheme)://\(host)"
        if let port = components.port {
            authority += ":\(port)"
        }
        return authority + trimmed
    }

    private struct LegadoURLSyntax {
        let url: String
        let method: HTTPMethod?
    }

    private func normalizeLegadoURLSyntax(_ raw: String) -> LegadoURLSyntax {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let marker = legadoMethodMarker(in: trimmed) else {
            return LegadoURLSyntax(url: trimmed, method: nil)
        }
        let url = trimmed[marker.range.upperBound...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return LegadoURLSyntax(url: String(url), method: marker.method)
    }

    private func legadoMethodMarker(in raw: String) -> (range: Range<String.Index>, method: HTTPMethod)? {
        let markers: [(token: String, method: HTTPMethod)] = [
            ("@post:", .post),
            ("@get:", .get)
        ]
        var best: (range: Range<String.Index>, method: HTTPMethod)?
        for marker in markers {
            var searchStart = raw.startIndex
            while searchStart < raw.endIndex,
                  let range = raw.range(of: marker.token, options: [.caseInsensitive], range: searchStart..<raw.endIndex) {
                let prefix = raw[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                let tail = raw[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty, prefix.isEmpty || !looksLikeAbsoluteURL(prefix) {
                    if best == nil || range.lowerBound < best!.range.lowerBound {
                        best = (range, marker.method)
                    }
                    break
                }
                searchStart = range.upperBound
            }
        }
        return best
    }

    private func looksLikeAbsoluteURL(_ value: String) -> Bool {
        let lowered = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lowered.hasPrefix("http://")
            || lowered.hasPrefix("https://")
            || lowered.hasPrefix("file://")
            || lowered.hasPrefix("data:")
    }

    private func isAbsoluteURL(_ value: String) -> Bool {
        // iOS 15/16 reject raw CJK/space where 17+ encodes it (see URL(sourceString:)).
        guard let scheme = URLComponents(sourceString: value)?.scheme?.lowercased() else {
            return false
        }
        return scheme == "http" || scheme == "https" || scheme == "file" || scheme == "data"
    }

    private func resolvedRequestURL(_ path: String, baseURL: String, sourceURL: String) throws -> String {
        let resolved = resolvedRuleURL(path, baseURL: baseURL, sourceURL: sourceURL)
        guard isAbsoluteURL(resolved) else {
            throw ReaderError.invalidRequestInfo
        }
        return resolved
    }

    private func appendQuery(_ encodedQuery: String, to rawURL: String) -> String {
        guard !encodedQuery.isEmpty else { return rawURL }
        let fragmentStart = rawURL.firstIndex(of: "#")
        let querylessURL = fragmentStart.map { String(rawURL[..<$0]) } ?? rawURL
        let fragment = fragmentStart.map { String(rawURL[$0...]) } ?? ""
        guard let queryStart = querylessURL.firstIndex(of: "?") else {
            return "\(querylessURL)?\(encodedQuery)\(fragment)"
        }
        let existingQuery = String(querylessURL[querylessURL.index(after: queryStart)...])
        let separator = existingQuery.isEmpty || existingQuery.hasSuffix("&") ? "" : "&"
        return "\(querylessURL[..<queryStart])?\(existingQuery)\(separator)\(encodedQuery)\(fragment)"
    }

    private func descriptor(
        from output: Any,
        source: LegadoBookSource,
        baseURL: String,
        params: LegadoRuntimeParams,
        resultURL: String?,
        baseHeaders: [String: String],
        forcedWebJs: String?,
        forcedSourceRegex: String?,
        debugStage: String?,
        defaultMethod: HTTPMethod
    ) throws -> RequestDescriptor {
        if let text = output as? String {
            let expanded = try prepareResolvedRuleURL(text, params: params, resultURL: resultURL)
            return try descriptor(
                fromRuleURL: expanded,
                source: source,
                baseURL: baseURL,
                params: params,
                baseHeaders: baseHeaders,
                forcedWebJs: forcedWebJs,
                forcedSourceRegex: forcedSourceRegex,
                debugStage: debugStage,
                defaultMethod: defaultMethod
            )
        }

        guard let object = output as? [String: Any] ?? (output as? NSDictionary as? [String: Any]) else {
            throw ReaderError.invalidRequestInfo
        }
        let url = requestURL(from: object).nonBlank ?? ""
        guard !url.isEmpty else {
            throw ReaderError.invalidRequestInfo
        }
        let urlSyntax = normalizeLegadoURLSyntax(url)
        var headers = baseHeaders
        var proxy = takeProxyHeader(from: &headers)
        headers.merge(requestHeaders(from: object)) { _, new in new }
        let bodyValue = object["body"]
        let body = stringValue(bodyValue).nonBlank
        let charset = stringValue(object["charset"]).nonBlank
        let retryCount = intValue(object["retry"])
        let rawType = stringValue(object["type"]).nonBlank ?? ""
        let binaryResponseMode = isBinaryResponseType(rawType)
        let uploadServerID = intValue(object["serverID"])
        let uploadOrigin = stringValue(object["origin"]).nonBlank
        var method = httpMethodValue(object["method"]) ?? urlSyntax.method ?? defaultMethod
        if boolValue(object["POST"]) == true {
            method = .post
        }
        let isPost = method == .post
        let httpParams = dictionaryToStrings(object["httpParams"])
        let multipart: (
            bodyParams: [String: String],
            fileFields: [MultipartFileDescriptor],
            fileRequestFields: [String]
        ) = isPost && isMultipartRequest(type: nil, body: bodyValue)
            ? multipartComponents(from: bodyValue, charset: charset)
            : (bodyParams: [:], fileFields: [], fileRequestFields: [])
        // ★ t3+t4 对齐：仅当真正有文件字段时才将 type 作为 multipart Content-Type
        let effectiveUploadType = (!multipart.fileFields.isEmpty || !multipart.fileRequestFields.isEmpty) ? rawType : nil
        let resolvedFileUploadContext = FileUploadRegistry.shared.resolveAll(for: multipart.fileRequestFields)
        let multipartBodyParams = multipart.bodyParams.isEmpty && isPost && effectiveUploadType != nil ? httpParams : multipart.bodyParams
        let bodyData: Data? = {
            guard isPost, multipart.fileFields.isEmpty, multipart.fileRequestFields.isEmpty, effectiveUploadType == nil else {
                return nil
            }
            if let body {
                let bodyText = analyzedPostBody(body, charset: charset, headers: headers)
                return bodyText.data(using: stringEncoding(for: charset) ?? .utf8)
            }
            if !httpParams.isEmpty {
                return encodeFormParams(httpParams, charset: charset).data(using: stringEncoding(for: charset) ?? .utf8)
            }
            return nil
        }()
        let analyzedBodyText = body.map { analyzedPostBody($0, charset: charset, headers: headers) }
            ?? (!httpParams.isEmpty ? encodeFormParams(httpParams, charset: charset) : nil)
        if isPost, effectiveUploadType == nil, let text = analyzedBodyText {
            applyDefaultContentType(body: text, charset: charset, headers: &headers)
        }

        if let proxyStr = stringValue(object["proxy"]).nonBlank {
            proxy = ProxyConfig(url: proxyStr)
        }
        if let requestProxy = takeProxyHeader(from: &headers) {
            proxy = requestProxy
        }
        // Same WebView selection as the URL-option path: only `webView`
        // switches to WebView; ContentRule.sourceRegex applies inside it.
        let useWebView = androidUseWebView(object["webView"] ?? object["useWebView"])
        var resolvedURL = try resolvedRequestURL(urlSyntax.url, baseURL: baseURL, sourceURL: source.bookSourceUrl)
        if !isPost, !httpParams.isEmpty {
            let encodedQuery = encodeQueryParams(httpParams, charset: charset)
            if !encodedQuery.isEmpty {
                resolvedURL = appendQuery(encodedQuery, to: resolvedURL)
            }
        }
        let timeout = Self.parseRequestTimeoutMillis(object["timeout"]).map { Double($0) / 1000.0 }
        let followRedirects = Self.parseBooleanOption(object["followRedirects"])
        let bodyJs = stringValue(object["bodyJs"]).nonBlank
        var dnsIp: String? = nil
        if let rawDnsIp = stringValue(object["dnsIp"] ?? object["resolveIp"]).nonBlank {
            let trimmed = rawDnsIp.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try Self.parseDnsIpAddresses(trimmed)
            try Self.validateDnsIpProxyCompatibility(proxy: proxy, dnsIp: trimmed)
            dnsIp = trimmed
        }

        return RequestDescriptor(
            url: resolvedURL,
            method: method,
            headers: headers,
            queryItems: [:],
            bodyParams: isPost ? (effectiveUploadType == nil ? httpParams : multipartBodyParams) : [:],
            bodyData: bodyData,
            uploadType: effectiveUploadType,
            uploadServerID: uploadServerID,
            uploadOrigin: uploadOrigin,
            binaryResponseMode: binaryResponseMode,
            fileUploadContext: resolvedFileUploadContext,
            multipartBodyParams: multipartBodyParams,
            multipartFileFields: multipart.fileFields,
            multipartFileRequestFields: multipart.fileRequestFields,
            charset: charset,
            retryCount: retryCount,
            forbidCookie: boolValue(object["forbidCookie"]) ?? false,
            forbidCache: boolValue(object["forbidCache"]) ?? false,
            allowsInsecureSSL: boolValue(object["forbidCert"] ?? object["ignoreCert"] ?? object["allowInsecureSSL"]) ?? false,
            cacheTime: timeIntervalValue(object["cacheTime"]),
            sourceRegex: stringValue(object["sourceRegex"]).nonBlank ?? (useWebView ? forcedSourceRegex : nil),
            useWebView: useWebView,
            webViewJs: stringValue(object["webJs"] ?? object["webJS"] ?? object["webViewJs"]).nonBlank ?? forcedWebJs,
            webViewJsDelay: {
                if let delayMilliseconds = timeIntervalValue(object["webViewDelayTime"]) {
                    return max(delayMilliseconds, 0) / 1000
                }
                return timeIntervalValue(object["webViewJsDelay"]) ?? 0
            }(),
            webViewSkipUrls: stringArray(object["webViewSkipUrls"] ?? object["webViewSkipUrl"]),
            webViewSkipUrlsUnless: stringArray(object["webViewSkipUrlsUnless"] ?? object["webViewSkipUrlUnless"]),
            webViewFinishOnCommit: boolValue(object["webViewFinishOnCommit"]) ?? false,
            overrideURLRegex: stringValue(object["overrideUrlRegex"] ?? object["overrideURLRegex"]).nonBlank,
            sourceConcurrencyKey: source.bookSourceUrl,
            concurrentRate: source.concurrentRate,
            debugStage: debugStage,
            proxy: proxy,
            timeout: timeout,
            followRedirects: followRedirects,
            bodyJs: bodyJs,
            dnsIp: dnsIp
        )
    }

    /// 判断是否为 multipart 请求
    ///
    /// ★ Android 对齐修正：
    /// 原实现：type 非空 → 直接返回 true（错误！普通 POST + type 会被误判为 multipart）
    /// 正确逻辑：仅当 body 中包含 fileRequest 占位符或真实文件字段时才是 multipart
    /// type 仅在 multipart 场景下作为 Content-Type 使用，不应作为 multipart 判定条件
    private func isMultipartRequest(type: String?, body: Any?) -> Bool {
        // type 不再作为 multipart 判定条件（t3 修复）
        // 二进制响应语义已通过 binaryResponseMode 独立处理
        return containsMultipartFileMarker(body)
    }

    private func isBinaryResponseType(_ rawType: String) -> Bool {
        let type = rawType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !type.isEmpty
    }

    /// 书源规则是否按十六进制读取响应体（`java.hexDecodeToString(result)` / `hexDecode(result)` 等）。
    /// 用于识别依赖 `type` 选项返回十六进制字节串的 data 桥书源。
    static func sourceRulesDecodeHexResponse(_ source: LegadoBookSource) -> Bool {
        var fields: [String?] = []
        if let rule = source.ruleBookInfo {
            fields += [
                rule.`init`, rule.name, rule.author, rule.intro, rule.kind, rule.lastChapter,
                rule.updateTime, rule.coverUrl, rule.tocUrl, rule.wordCount, rule.canReName,
                rule.downloadUrls
            ]
        }
        if let rule = source.ruleToc {
            fields += [
                rule.preUpdateJs, rule.chapterList, rule.chapterName, rule.chapterUrl, rule.formatJs,
                rule.isVolume, rule.isVip, rule.isPay, rule.updateTime, rule.nextTocUrl
            ]
        }
        if let rule = source.ruleContent {
            fields += [
                rule.content, rule.subContent, rule.callBackJs, rule.title, rule.nextContentUrl,
                rule.webJs, rule.sourceRegex, rule.replaceRegex, rule.imageStyle, rule.imageDecode,
                rule.payAction
            ]
        }
        return fields.compactMap { $0 }.contains { $0.contains("hexDecode") }
    }

    private func multipartComponents(
        from value: Any?,
        charset: String?
    ) -> (
        bodyParams: [String: String],
        fileFields: [MultipartFileDescriptor],
        fileRequestFields: [String]
    ) {
        let bodyMap = dictionaryValue(value)
        var bodyParams: [String: String] = [:]
        var fileFields: [MultipartFileDescriptor] = []
        var fileRequestFields: [String] = []

        for key in bodyMap.keys.sorted() {
            guard let rawValue = bodyMap[key] else { continue }
            if stringValue(rawValue).trimmingCharacters(in: .whitespacesAndNewlines) == "fileRequest" {
                fileRequestFields.append(key)
                continue
            }
            if let fileField = multipartFileDescriptor(fieldName: key, value: rawValue, charset: charset) {
                fileFields.append(fileField)
                continue
            }
            bodyParams[key] = stringValue(rawValue)
        }

        return (bodyParams, fileFields, fileRequestFields)
    }

    private func multipartFileDescriptor(
        fieldName: String,
        value: Any,
        charset: String?
    ) -> MultipartFileDescriptor? {
        let map = dictionaryValue(value)
        guard !map.isEmpty, map.keys.contains(where: { $0 == "file" || $0 == "fileName" || $0 == "contentType" }) else {
            return nil
        }
        let fileName = stringValue(map["fileName"]).nonBlank ?? fieldName
        let contentType = stringValue(map["contentType"]).nonBlank
        guard let data = multipartFileData(from: map["file"], charset: charset) else {
            return nil
        }
        return MultipartFileDescriptor(
            fieldName: fieldName,
            fileName: fileName,
            contentType: contentType,
            data: data
        )
    }

    private func multipartFileData(from value: Any?, charset: String?) -> Data? {
        switch value {
        case let data as Data:
            return data
        case let bytes as [UInt8]:
            return Data(bytes)
        case let numbers as [NSNumber]:
            return Data(numbers.map { UInt8(clamping: $0.intValue) })
        case let text as String:
            if let data = dataURIBytes(from: text) {
                return data
            }
            return text.data(using: stringEncoding(for: charset) ?? .utf8)
        case let object as [String: Any]:
            return JSONSafeValue.data(from: object)
        case let object as NSDictionary:
            return JSONSafeValue.data(from: object)
        case let value?:
            return stringValue(value).data(using: stringEncoding(for: charset) ?? .utf8)
        case nil:
            return nil
        }
    }

    private func dataURIBytes(from value: String) -> Data? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("data:"),
              let comma = trimmed.firstIndex(of: ",") else {
            return nil
        }
        let metadata = trimmed[..<comma].lowercased()
        let payload = String(trimmed[trimmed.index(after: comma)...])
        if metadata.contains(";base64") {
            return Data(base64Encoded: payload)
        }
        return payload.removingPercentEncoding?.data(using: .utf8)
    }

    private func containsMultipartFileMarker(_ value: Any?) -> Bool {
        if stringValue(value).trimmingCharacters(in: .whitespacesAndNewlines) == "fileRequest" {
            return true
        }
        for (_, nested) in dictionaryValue(value) where containsMultipartFileMarker(nested) {
            return true
        }
        if let values = value as? [Any] {
            return values.contains(where: containsMultipartFileMarker)
        }
        return false
    }

    private func dictionaryValue(_ value: Any?) -> [String: Any] {
        if let dictionary = value as? [String: Any] {
            return dictionary
        }
        if let dictionary = value as? NSDictionary {
            return dictionary.reduce(into: [String: Any]()) { partial, pair in
                partial[String(describing: pair.key)] = pair.value
            }
        }
        if let text = value as? String,
           let data = text.data(using: .utf8),
           let dictionary = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return dictionary
        }
        return [:]
    }

    /// Returns the BookSource view currently visible to AnalyzeUrl.  Android
    /// passes the same mutable BookSource instance to both Rhino and
    /// AnalyzeUrl, so direct `source.*` assignments must affect headers,
    /// cookie-jar policy and rate limiting on the next request.  The decoded
    /// source remains the immutable baseline; only fields exposed by the
    /// runtime model object are overlaid here.
    private func runtimeSource(
        _ source: LegadoBookSource,
        params: LegadoRuntimeParams
    ) -> LegadoBookSource {
        let fields = params.modelObjects.source.snapshot()
        guard !fields.isEmpty else { return source }

        func optionalString(_ key: String, fallback: String?) -> String? {
            guard let value = fields[key] else { return fallback }
            guard !(value is NSNull) else { return nil }
            return stringValue(value)
        }

        func optionalScalar(_ key: String, fallback: SourceScalar?) -> SourceScalar? {
            guard let value = fields[key] else { return fallback }
            guard !(value is NSNull) else { return nil }
            if let scalar = value as? SourceScalar {
                return scalar
            }
            if let value = value as? Bool {
                return .bool(value)
            }
            if let value = value as? NSNumber {
                return .double(value.doubleValue)
            }
            return .string(stringValue(value))
        }

        return LegadoBookSource(
            bookSourceUrl: source.bookSourceUrl,
            bookSourceName: optionalString("bookSourceName", fallback: source.bookSourceName) ?? source.bookSourceName,
            bookSourceGroup: optionalString("bookSourceGroup", fallback: source.bookSourceGroup),
            bookSourceType: source.bookSourceType,
            bookUrlPattern: source.bookUrlPattern,
            customOrder: source.customOrder,
            enabled: source.enabled,
            enabledExplore: source.enabledExplore,
            enabledCookieJar: optionalScalar("enabledCookieJar", fallback: source.enabledCookieJar),
            concurrentRate: optionalString("concurrentRate", fallback: source.concurrentRate),
            jsLib: optionalString("jsLib", fallback: source.jsLib),
            header: optionalString("header", fallback: source.header),
            loginUrl: optionalString("loginUrl", fallback: source.loginUrl),
            loginUi: optionalString("loginUi", fallback: source.loginUi),
            loginCheckJs: source.loginCheckJs,
            coverDecodeJs: source.coverDecodeJs,
            bookSourceComment: optionalString("bookSourceComment", fallback: source.bookSourceComment),
            variableComment: optionalString("variableComment", fallback: source.variableComment),
            lastUpdateTime: source.lastUpdateTime,
            respondTime: source.respondTime,
            weight: source.weight,
            exploreUrl: optionalString("exploreUrl", fallback: source.exploreUrl),
            exploreScreen: source.exploreScreen,
            ruleExplore: source.ruleExplore,
            searchUrl: optionalString("searchUrl", fallback: source.searchUrl),
            ruleSearch: source.ruleSearch,
            ruleBookInfo: source.ruleBookInfo,
            ruleToc: source.ruleToc,
            ruleContent: source.ruleContent,
            ruleReview: source.ruleReview
        )
    }

    private func mergedHeaders(
        source: LegadoBookSource,
        extraHeaders: [String: String],
        params: LegadoRuntimeParams,
        replaceSourceHeaders: Bool = false
    ) throws -> [String: String] {
        var headers = defaultHeaders()
        if !replaceSourceHeaders {
            headers.merge(try sourceHeaderDictionary(source: source, params: params)) { _, new in new }
            headers.merge(cookieManager.getLoginHeaderMap(for: source.bookSourceUrl)) { _, new in new }
        }
        headers.merge(extraHeaders) { _, new in new }
        headers = try resolveDynamicHeaders(headers, params: params, result: source.bookSourceUrl)
        // AnalyzeUrl uses `source.enabledCookieJar == true`; a missing value
        // must not opt a source into the internal cookie-jar marker.
        if source.enabledCookieJar?.boolValue == true {
            headers[CookieManager.cookieJarHeader] = "1"
        }
        return headers
    }

    private func defaultHeaders() -> [String: String] {
        // Transport defaults are added by LegadoHTTPTransport for both
        // ordinary AnalyzeUrl requests and java.ajax. Only source-declared
        // headers belong in this descriptor.
        [:]
    }

    private func prepareResolvedRuleURL(_ input: String, params: LegadoRuntimeParams, resultURL: String?) throws -> String {
        var output = try expandEmbeddedRequestJavaScript(input, params: params, resultURL: resultURL)
        let deferredPlaceholders = deferURLPlaceholders(in: output, params: params)
        output = deferredPlaceholders.text
        output = try expandInlineJavaScript(output, params: params)
        for (marker, placeholder) in deferredPlaceholders.replacements {
            output = output.replacingOccurrences(of: marker, with: placeholder)
        }
        let (urlPart, optionPart) = splitRawURLOptions(output)
        let optionObject = optionPart.flatMap(parseURLOptionObject)
        let keywordCharset = optionObject?["charset"].map(stringValue)?.nonBlank
        let expandedURL = expandPlaceholders(
            try expandPageVariants(urlPart, page: params.page),
            params: params,
            resultURL: resultURL,
            keywordCharset: keywordCharset
        )
        guard let optionPart else {
            return expandedURL
        }
        // Android replaceKeyPageJs 在整条 ruleUrl 上填的是原始关键词；请求体只有表单形态才会在
        // analyzeFields 里按 charset 编码（见 analyzedPostBody），JSON/XML 体和请求头保持原文。
        let expandedOptions = expandPlaceholders(optionPart, params: params, resultURL: resultURL, encodesValues: false)
        return "\(expandedURL),\(expandedOptions)"
    }

    /// URL key/page/filter placeholders share `{{...}}` spelling with inline
    /// JavaScript interpolation. Keep the known URL placeholders intact until
    /// the trailing AnalyzeUrl options reveal the query charset, then expand
    /// them once with that charset below.
    private func deferURLPlaceholders(
        in input: String,
        params: LegadoRuntimeParams
    ) -> (text: String, replacements: [(marker: String, placeholder: String)]) {
        var output = input
        var replacements: [(marker: String, placeholder: String)] = []
        let placeholders = ["{{key}}", "{{page}}"]
            + params.filters.keys.map { "{{\($0)}}" }
        for placeholder in Set(placeholders).sorted() where output.contains(placeholder) {
            var marker = "__MTSK_LEGADO_URL_PLACEHOLDER_\(replacements.count)__"
            while input.contains(marker) {
                marker += "_"
            }
            output = output.replacingOccurrences(of: placeholder, with: marker)
            replacements.append((marker, placeholder))
        }
        return (output, replacements)
    }

    private func expandEmbeddedRequestJavaScript(_ input: String, params: LegadoRuntimeParams, resultURL: String?) throws -> String {
        let regex = Self.requestJSRegex
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }
        var result = input
        var start = input.startIndex
        for match in matches {
            if let matchStart = Range(match.range, in: input)?.lowerBound, matchStart > start {
                let prefix = String(input[start..<matchStart]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !prefix.isEmpty {
                    result = prefix.replacingOccurrences(of: "@result", with: result)
                }
            }
            let scriptRange = match.range(at: 2).location != NSNotFound ? match.range(at: 2) : match.range(at: 1)
            let script = ns.substring(with: scriptRange)
            let output = try scriptEvaluator.evaluate(script, result, params)
            result = stringValue(output)
            if let matchEnd = Range(match.range, in: input)?.upperBound {
                start = matchEnd
            }
        }
        if start < input.endIndex {
            let suffix = String(input[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !suffix.isEmpty {
                result = suffix.replacingOccurrences(of: "@result", with: result)
            }
        }
        return result
    }

    private func expandPageVariants(_ input: String, page: Int) throws -> String {
        var output = input
        let regex = Self.pageVariantRegex
        let ns = output as NSString
        let matches = regex.matches(in: output, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            guard match.numberOfRanges == 2 else { continue }
            let body = ns.substring(with: match.range(at: 1))
            let variants = body.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard !variants.isEmpty else { continue }
            let replacement = page <= variants.count ? variants[max(page - 1, 0)] : variants.last ?? ""
            output = (output as NSString).replacingCharacters(in: match.range, with: replacement)
        }
        return output
    }

    private func expandInlineJavaScript(_ input: String, params: LegadoRuntimeParams) throws -> String {
        var output = input
        let regex = Self.inlineJSRegex
        let ns = output as NSString
        let matches = regex.matches(in: output, range: NSRange(location: 0, length: ns.length))
        var evaluatedReplacements: [(NSRange, String)] = []
        for match in matches {
            guard match.numberOfRanges == 2 else { continue }
            let script = ns.substring(with: match.range(at: 1))
            // Android `AnalyzeUrl.replaceKeyPageJs` 对每个 `{{…}}` 块做的是**就地替换**：
            // `innerRule("{{","}}") { evalJS(it) ?: "" }`，块外的字面量原样保留。
            // 只有副作用的块（`{{url=source.getKey(); cookie.removeCookie(url)}}`）在 Rhino 下
            // 完成值是 undefined → 插回空串，后面的 `/search` 仍然留在 URL 里。
            // 我们这里的 JS 桥接会让 `cookie.removeCookie` 返回数值/布尔，所以单独识别这种块，
            // 按空串插回；只有当这个块就是整条规则（去掉它之后什么都不剩）时才退回被赋值的 url，
            // 否则 URL 会变成空串。
            let isURLVariableSideEffect: Bool = {
                let compact = script.replacingOccurrences(of: "\\s", with: "", options: .regularExpression)
                return compact.range(of: "url=") != nil && compact.range(of: "cookie.removeCookie") != nil
            }()
            let replacement: String
            if isURLVariableSideEffect {
                let withoutBlock = ns.replacingCharacters(in: match.range, with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if withoutBlock.isEmpty {
                    let assigned = try scriptEvaluator.evaluate(script + "\nurl;", output, params)
                    replacement = stringValue(assigned)
                } else {
                    _ = try scriptEvaluator.evaluate(script, output, params)
                    replacement = ""
                }
            } else {
                let value = try scriptEvaluator.evaluate(script, output, params)
                replacement = stringValue(value)
            }
            evaluatedReplacements.append((match.range, replacement))
        }
        for (range, replacement) in evaluatedReplacements.reversed() {
            output = (output as NSString).replacingCharacters(in: range, with: replacement)
        }
        return output
    }

    private func isJavaScriptRequestRule(_ ruleURL: String) -> Bool {
        let trimmed = ruleURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        return lowered.hasPrefix("@js:")
            || (lowered.hasPrefix("<js>") && lowered.hasSuffix("</js>"))
            || (lowered.hasPrefix("js\n") && lowered.hasSuffix("\n/js"))
    }

    private func sourceHeaderDictionary(source: LegadoBookSource, params: LegadoRuntimeParams) throws -> [String: String] {
        guard let raw = source.header?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return [:]
        }
        if isJavaScriptRequestRule(raw) {
            let output = try headerScriptEvaluator.evaluate(raw, source.bookSourceUrl, params)
            return headerDictionary(from: output)
        }
        return LegadoSourceAdapter.parseHeaders(raw) ?? [:]
    }

    private func takeProxyHeader(from headers: inout [String: String]) -> ProxyConfig? {
        guard let key = headers.keys.first(where: { $0.caseInsensitiveCompare("proxy") == .orderedSame }),
              let value = headers[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        let proxy = ProxyConfig(url: value)
        for headerKey in headers.keys where headerKey.caseInsensitiveCompare("proxy") == .orderedSame {
            headers.removeValue(forKey: headerKey)
        }
        return proxy
    }

    private func analyzedPostBody(_ body: String, charset: String?, headers: [String: String]) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let contentType = headers.first(where: {
            $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame
        })?.value.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Android AnalyzeUrl only runs analyzeFields when the source set no
        // Content-Type; any explicit type (text/plain included) posts the body raw.
        let explicitlyStructured = !contentType.isEmpty
            || trimmed.hasPrefix("{")
            || trimmed.hasPrefix("[")
            || trimmed.hasPrefix("<?xml")
            || (trimmed.hasPrefix("<") && trimmed.hasSuffix(">"))
        guard !explicitlyStructured, trimmed.contains("=") else {
            return body
        }
        return LegadoParamEncoder.encode(body, charset: charset, isQuery: false)
    }

    private func headerDictionary(from output: Any) -> [String: String] {
        if let dictionary = output as? [String: Any] {
            return dictionaryToStrings(dictionary)
        }
        if let dictionary = output as? NSDictionary {
            return dictionaryToStrings(dictionary)
        }
        let text = stringValue(output).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [:] }
        if let parsed = LegadoSourceAdapter.parseHeaders(text) {
            return parsed
        }
        return [:]
    }

    private func resolveDynamicHeaders(
        _ rawHeaders: [String: String],
        params: LegadoRuntimeParams,
        result: String
    ) throws -> [String: String] {
        var headers = rawHeaders
        for (key, value) in rawHeaders {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isJavaScriptRequestRule(trimmed) else { continue }
            let output = try scriptEvaluator.evaluate(trimmed, result, params)
            let resolved = stringValue(output).trimmingCharacters(in: .whitespacesAndNewlines)
            if resolved.isEmpty {
                headers.removeValue(forKey: key)
            } else {
                headers[key] = resolved
            }
        }
        return headers
    }

    private func sanitizedLegacyMultilineURL(_ raw: String?, preserveJavaScript: Bool) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if preserveJavaScript, isJavaScriptRequestRule(trimmed) {
            return trimmed
        }
        let hasEscapedNewline = trimmed.contains("\\n") || trimmed.contains("\\r")
        guard trimmed.rangeOfCharacter(from: .newlines) != nil || hasEscapedNewline else {
            return trimmed
        }
        let lineSource = trimmed
            .replacingOccurrences(of: "\\r\\n", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\r", with: "\n")
        let lines = lineSource
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard lines.count > 1, lines.filter(isURLLikeLine).count >= 2 else {
            return trimmed
        }
        return lines[0]
    }

    private func isURLLikeLine(_ value: String) -> Bool {
        let lowered = value.lowercased()
        return lowered.hasPrefix("http://")
            || lowered.hasPrefix("https://")
            || lowered.hasPrefix("file://")
            || lowered.hasPrefix("//")
            || lowered.hasPrefix("/")
    }

    private func expandPlaceholders(
        _ input: String,
        params: LegadoRuntimeParams,
        resultURL: String?,
        keywordCharset: String? = nil,
        encodesValues: Bool = true
    ) -> String {
        let keyword = params.key ?? ""
        let encodedKeyword = !encodesValues ? keyword
            : keywordCharset.map { percentEncodeComponent(keyword, charset: $0) }
            ?? keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
            ?? keyword
        var output = input
        let replacements: [(placeholder: String, value: String)] = [
            ("%@keyWord", encodedKeyword),
            ("%@keyword", encodedKeyword),
            ("{{key}}", encodedKeyword),
            ("{key}", encodedKeyword),
            ("@key", encodedKeyword),
            ("%@pageIndex", String(params.page)),
            ("%@page", String(params.page)),
            ("{{page}}", String(params.page)),
            ("{page}", String(params.page)),
            ("@page", String(params.page)),
            ("%@result", resultURL ?? ""),
            ("@result", resultURL ?? "")
        ]
        for replacement in replacements {
            output = output.replacingOccurrences(of: replacement.placeholder, with: replacement.value)
        }

        for (filterKey, filterValue) in params.filters {
            let reserved = ["key", "keyWord", "keyword", "page", "pageIndex", "result"]
            guard !reserved.contains(filterKey) else { continue }
            let encodedValue = !encodesValues ? filterValue
                : keywordCharset.map { percentEncodeComponent(filterValue, charset: $0) }
                ?? filterValue.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
                ?? filterValue
            output = output.replacingOccurrences(of: "%@\(filterKey)", with: encodedValue)
            output = output.replacingOccurrences(of: "{\(filterKey)}", with: filterValue)
            output = output.replacingOccurrences(of: "{{\(filterKey)}}", with: filterValue)
        }
        return output
    }

    private func splitURLOptions(_ raw: String) -> (String, [String: Any]?) {
        let (url, optionText) = LegadoURLOptionSplitter.splitRawURLOptions(raw)
        return (url, optionText.flatMap { parseURLOptionObject($0) })
    }

    private func splitRawURLOptions(_ raw: String) -> (String, String?) {
        LegadoURLOptionSplitter.splitRawURLOptions(raw)
    }

    private func requestHeaders(from object: [String: Any]) -> [String: String] {
        return dictionaryToStrings(object["headers"] ?? object["httpHeaders"] ?? object["header"])
    }

    private func requestURL(from object: [String: Any]) -> String {
        return requestURL(from: object, depth: 0) ?? ""
    }

    private func requestURL(from object: [String: Any], depth: Int) -> String? {
        guard depth < 8 else { return nil }
        let keys = ["url", "href", "URL", "requestInfo", "responseUrl", "responseURL", "urlText", "path", "responseText"]
        for key in keys {
            if let url = requestURL(from: object[key], depth: depth + 1),
               !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return url
            }
        }
        return requestURL(from: object["response"], depth: depth + 1)
            ?? requestURL(from: object["queryInfo"], depth: depth + 1)
    }

    private func requestURL(from value: Any?) -> String? {
        return requestURL(from: value, depth: 0)
    }

    private func requestURL(from value: Any?, depth: Int) -> String? {
        guard depth < 8 else { return nil }
        if let number = value as? NSNumber {
            return number.stringValue
        }
        if let array = value as? [Any] {
            for item in array {
                if let url = requestURL(from: item, depth: depth + 1),
                   !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return url
                }
            }
        }
        if let array = value as? NSArray {
            for item in array {
                if let url = requestURL(from: item, depth: depth + 1),
                   !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return url
                }
            }
        }
        if let function = value as? (() -> Any?) {
            return requestURL(from: function(), depth: depth + 1)
        }
        let object = dictionaryValue(value)
        if !object.isEmpty {
            return requestURL(from: object, depth: depth + 1)
        }
        let textValue = stringValue(value).trimmingCharacters(in: .whitespacesAndNewlines)
        if !textValue.isEmpty {
            return textValue
        }
        return nil
    }

    private func parseURLOptionObject(_ text: String) -> [String: Any]? {
        if let strict = decodeURLOptionObject(text) {
            return strict
        }
        guard let relaxed = relaxedJSONLikeObjectText(from: text) else {
            return nil
        }
        return decodeURLOptionObject(relaxed)
    }

    private func decodeURLOptionObject(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }

    private func relaxedJSONLikeObjectText(from text: String) -> String? {
        var relaxed = escapeNewlinesInsideJSONStrings(text)
        guard !relaxed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        if let singleQuoteRegex = try? NSRegularExpression(pattern: "'([^'\\\\]*(?:\\\\.[^'\\\\]*)*)'") {
            let ns = NSString(string: relaxed)
            let matches = singleQuoteRegex.matches(in: relaxed, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                guard match.numberOfRanges == 2 else { continue }
                let inner = ns.substring(with: match.range(at: 1))
                    .replacingOccurrences(of: "\\\\", with: "\\\\\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\\\"")
                relaxed = NSString(string: relaxed).replacingCharacters(in: match.range, with: "\"\(inner)\"")
            }
        }

        if let keyRegex = try? NSRegularExpression(pattern: "(?m)([\\{,]\\s*)([A-Za-z_][A-Za-z0-9_]*)(\\s*:)") {
            let ns = NSString(string: relaxed)
            let matches = keyRegex.matches(in: relaxed, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                guard match.numberOfRanges == 4 else { continue }
                let keyRange = match.range(at: 2)
                let colonRange = match.range(at: 3)
                let key = ns.substring(with: keyRange)
                relaxed = NSString(string: relaxed).replacingCharacters(
                    in: NSRange(location: keyRange.location, length: keyRange.length + colonRange.length),
                    with: "\"\(key)\":"
                )
            }
        }

        if let trailingCommaRegex = try? NSRegularExpression(pattern: ",\\s*([}\\]])") {
            relaxed = trailingCommaRegex.stringByReplacingMatches(
                in: relaxed,
                range: NSRange(location: 0, length: (relaxed as NSString).length),
                withTemplate: "$1"
            )
        }
        return relaxed
    }

    private func escapeNewlinesInsideJSONStrings(_ text: String) -> String {
        var output = ""
        var quote: Character?
        var escaped = false
        for ch in text {
            if let currentQuote = quote {
                if escaped {
                    output.append(ch)
                    escaped = false
                    continue
                }
                if ch == "\\" {
                    output.append(ch)
                    escaped = true
                    continue
                }
                if ch == currentQuote {
                    output.append(ch)
                    quote = nil
                    continue
                }
                if ch == "\n" {
                    output.append("\\\\n")
                } else if ch == "\r" {
                    output.append("\\\\r")
                } else {
                    output.append(ch)
                }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
            }
            output.append(ch)
        }
        return output
    }

    private func dictionaryToStrings(_ value: Any?) -> [String: String] {
        if let dictionary = value as? [String: Any] {
            return dictionary.reduce(into: [String: String]()) { partial, entry in
                partial[entry.key] = stringValue(entry.value)
            }
        }
        if let dictionary = value as? NSDictionary {
            return dictionary.reduce(into: [String: String]()) { partial, pair in
                partial[String(describing: pair.key)] = stringValue(pair.value)
            }
        }
        return [:]
    }

    private func stringArray(_ value: Any?) -> [String] {
        switch value {
        case let strings as [String]:
            return strings.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        case let values as [Any]:
            return values.map { stringValue($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        case let text as String:
            return text.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        default:
            return []
        }
    }

    private func boolValue(_ value: Any?) -> Bool? {
        switch value {
        case let bool as Bool:
            return bool
        case let number as NSNumber:
            return number.boolValue
        case let text as String:
            let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["1", "true", "yes", "on"].contains(normalized) { return true }
            if ["0", "false", "no", "off"].contains(normalized) { return false }
            return nil
        default:
            return nil
        }
    }

    /// Matches AnalyzeUrl.UrlOption.useWebView(), whose false cases are exact
    /// null, empty string, Boolean false, and the lowercase string "false".
    private func androidUseWebView(_ value: Any?) -> Bool {
        guard let value, !(value is NSNull) else { return false }
        if let text = value as? String {
            return !text.isEmpty && text != "false"
        }
        if let number = value as? NSNumber,
           CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue
        }
        return true
    }

    private func httpMethodValue(_ value: Any?) -> HTTPMethod? {
        switch stringValue(value).trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "GET":
            return .get
        case "POST":
            return .post
        case "HEAD":
            return .head
        default:
            return nil
        }
    }

    private func timeIntervalValue(_ value: Any?) -> TimeInterval? {
        switch value {
        case let number as NSNumber:
            return number.doubleValue
        case let text as String:
            return TimeInterval(text)
        default:
            return nil
        }
    }

    private func intValue(_ value: Any?) -> Int? {
        switch value {
        case let number as NSNumber:
            return number.intValue
        case let text as String:
            return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            return nil
        }
    }

    private func applyDefaultContentType(body: String, charset: String?, headers: inout [String: String]) {
        guard headers.first(where: { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame }) == nil else {
            return
        }
        let charsetName = charset?.trimmingCharacters(in: .whitespacesAndNewlines).nonBlank ?? "utf-8"
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        headers["Content-Type"] = trimmedBody.hasPrefix("{") || trimmedBody.hasPrefix("[")
            ? "application/json; charset=\(charsetName)"
            : "application/x-www-form-urlencoded; charset=\(charsetName)"
    }

    private func encodeFormParams(_ params: [String: String], charset: String?) -> String {
        // ★ 对标 Android AnalyzeUrl.analyzeFields → encodeParams(fieldsTxt, charset, isQuery=false)
        // 将字典拼接为 key1=val1&key2=val2 格式后交给 LegadoParamEncoder 编码
        // ★ P1-9 对齐 Android：保留原始参数顺序，不排序
        // Android: bodyMap.forEach → 按插入顺序遍历
        // 排序会导致签名参数顺序不一致，请求验证失败
        let fieldsText = params
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "&")
        return LegadoParamEncoder.encode(fieldsText, charset: charset, isQuery: false)
    }

    /// ★ P1-9 同上：GET query 参数保留原始顺序
    private func encodeQueryParams(_ params: [String: String], charset: String?) -> String {
        let fieldsText = params
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "&")
        return LegadoParamEncoder.encode(fieldsText, charset: charset, isQuery: true)
    }

    private func percentEncodeComponent(_ value: String, charset: String?) -> String {
        let encoding = stringEncoding(for: charset) ?? .utf8
        guard let data = value.data(using: encoding) else {
            return value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
        }
        let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return data.map { byte -> String in
            let scalar = UnicodeScalar(Int(byte))!
            let character = Character(scalar)
            if unreserved.contains(character) {
                return String(character)
            }
            return String(format: "%%%02X", byte)
        }.joined()
    }

    private func stringEncoding(for rawName: String?) -> String.Encoding? {
        guard let rawName else { return nil }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            .lowercased()
        guard !name.isEmpty else { return nil }
        switch name {
        case "utf-8", "utf8":
            return .utf8
        case "gbk", "gb2312", "gb_2312-80", "gb-2312", "gb18030", "gb-18030", "gb18030-2000":
            return String.Encoding(
                rawValue: CFStringConvertEncodingToNSStringEncoding(
                    CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
                )
            )
        default:
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            guard cfEncoding != kCFStringEncodingInvalidId else { return nil }
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
        }
    }

    private func stringValue(_ value: Any?) -> String {
        switch value {
        case let text as String:
            return text
        case let number as NSNumber:
            return number.stringValue
        case let bool as Bool:
            return bool ? "true" : "false"
        case let object as [String: Any]:
            if let text = JSONSafeValue.string(from: object) {
                return text
            }
            return ""
        case let object as NSDictionary:
            if let text = JSONSafeValue.string(from: object) {
                return text
            }
            return ""
        case let array as [Any]:
            if let text = JSONSafeValue.string(from: array) {
                return text
            }
            return ""
        case let array as NSArray:
            if let text = JSONSafeValue.string(from: array) {
                return text
            }
            return ""
        case is NSNull, nil:
            return ""
        default:
            return String(describing: value!)
        }
    }
}

private extension String {
    var nonBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum LegadoURLOptionSplitter {
    static func splitRawURLOptions(_ raw: String) -> (url: String, options: String?) {
        guard let range = topLevelOptionRange(in: raw) else {
            return (raw.trimmingCharacters(in: .whitespacesAndNewlines), nil)
        }
        let url = raw[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let optionText = raw[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return (String(url), String(optionText))
    }

    static func topLevelOptionRange(in raw: String) -> Range<String.Index>? {
        var curlyDepth = 0
        var squareDepth = 0
        var parenDepth = 0
        var quote: Character?
        var escaped = false

        func isWhitespace(_ character: Character) -> Bool {
            character.unicodeScalars.allSatisfy(CharacterSet.whitespacesAndNewlines.contains)
        }

        var index = raw.startIndex
        while index < raw.endIndex {
            let character = raw[index]
            if let currentQuote = quote {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == currentQuote {
                    quote = nil
                }
                index = raw.index(after: index)
                continue
            }

            if character == "\"" || character == "'" || character == "`" {
                quote = character
                index = raw.index(after: index)
                continue
            }

            switch character {
            case "{":
                curlyDepth += 1
            case "}":
                if curlyDepth > 0 { curlyDepth -= 1 }
            case "[":
                squareDepth += 1
            case "]":
                if squareDepth > 0 { squareDepth -= 1 }
            case "(":
                parenDepth += 1
            case ")":
                if parenDepth > 0 { parenDepth -= 1 }
            default:
                break
            }

            if character == ",", curlyDepth == 0, squareDepth == 0, parenDepth == 0 {
                var lookahead = raw.index(after: index)
                while lookahead < raw.endIndex, isWhitespace(raw[lookahead]) {
                    lookahead = raw.index(after: lookahead)
                }
                if lookahead < raw.endIndex && raw[lookahead] == "{" {
                    return index..<lookahead
                }
            }

            index = raw.index(after: index)
        }

        return nil
    }
}

// MARK: - Network Request Options Parsing (PR-P03)

extension LegadoAnalyzeURLRuntime {
    /// 解析请求读取超时（毫秒），对标 Android AnalyzeUrlNetworkOptions.parseRequestTimeoutMillis
    ///
    /// Android 规范：
    /// - 支持 Byte, Short, Int, Long
    /// - 支持 Float, Double（须有限、能被 1.0 整除即整数值、在 Long 范围内）
    /// - 支持 String（trim 后的纯整数）
    /// - 必须在 1..Int.MAX_VALUE (2147483647) 毫秒内，其余（0, 负数, 小数, 溢出, 非数字）返回 nil
    static func parseRequestTimeoutMillis(_ value: Any?) -> Int? {
        guard let value, !(value is NSNull) else { return nil }
        let maxTimeout = Int(Int32.max) // 2147483647 ms
        if let num = value as? NSNumber {
            // CFBoolean is a subclass of NSNumber; true/false must not be treated as 1/0
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return nil
            }
            let doubleVal = num.doubleValue
            guard doubleVal.isFinite,
                  doubleVal >= 1.0,
                  doubleVal <= Double(maxTimeout),
                  doubleVal.truncatingRemainder(dividingBy: 1.0) == 0.0 else {
                return nil
            }
            return Int(doubleVal)
        }
        if let str = value as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let intVal = Int(trimmed), intVal >= 1, intVal <= maxTimeout else {
                return nil
            }
            return intVal
        }
        return nil
    }

    /// 解析布尔选项（对标 Android AnalyzeUrlNetworkOptions.parseBooleanOption）
    ///
    /// Android 规范：
    /// - Boolean: true / false
    /// - Number: 0.0 -> false, 1.0 -> true, 其余数值 -> nil
    /// - String: "true" / "1" -> true, "false" / "0" -> false, 其余字符串 -> nil
    static func parseBooleanOption(_ value: Any?) -> Bool? {
        guard let value, !(value is NSNull) else { return nil }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue
            }
            let doubleVal = num.doubleValue
            if doubleVal == 1.0 { return true }
            if doubleVal == 0.0 { return false }
            return nil
        }
        if let str = value as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed == "true" || trimmed == "1" { return true }
            if trimmed == "false" || trimmed == "0" { return false }
            return nil
        }
        return nil
    }

    /// 对标 Android AnalyzeUrlNetworkOptions.shouldReturnRedirectBeforeWebView
    static func shouldReturnRedirectBeforeWebView(followRedirects: Bool?, responseCode: Int) -> Bool {
        followRedirects == false && (300...399).contains(responseCode)
    }

    // MARK: - DNS IP Override Parsing (PR-P05)

    struct DnsAddress: Equatable {
        let hostAddress: String
        let isIPv6: Bool
    }

    /// 解析强制指定 DNS IP 地址（对标 Android AnalyzeUrlNetworkOptions.parseDnsIpAddresses）
    /// 支持逗号分隔的 IPv4 或 IPv6 地址字面量（IPv6 可带中括号）
    static func parseDnsIpAddresses(_ value: String) throws -> [DnsAddress] {
        let values = value.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !values.isEmpty else {
            throw ReaderError.invalidSource("dnsIp must contain only IPv4 or IPv6 addresses")
        }
        return try values.map { raw in
            guard let address = parseIpLiteral(raw) else {
                throw ReaderError.invalidSource("dnsIp must contain only IPv4 or IPv6 addresses")
            }
            return address
        }
    }

    /// 校验 proxy 与 dnsIp 互斥关系（对标 Android AnalyzeUrlNetworkOptions.validateDnsIpProxyCompatibility）
    static func validateDnsIpProxyCompatibility(proxy: String?, dnsIp: String?) throws {
        let hasProxy = proxy.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        let hasDnsIp = dnsIp.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        if hasProxy && hasDnsIp {
            throw ReaderError.invalidSource("dnsIp cannot be used together with a proxy")
        }
    }

    static func validateDnsIpProxyCompatibility(proxy: ProxyConfig?, dnsIp: String?) throws {
        try validateDnsIpProxyCompatibility(proxy: proxy?.url, dnsIp: dnsIp)
    }

    /// 构建目标域名作用域限定的 DNS 解析器（对标 Android AnalyzeUrlNetworkOptions.buildScopedDns）
    /// 仅对 targetHost（大小写不敏感）返回固定的 addresses，其余域名回退到 fallback
    static func buildScopedDnsResolver(
        targetHost: String,
        addresses: [DnsAddress],
        fallback: @escaping (_ hostname: String) -> [DnsAddress]
    ) throws -> (_ hostname: String) -> [DnsAddress] {
        guard !targetHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ReaderError.invalidSource("dnsIp requires a valid HTTP host")
        }
        guard !addresses.isEmpty else {
            throw ReaderError.invalidSource("dnsIp requires at least one IP address")
        }
        return { hostname in
            if hostname.caseInsensitiveCompare(targetHost) == .orderedSame {
                return addresses
            } else {
                return fallback(hostname)
            }
        }
    }

    /// 解析单个 IP 地址字面量（对标 Android AnalyzeUrlNetworkOptions.parseIpLiteral）
    private static func parseIpLiteral(_ value: String) -> DnsAddress? {
        let unwrapped: String
        if value.hasPrefix("[") && value.hasSuffix("]") {
            unwrapped = String(value.dropFirst().dropLast())
        } else if value.hasPrefix("[") || value.hasSuffix("]") {
            return nil
        } else {
            unwrapped = value
        }

        if unwrapped.contains(where: { $0.isWhitespace }) || unwrapped.contains("%") {
            return nil
        }

        if unwrapped.contains(":") {
            var sin6 = in6_addr()
            let isValid = unwrapped.withCString { cStr in
                inet_pton(AF_INET6, cStr, &sin6) == 1
            }
            return isValid ? DnsAddress(hostAddress: unwrapped, isIPv6: true) : nil
        }

        let parts = unwrapped.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4,
              !parts.contains(where: { $0.isEmpty || $0.contains(where: { !$0.isNumber }) }) else {
            return nil
        }

        for part in parts {
            guard let octet = Int(part), (0...255).contains(octet) else {
                return nil
            }
        }

        return DnsAddress(hostAddress: unwrapped, isIPv6: false)
    }
}
