//
//  CoverRequestReference.swift
//  mtsk
//
//  封面地址解析（对标 Legado 的 AnalyzeUrl 对封面图的处理）：
//  - 支持 `地址,{"headers":{...}}` 选项写法
//  - 相对地址按书源地址补全
//  - 合并书源请求头，缺省时补 Referer（多数站点对封面做防盗链）
//

import Foundation

struct CoverRequestReference: Equatable, Sendable {
    let url: String
    let headers: [String: String]

    /// 去掉 `,{...}` 选项后的纯地址，用作缓存键，保证带/不带选项命中同一份缓存。
    static func strippedURL(_ raw: String) -> String {
        splitOptions(raw).url
    }

    static func parse(
        _ raw: String,
        baseURL: String?,
        sourceHeaders: [String: String] = [:]
    ) -> CoverRequestReference? {
        let (rawURL, optionHeaders) = splitOptions(raw)
        guard let absolute = absoluteURL(rawURL, baseURL: baseURL) else { return nil }

        var headers = sourceHeaders
        for (key, value) in optionHeaders {
            if let existing = headers.keys.first(where: { $0.caseInsensitiveCompare(key) == .orderedSame }) {
                headers.removeValue(forKey: existing)
            }
            headers[key] = value
        }
        let hasReferer = headers.keys.contains { $0.caseInsensitiveCompare("Referer") == .orderedSame }
        if !hasReferer, let baseURL, let base = URL(string: baseURL),
           let scheme = base.scheme, let host = base.host {
            headers["Referer"] = "\(scheme)://\(host)/"
        }
        return CoverRequestReference(url: absolute, headers: headers)
    }

    private static func splitOptions(_ raw: String) -> (url: String, headers: [String: String]) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: ",{") else { return (trimmed, [:]) }
        let urlPart = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let optionText = String(trimmed[trimmed.index(after: range.lowerBound)...])
        guard let data = optionText.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (urlPart, [:])
        }
        var headers: [String: String] = [:]
        if let dict = object["headers"] as? [String: Any] {
            for (key, value) in dict {
                let text = String(describing: value).trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty, !text.isEmpty { headers[key] = text }
            }
        }
        return (urlPart, headers)
    }

    private static func absoluteURL(_ rawURL: String, baseURL: String?) -> String? {
        guard !rawURL.isEmpty else { return nil }
        if let url = URL(string: rawURL), let scheme = url.scheme?.lowercased() {
            return (scheme == "http" || scheme == "https") ? rawURL : nil
        }
        if rawURL.hasPrefix("//") {
            let scheme = baseURL.flatMap { URL(string: $0)?.scheme } ?? "https"
            return "\(scheme):\(rawURL)"
        }
        guard let baseURL, let base = URL(string: baseURL),
              let resolved = URL(string: rawURL, relativeTo: base)?.absoluteURL,
              let scheme = resolved.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return resolved.absoluteString
    }

    /// `images.weserv.nl` / `wsrv.nl` 等图片代理的 `url` 查询参数还原出的原图地址。
    /// 代理失败时用于直连原图重试一次；非代理地址返回 nil。
    static func directImageURL(from raw: String) -> String? {
        let (rawURL, _) = splitOptions(raw)
        guard let url = URL(string: rawURL), let host = url.host?.lowercased(),
              host == "images.weserv.nl" || host == "wsrv.nl" || host.hasSuffix(".weserv.nl") else {
            return nil
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let value = components.queryItems?.first(where: {
                  $0.name.caseInsensitiveCompare("url") == .orderedSame
              })?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        var decoded = value
        if !decoded.lowercased().hasPrefix("http://"), !decoded.lowercased().hasPrefix("https://") {
            let unescaped = decoded.removingPercentEncoding ?? decoded
            if unescaped.lowercased().hasPrefix("http://") || unescaped.lowercased().hasPrefix("https://") {
                decoded = unescaped
            } else if decoded.hasPrefix("//") {
                decoded = "https:" + decoded
            } else if decoded.contains(":") {
                // 只允许 http(s) 原图地址，拒绝 javascript:/data: 等非图片协议。
                return nil
            } else {
                decoded = "https://" + decoded
            }
        }
        guard let direct = URL(string: decoded),
              let scheme = direct.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              direct.host?.isEmpty == false else {
            return nil
        }
        return decoded
    }

    static func isImageProxyHost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "images.weserv.nl" || host == "wsrv.nl" || host.hasSuffix(".weserv.nl")
    }

    /// 图片代理是第三方：不要把书源的 Authorization / Cookie / Referer 发给它。
    static func headersForRequest(_ headers: [String: String], url: URL) -> [String: String] {
        guard isImageProxyHost(url) else { return headers }
        let dropped: Set<String> = ["authorization", "cookie", "referer"]
        return headers.filter { !dropped.contains($0.key.lowercased()) }
    }
}
