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
}
