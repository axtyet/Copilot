//
//  LegadoHtmlFormatter.swift
//  mtsk
//
//  Created by Codex on 2026/9/3.
//

import Foundation

/// Swift implementation of canonical Android Legado `io.legado.app.utils.HtmlFormatter`.
public enum LegadoHtmlFormatter {

    private static let nbspRegex = try! NSRegularExpression(pattern: "(&nbsp;)+")
    private static let espRegex = try! NSRegularExpression(pattern: "(&ensp;|&emsp;)")
    private static let noPrintRegex = try! NSRegularExpression(pattern: "(&thinsp;|&zwnj;|&zwj;|\u{2009}|\u{200C}|\u{200D})")
    private static let wrapHtmlRegex = try! NSRegularExpression(pattern: "(?i)</?(?:div|p|br|hr|h\\d|article|dd|dl)[^>]*>")
    private static let commentRegex = try! NSRegularExpression(pattern: "(?s)<!--[^>]*-->")
    private static let notImgHtmlRegex = try! NSRegularExpression(pattern: "(?i)</?(?!img)[a-zA-Z]+(?=[ >])[^<>]*>")
    private static let otherHtmlRegex = try! NSRegularExpression(pattern: "(?i)</?[a-zA-Z]+(?=[ >])[^<>]*>")

    /// PR-1 漫画基线：图片匹配与参数切分语义的唯一来源。
    /// `ComicImageListExtractor` 复用同一正则，保证“解析清单”与“正文保留图片”行为一致；
    /// 不得各自维护一份 img 正则（Android 侧 flowImages 为其子集：仅 src + 绝对化）。
    static let formatImagePattern = try! NSRegularExpression(
        pattern: "<img[^>]*\\ssrc\\s*=\\s*['\"]([^'\"{>]*\\{(?:[^{}]|\\{[^}>]+\\})+\\})['\"][^>]*>|<img[^>]*\\s(?:data-src|src)\\s*=\\s*['\"]([^'\">]+)['\"][^>]*>|<img[^>]*\\sdata-[^=>]*=\\s*['\"]([^'\">]*)['\"][^>]*>",
        options: .caseInsensitive
    )
    static let paramPattern = try! NSRegularExpression(pattern: "\\s*,\\s*(?=\\{)")

    // Android Legado HtmlFormatter.kt uses \\s*\\n+\\s*, ^[\\n\\s]+, and [\\n\\s]+$.
    // In Android's ICU-backed regex engine, whitespace matches Unicode whitespace including \\u3000.
    // Explicitly declaring [\\s\\u{3000}] guarantees exact parity: existing whitespace and fullwidth
    // spaces around newlines are normalized to canonical two-fullwidth-space indentation (\\u3000\\u3000).
    private static let indent1Regex = try! NSRegularExpression(pattern: "[\\s\u{3000}]*\\n+[\\s\u{3000}]*")
    private static let indent2Regex = try! NSRegularExpression(pattern: "^[\\n\\s\u{3000}]+")
    private static let lastRegex = try! NSRegularExpression(pattern: "[\\n\\s\u{3000}]+$")

    private static func replace(_ text: String, regex: NSRegularExpression, template: String) -> String {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    /// Strips non-content markup, normalizes whitespace and non-printing characters, and adds fullwidth indentation.
    public static func format(_ html: String?) -> String {
        format(html, otherRegex: otherHtmlRegex)
    }

    /// Strips non-content markup with a custom other-tag regular expression.
    public static func format(_ html: String?, otherRegex: NSRegularExpression) -> String {
        guard let html, !html.isEmpty else { return "" }
        var result = html
        result = replace(result, regex: nbspRegex, template: " ")
        result = replace(result, regex: espRegex, template: " ")
        result = replace(result, regex: noPrintRegex, template: "")
        result = replace(result, regex: wrapHtmlRegex, template: "\n")
        result = replace(result, regex: commentRegex, template: "")
        result = replace(result, regex: otherRegex, template: "")
        result = replace(result, regex: indent1Regex, template: "\n　　")
        result = replace(result, regex: indent2Regex, template: "　　")
        result = replace(result, regex: lastRegex, template: "")
        return result
    }

    /// Resolves absolute URL for relative paths, respecting data URLs and ignoring javascript: links.
    public static func getAbsoluteURL(redirectURL: URL?, relativePath: String) -> String {
        let relative = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let baseURL = redirectURL else { return relative }
        if relative.hasPrefix("http://") || relative.hasPrefix("https://") {
            return relative
        }
        if relative.hasPrefix("data:") {
            return relative
        }
        if relative.lowercased().hasPrefix("javascript") {
            return ""
        }
        if let resolved = URL(string: relative, relativeTo: baseURL)?.absoluteURL {
            return resolved.absoluteString
        }
        return relative
    }

    /// Formats chapter HTML content preserving and standardizing `<img>` tags.
    public static func formatKeepImg(_ html: String?, redirectURL: URL? = nil) -> String {
        guard let html, !html.isEmpty else { return "" }
        let keepImgHtml = format(html, otherRegex: notImgHtmlRegex)

        let nsHtml = keepImgHtml as NSString
        let matches = formatImagePattern.matches(in: keepImgHtml, range: NSRange(location: 0, length: nsHtml.length))
        guard !matches.isEmpty else {
            return keepImgHtml
        }

        var appendPos = 0
        var result = ""
        result.reserveCapacity(keepImgHtml.utf8.count)

        for match in matches {
            let matchRange = match.range
            if matchRange.location > appendPos {
                result += nsHtml.substring(with: NSRange(location: appendPos, length: matchRange.location - appendPos))
            }
            var param = ""
            var targetURL = ""
            if match.numberOfRanges > 1 && match.range(at: 1).location != NSNotFound {
                let group1 = nsHtml.substring(with: match.range(at: 1))
                let paramMatches = paramPattern.matches(in: group1, range: NSRange(location: 0, length: (group1 as NSString).length))
                if let firstParam = paramMatches.first {
                    let nsGroup1 = group1 as NSString
                    targetURL = nsGroup1.substring(to: firstParam.range.location)
                    param = "," + nsGroup1.substring(from: firstParam.range.location + firstParam.range.length)
                } else {
                    targetURL = group1
                }
            } else if match.numberOfRanges > 2 && match.range(at: 2).location != NSNotFound {
                targetURL = nsHtml.substring(with: match.range(at: 2))
            } else if match.numberOfRanges > 3 && match.range(at: 3).location != NSNotFound {
                targetURL = nsHtml.substring(with: match.range(at: 3))
            }

            let absoluteURL = getAbsoluteURL(redirectURL: redirectURL, relativePath: targetURL) + param
            result += "<img src=\"\(absoluteURL)\">"
            appendPos = matchRange.location + matchRange.length
        }
        if appendPos < nsHtml.length {
            result += nsHtml.substring(from: appendPos)
        }
        return result
    }

    /// Convenience overload accepting redirectURL as a string, correctly splitting Legado options without breaking commas in URLs.
    public static func formatKeepImg(_ html: String?, redirectURLString: String?) -> String {
        guard let redirectURLString else {
            return formatKeepImg(html, redirectURL: nil)
        }
        let cleanBase = LegadoURLOptionSplitter.splitRawURLOptions(redirectURLString).url
        guard let url = URL(string: cleanBase) else {
            return formatKeepImg(html, redirectURL: nil)
        }
        return formatKeepImg(html, redirectURL: url)
    }
}
