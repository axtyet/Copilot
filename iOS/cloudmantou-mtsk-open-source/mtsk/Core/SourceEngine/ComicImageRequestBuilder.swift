//
//  ComicImageRequestBuilder.swift
//  mtsk
//
//  PR-3：纯函数请求构造。把 ComicImageResource + 书源上下文变成可执行的
//  RequestDescriptor，并给出下载去重键与鉴权作用域。
//  复用 Legado URL 选项语义（`{...}`），不另起一套参数体系。
//

import Foundation

/// 构造好的图片请求。
struct ComicImageRequest: Sendable {
    let descriptor: RequestDescriptor
    /// 下载去重键：书籍 + stableID（页身份）+ 鉴权作用域。
    /// 跨书永不共享（不同书同页结构也各下各的，隔离优先于复用）；
    /// 同书同页签名刷新仍共享任务。
    let dedupKey: String
    let authScope: String
}

enum ComicImageRequestBuilder {
    /// stableID 取页身份（`cid#page-N`），签名刷新不改变去重归属。
    /// 非 http(s) 地址返回 nil（data:/file: 由管线短路处理，不走网络）。
    static func makeRequest(
        resource: ComicImageResource,
        stableID: String,
        context: ComicImageRequestContext,
        sourceHeaders: [String: String],
        authScope: String,
        cookieOwnerKey: String? = nil,
        debugStage: String = "comicImage"
    ) -> ComicImageRequest? {
        let isUnavailable = resource.isNativeUnavailablePage
        let urlString = isUnavailable ? XBSMediaContent.unavailableComicPage
            : resource.resolvedURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        // `{...}` 选项：原文引用中分离出的请求覆盖（与 extractor 切分规则配套）。
        let optionHeaders = optionHeaders(from: resource.originalReference)
        var headers = mergingCaseInsensitive(sourceHeaders, with: optionHeaders)
        let finalTrimmed = context.finalURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        let refererBase = (finalTrimmed?.isEmpty == false ? finalTrimmed! : context.chapterURL)
        if headers.keys.first(where: { $0.lowercased() == "referer" }) == nil,
           let referer = refererFor(imageHost: url.host, baseURLString: refererBase) {
            headers["Referer"] = referer
        }
        // 跨域不外泄源级鉴权头：Authorization/Cookie 类仅同域生效
        //（CookieJar 本就按域隔离；此处约束显式头）。
        if !isSameHost(url.host, refererBase) {
            headers = headers.filter { key, _ in
                let lower = key.lowercased()
                return lower != "authorization" && lower != "cookie" && lower != "set-cookie"
            }
        }
        let (method, bodyData) = requestMethodAndBody(from: resource.originalReference)
        let descriptor = RequestDescriptor(
            url: urlString,
            method: isUnavailable ? .get : method,
            headers: isUnavailable ? [:] : headers,
            queryItems: [:],
            bodyParams: [:],
            bodyData: isUnavailable ? nil : bodyData,
            // 图片是二进制负载：必须走 binaryResponseMode 取原始字节，
            // 否则 ResponseLoader 会按文本解码并抛“无法解码为文本”（白图根因）。
            // 图片下载只消耗 rawData，跳过耗时的十六进制字符串生成。
            binaryResponseMode: true,
            omitsBinaryResponseText: true,
            retryCount: nil,
            forbidCookie: isUnavailable,
            forbidCache: false,
            cacheTime: nil,
            sourceRegex: nil,
            useWebView: false,
            webViewHTML: nil,
            webViewJs: nil,
            webViewJsDelay: 0,
            webViewSkipUrls: [],
            webViewSkipUrlsUnless: [],
            webViewFinishOnCommit: false,
            overrideURLRegex: nil,
            // Not an AnalyzeURL request: the marker would change default headers
            // and cookie persistence. The owner only picks the cookie partition.
            sourceConcurrencyKey: nil,
            cookieOwnerKey: isUnavailable ? nil : cookieOwnerKey,
            concurrentRate: nil,
            debugStage: debugStage,
            proxy: nil
        )
        let dedupKey = taskKeyHash("\(context.bookID)|\(stableID)|\(authScope)")
        return ComicImageRequest(descriptor: descriptor, dedupKey: dedupKey, authScope: authScope)
    }

    // MARK: - 选项与鉴权语义

    private static func requestMethodAndBody(from originalReference: String) -> (HTTPMethod, Data?) {
        let (_, options) = LegadoURLOptionSplitter.splitRawURLOptions(originalReference)
        guard let options, !options.isEmpty,
              let object = decodeJSONObject(options) ?? decodeJSONObject(options.replacingOccurrences(of: "'", with: "\"")) else {
            return (.get, nil)
        }
        let methodStr = (object["method"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let method: HTTPMethod
        switch methodStr {
        case "POST": method = .post
        case "HEAD": method = .head
        default: method = .get
        }
        var bodyData: Data? = nil
        if let body = object["body"] as? String {
            bodyData = body.data(using: .utf8)
        }
        return (method, bodyData)
    }

    /// 解析原文引用中的 `{...}` 选项，提取 headers 覆盖。
    /// 与 AnalyzeUrl 的 requestHeaders(from:) 同键名（headers/httpHeaders/header）。
    static func optionHeaders(from originalReference: String) -> [String: String] {
        let (_, options) = LegadoURLOptionSplitter.splitRawURLOptions(originalReference)
        guard let options, !options.isEmpty else { return [:] }
        if let object = decodeJSONObject(options) {
            return headersDictionary(from: object)
        }
        // 宽松回退：单引号 JSON（与运行时宽松解析意图一致，此处简化处理）。
        let relaxed = options.replacingOccurrences(of: "'", with: "\"")
        if relaxed != options, let object = decodeJSONObject(relaxed) {
            return headersDictionary(from: object)
        }
        return [:]
    }

    private static func decodeJSONObject(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }

    private static let knownOptionKeys: Set<String> = [
        "url", "method", "body", "type", "charset", "webview", "cache",
        "retry", "timeout", "js", "proxy"
    ]

    private static func headersDictionary(from object: [String: Any]) -> [String: String] {
        if let headers = (object["headers"] as? [String: Any])
            ?? (object["httpHeaders"] as? [String: Any])
            ?? (object["header"] as? [String: Any]) {
            var result: [String: String] = [:]
            for (key, value) in headers {
                result[key] = "\(value)"
            }
            return result
        }
        var result: [String: String] = [:]
        for (key, value) in object {
            if knownOptionKeys.contains(key.lowercased()) { continue }
            result[key] = "\(value)"
        }
        return result
    }

    private static func mergingCaseInsensitive(_ base: [String: String], with override: [String: String]) -> [String: String] {
        var merged = base
        for (key, value) in override {
            if let existing = merged.keys.first(where: { $0.lowercased() == key.lowercased() }) {
                merged.removeValue(forKey: existing)
            }
            merged[key] = value
        }
        return merged
    }

    /// Referer 策略：选项显式指定优先；同域用章节最终地址；跨域省略（不固定成书源首页）。
    private static func refererFor(imageHost: String?, baseURLString: String) -> String? {
        guard isSameHost(imageHost, baseURLString) else { return nil }
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func isSameHost(_ imageHost: String?, _ baseURLString: String) -> Bool {
        guard let imageHost = imageHost?.lowercased(), !imageHost.isEmpty,
              let baseHost = URL(string: baseURLString)?.host?.lowercased(), !baseHost.isEmpty else {
            return false
        }
        return imageHost == baseHost
    }

    /// 内存任务键哈希（FNV-1a）：仅进程内去重使用，不持久化、不做安全用途。
    private static func taskKeyHash(_ input: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash &*= prime
        }
        return String(hash, radix: 16)
    }
}
