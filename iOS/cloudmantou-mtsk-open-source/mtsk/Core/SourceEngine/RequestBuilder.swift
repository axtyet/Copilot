//
//  RequestBuilder.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Foundation

struct RequestBuilder {
    private let environment: AppEnvironment
    private let javaScriptRuntime: JSRuntime
    private let urlNormalizer: URLNormalizer

    init(environment: AppEnvironment, javaScriptRuntime: JSRuntime, urlNormalizer: URLNormalizer) {
        self.environment = environment
        self.javaScriptRuntime = javaScriptRuntime
        self.urlNormalizer = urlNormalizer
    }

    /// Requests of the normalized-source engine read and write their source's
    /// own cookie partition.
    func build(action: NormalizedSourceAction, source: NormalizedBookSource, params: RuleRuntimeParams, result: Any? = nil) async throws -> RequestDescriptor {
        try await buildDescriptor(action: action, source: source, params: params, result: result)
            .withCookieOwnerKey(source.sourceUrl)
    }

    private func buildDescriptor(action: NormalizedSourceAction, source: NormalizedBookSource, params: RuleRuntimeParams, result: Any? = nil) async throws -> RequestDescriptor {
        let requestInfo = action.requestInfo.trimmingCharacters(in: .whitespacesAndNewlines)
        let actionHeaders = mergedHeaders(source: source, action: action)
        if requestInfo.isEmpty {
            guard action.actionID != "searchBook" else {
                throw ReaderError.invalidRequestInfo
            }
            return try fallbackDescriptor(
                action: action,
                params: params,
                result: result,
                headers: actionHeaders
            )
        }
        if requestInfo.lowercased().hasPrefix("@js:") {
            var jsParams = params.dictionaryValue
            if jsParams["requestInfo"] == nil {
                // 2.56.1 阶段语义：正文续页优先读 params.lastResponse.nextPageUrl，
                // 再回退 result / queryInfo。
                jsParams["requestInfo"] = params.lastResponse?.nextPageUrl
                    ?? (result as? String)
                    ?? params.queryInfo?.url
                    ?? ""
            }
            let output = try await javaScriptRuntime.evaluate(
                script: requestInfo,
                config: source.jsConfig(host: action.host, headers: actionHeaders),
                params: jsParams,
                result: result
            )
            return try descriptor(
                from: output,
                action: action,
                baseHeaders: actionHeaders
            )
        }

        let expanded = expandLegacyTemplate(requestInfo, params: params, result: result)
        let absoluteURL = urlNormalizer.absoluteURL(base: action.host, path: expanded) ?? expanded
        return applySiteSpecificOverrides(
            to: RequestDescriptor(
                url: absoluteURL,
                method: .get,
                headers: actionHeaders,
                queryItems: [:],
                bodyParams: [:],
                bodyData: nil,
                forbidCookie: false,
                forbidCache: false,
                cacheTime: nil,
                sourceRegex: nil,
                useWebView: false,
                webViewJs: nil,
                webViewJsDelay: 0,
                webViewSkipUrls: [],
                webViewSkipUrlsUnless: [],
                webViewFinishOnCommit: false
            ),
            action: action
        )
    }

    private func expandLegacyTemplate(_ template: String, params: RuleRuntimeParams, result: Any?) -> String {
        var resolved = template
        let encodedKeyword = (params.keyWord ?? "").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? (params.keyWord ?? "")
        let pageIndex = params.pageIndex ?? 1
        let resultValue: String = {
            if let text = result as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
            return params.lastResponse?.nextPageUrl ?? ""
        }()
        // Keep deterministic replacement order so short placeholders (e.g. `%@page`)
        // do not partially consume longer ones (e.g. `%@pageIndex`).
        let replacements: [(placeholder: String, value: String)] = [
            ("%@keyWord", encodedKeyword),
            ("%@pageIndex", String(pageIndex)),
            ("%@page", String(pageIndex)),
            ("{page}", String(pageIndex)),
            ("{{page}}", String(pageIndex)),
            ("%@offset", String(max(pageIndex - 1, 0))),
            ("%@result", resultValue),
            ("%@filter", params.queryInfo?.extra["filter"]
                ?? params.queryInfo?.extra["requestFilters"]
                ?? params.filters["filter"]
                ?? params.filters["requestFilters"]
                ?? params.filters["cat"]
                ?? "")
        ]

        for (placeholder, value) in replacements {
            resolved = resolved.replacingOccurrences(of: placeholder, with: value)
        }

        for (key, value) in params.filters {
            let encodedValue = value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
            resolved = resolved.replacingOccurrences(of: "%@\(key)", with: encodedValue)
            resolved = resolved.replacingOccurrences(of: "{\(key)}", with: value)
            resolved = resolved.replacingOccurrences(of: "{{\(key)}}", with: value)
        }

        return resolved
    }

    private func fallbackDescriptor(
        action: NormalizedSourceAction,
        params: RuleRuntimeParams,
        result: Any?,
        headers: [String: String]
    ) throws -> RequestDescriptor {
        let candidate = params.lastResponse?.nextPageUrl
            ?? (result as? String)
            ?? params.queryInfo?.extra["detailUrl"]
            ?? params.queryInfo?.extra["url"]
            ?? params.queryInfo?.url

        guard let candidate, !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ReaderError.invalidRequestInfo
        }

        let absoluteURL = urlNormalizer.absoluteURL(base: action.host, path: candidate) ?? candidate
        return applySiteSpecificOverrides(
            to: RequestDescriptor(
                url: absoluteURL,
                method: .get,
                headers: headers,
                queryItems: [:],
                bodyParams: [:],
                bodyData: nil,
                forbidCookie: false,
                forbidCache: false,
                cacheTime: nil,
                sourceRegex: nil,
                useWebView: false,
                webViewJs: nil,
                webViewJsDelay: 0,
                webViewSkipUrls: [],
                webViewSkipUrlsUnless: [],
                webViewFinishOnCommit: false
            ),
            action: action
        )
    }

    private func descriptor(
        from output: Any,
        action: NormalizedSourceAction,
        baseHeaders: [String: String]
    ) throws -> RequestDescriptor {
        if let text = output as? String {
            let absoluteURL = urlNormalizer.absoluteURL(base: action.host, path: text) ?? text
            return applySiteSpecificOverrides(
                to: RequestDescriptor(
                    url: absoluteURL,
                    method: .get,
                    headers: baseHeaders,
                    queryItems: [:],
                    bodyParams: [:],
                    bodyData: nil,
                    forbidCookie: false,
                    forbidCache: false,
                    cacheTime: nil,
                    sourceRegex: nil,
                    useWebView: false,
                    webViewJs: nil,
                    webViewJsDelay: 0,
                    webViewSkipUrls: [],
                    webViewSkipUrlsUnless: [],
                    webViewFinishOnCommit: false
                ),
                action: action
            )
        }

        guard let object = output as? [String: Any] ?? (output as? NSDictionary as? [String: Any]) else {
            throw ReaderError.invalidRequestInfo
        }

        let rawURL = requestURL(from: object)
        guard !rawURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ReaderError.invalidRequestInfo
        }
        let url = urlNormalizer.absoluteURL(base: action.host, path: rawURL) ?? rawURL
        var headers = baseHeaders
        if let extraHeaders = requestHeaders(from: object) {
            headers.merge(extraHeaders) { _, new in new }
        }

        let params = dictionaryToStrings(object["httpParams"])
        let isPost = boolValue(object["POST"]) ?? false
        let queryItems = isPost ? [:] : params
        let bodyParams = isPost ? params : [:]
        let bodyData = isPost ? percentEncoded(params).data(using: .utf8) : nil
        if bodyData != nil && headers["Content-Type"] == nil {
            headers["Content-Type"] = "application/x-www-form-urlencoded; charset=utf-8"
        }
        let forbidCookie = boolValue(object["forbidCookie"]) ?? false
        let forbidCache = boolValue(object["forbidCache"]) ?? false
        let allowsInsecureSSL = boolValue(object["forbidCert"] ?? object["ignoreCert"] ?? object["allowInsecureSSL"]) ?? false
        let cacheTime = timeIntervalValue(object["cacheTime"])
        let sourceRegex = stringValue(object["sourceRegex"])
        let overrideURLRegex = stringValue(object["overrideUrlRegex"] ?? object["overrideURLRegex"])

        return applySiteSpecificOverrides(
            to: RequestDescriptor(
                url: url,
                method: isPost ? .post : .get,
                headers: headers,
                queryItems: queryItems,
                bodyParams: bodyParams,
                bodyData: bodyData,
                forbidCookie: forbidCookie,
                forbidCache: forbidCache,
                allowsInsecureSSL: allowsInsecureSSL,
                cacheTime: cacheTime,
                sourceRegex: sourceRegex,
                useWebView: boolValue(object["webView"]) ?? false,
                webViewJs: object["webViewJs"] as? String,
                webViewJsDelay: timeIntervalValue(object["webViewJsDelay"]) ?? 0,
                webViewSkipUrls: stringArray(object["webViewSkipUrls"]),
                webViewSkipUrlsUnless: stringArray(object["webViewSkipUrlsUnless"]),
                webViewFinishOnCommit: boolValue(object["webViewFinishOnCommit"]) ?? false,
                overrideURLRegex: overrideURLRegex
            ),
            action: action
        )
    }

    private func requestHeaders(from object: [String: Any]) -> [String: String]? {
        guard let sourceHeaders = object["headers"] ?? object["header"] ?? object["httpHeaders"] else {
            return nil
        }
        return dictionaryToStrings(sourceHeaders)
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

    private func requestURL(from value: Any?, depth: Int) -> String? {
        guard depth < 8 else { return nil }
        if let text = stringValue(value), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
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
        if let dictionary = asDictionary(value) {
            return requestURL(from: dictionary, depth: depth + 1)
        }
        return nil
    }

    private func asDictionary(_ value: Any?) -> [String: Any]? {
        if let dictionary = value as? [String: Any] {
            return dictionary
        }
        if let dictionary = value as? [AnyHashable: Any] {
            return dictionary.reduce(into: [String: Any]()) { partial, entry in
                partial[String(describing: entry.key)] = entry.value
            }
        }
        if let dictionary = value as? NSDictionary {
            return dictionary.reduce(into: [String: Any]()) { partial, pair in
                partial[String(describing: pair.key)] = pair.value
            }
        }
        return nil
    }

    private func applySiteSpecificOverrides(
        to descriptor: RequestDescriptor,
        action: NormalizedSourceAction
    ) -> RequestDescriptor {
        guard let rule = environment.siteSpecificWebViewRules.first(where: {
            $0.matches(
                descriptorURL: descriptor.url,
                actionID: action.actionID,
                actionHost: action.host
            )
        }) else {
            return descriptor
        }

        return RequestDescriptor(
            url: descriptor.url,
            method: descriptor.method,
            headers: descriptor.headers,
            queryItems: descriptor.queryItems,
            bodyParams: descriptor.bodyParams,
            bodyData: descriptor.bodyData,
            uploadType: descriptor.uploadType,
            uploadServerID: descriptor.uploadServerID,
            uploadOrigin: descriptor.uploadOrigin,
            multipartBodyParams: descriptor.multipartBodyParams,
            multipartFileFields: descriptor.multipartFileFields,
            multipartFileRequestFields: descriptor.multipartFileRequestFields,
            charset: descriptor.charset,
            retryCount: descriptor.retryCount,
            forbidCookie: descriptor.forbidCookie,
            forbidCache: descriptor.forbidCache,
            allowsInsecureSSL: descriptor.allowsInsecureSSL,
            cacheTime: descriptor.cacheTime,
            sourceRegex: descriptor.sourceRegex,
            useWebView: true,
            webViewHTML: descriptor.webViewHTML,
            webViewJs: descriptor.webViewJs?.isEmpty == false ? descriptor.webViewJs : rule.defaultWebViewJs,
            webViewJsDelay: max(descriptor.webViewJsDelay, rule.minimumDelay),
            webViewSkipUrls: descriptor.webViewSkipUrls,
            webViewSkipUrlsUnless: descriptor.webViewSkipUrlsUnless,
            webViewFinishOnCommit: descriptor.webViewFinishOnCommit || rule.finishOnCommit,
            overrideURLRegex: descriptor.overrideURLRegex,
            sourceConcurrencyKey: descriptor.sourceConcurrencyKey,
            concurrentRate: descriptor.concurrentRate,
            debugStage: descriptor.debugStage,
            proxy: descriptor.proxy
        )
    }

    private func mergedHeaders(
        source: NormalizedBookSource,
        action: NormalizedSourceAction
    ) -> [String: String] {
        source.httpHeaders.merging(action.httpHeaders) { _, new in new }
    }

    private func dictionaryToStrings(_ value: Any?) -> [String: String] {
        guard let dictionary = value as? [String: Any] else {
            if let dictionary = value as? NSDictionary {
                return dictionary.reduce(into: [String: String]()) { partial, pair in
                    partial[String(describing: pair.key)] = String(describing: pair.value)
                }
            }
            if let dictionary = value as? [AnyHashable: Any] {
                return dictionary.reduce(into: [String: String]()) { partial, entry in
                    partial[String(describing: entry.key)] = String(describing: entry.value)
                }
            }
            return [:]
        }
        return dictionary.reduce(into: [String: String]()) { partial, entry in
            partial[entry.key] = String(describing: entry.value)
        }
    }

    private func stringArray(_ value: Any?) -> [String] {
        if let strings = value as? [String] {
            return strings
        }
        if let values = value as? [Any] {
            return values.map { String(describing: $0) }
        }
        return []
    }

    private func boolValue(_ value: Any?) -> Bool? {
        switch value {
        case let bool as Bool:
            return bool
        case let number as NSNumber:
            return number.boolValue
        case let string as String:
            let lowered = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["1", "true", "yes", "on"].contains(lowered) { return true }
            if ["0", "false", "no", "off"].contains(lowered) { return false }
            return nil
        default:
            return nil
        }
    }

    private func timeIntervalValue(_ value: Any?) -> TimeInterval? {
        switch value {
        case let interval as TimeInterval:
            return interval
        case let number as NSNumber:
            return number.doubleValue
        case let string as String:
            return TimeInterval(string)
        default:
            return nil
        }
    }

    private func stringValue(_ value: Any?) -> String? {
        switch value {
        case let text as String:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case let number as NSNumber:
            return number.stringValue
        default:
            return nil
        }
    }

    private func percentEncoded(_ parameters: [String: String]) -> String {
        parameters
            .sorted { $0.key < $1.key }
            .map { key, value in
                let encodedKey = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
                let encodedValue = value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
                return "\(encodedKey)=\(encodedValue)"
            }
            .joined(separator: "&")
    }
}

private extension NormalizedBookSource {
    func jsConfig(host: String, headers: [String: String]) -> [String: Any] {
        [
            "alias": alias,
            "sourceName": sourceName,
            "sourceUrl": sourceUrl,
            "sourceType": sourceType,
            "httpHeaders": headers,
            "host": host
        ]
    }
}
