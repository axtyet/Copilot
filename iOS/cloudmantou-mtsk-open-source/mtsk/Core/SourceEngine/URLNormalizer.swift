//
//  URLNormalizer.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Foundation

struct URLNormalizer {
    func absoluteURL(base: String, path: String?) -> String? {
        guard let raw = canonicalURLCandidate(path) else {
            return nil
        }
        let sanitized = sanitizeMalformedAbsoluteURL(repairOverEscapedPercentEncoding(raw))
        if sanitized.hasPrefix("http://") || sanitized.hasPrefix("https://") || sanitized.hasPrefix("file://") || sanitized.hasPrefix("data:") {
            // sourceString: iOS 15/16 return nil for raw CJK/space where 17+
            // encodes it, which left the URL unencoded downstream.
            guard let absolute = URL(sourceString: sanitized)?.absoluteString else {
                return sanitized
            }
            return repairOverEscapedPercentEncoding(absolute)
        }
        let baseURL = URL(sourceString: base)
        if sanitized.hasPrefix("//") {
            // NetworkUtils.getAbsoluteURL uses URL(base, relativePath): a network-path
            // reference inherits HTTP/HTTPS instead of silently upgrading an HTTP-only source.
            let baseScheme = baseURL?.scheme?.lowercased()
            let scheme = baseScheme == "http" ? "http" : "https"
            let absolute = "\(scheme):\(sanitized)"
            return URL(sourceString: absolute)?.absoluteString ?? absolute
        }

        guard let baseURL else {
            return sanitized
        }
        if sanitized.hasPrefix("/") {
            guard var absoluteComponents = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
                  let relativeComponents = URLComponents(sourceString: sanitized) else {
                return sanitized
            }
            absoluteComponents.percentEncodedPath = relativeComponents.percentEncodedPath
            absoluteComponents.percentEncodedQuery = relativeComponents.percentEncodedQuery
            absoluteComponents.fragment = relativeComponents.fragment
            return absoluteComponents.url?.absoluteString ?? sanitized
        }
        guard let resolved = URL(sourceString: sanitized, relativeTo: baseURL)?.absoluteURL.absoluteString else {
            return sanitized
        }
        // Foundation can escape valid percent triplets again while resolving
        // a relative URL whose query also contains raw Unicode (c80: `%E6...`
        // became `%25E6...`). Match the same over-escape repair used before
        // URL construction so captured AnalyzeUrl query bytes stay intact.
        return repairOverEscapedPercentEncoding(resolved)
    }

    func repairOverEscapedPercentEncoding(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.range(of: "%25", options: .caseInsensitive) != nil else {
            return trimmed
        }
        let repaired = trimmed.replacingOccurrences(
            of: #"(?i)%25(?=[0-9a-f]{2})"#,
            with: "%",
            options: .regularExpression
        )
        guard repaired != trimmed else {
            return trimmed
        }
        return repaired
    }

    func canonicalURLCandidate(_ path: String?) -> String? {
        guard var raw = path?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        raw = replacingEncodedLineBreaks(in: raw)
            .replacingOccurrences(of: "\\r\\n", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\r", with: "\n")
        let lines = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard lines.count > 1 else {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let firstURL = lines.first(where: isLikelyURLCandidate) {
            return firstURL
        }
        return lines.first
    }

    private func sanitizeMalformedAbsoluteURL(_ raw: String) -> String {
        let lowered = raw.lowercased()
        guard lowered.hasPrefix("http://") || lowered.hasPrefix("https://") else {
            return raw
        }
        guard raw.count > 8 else {
            return raw
        }

        let secondScanStart = raw.index(raw.startIndex, offsetBy: 8)
        let secondHTTP = lowered.range(of: "http://", options: [], range: secondScanStart..<lowered.endIndex)?.lowerBound
        let secondHTTPS = lowered.range(of: "https://", options: [], range: secondScanStart..<lowered.endIndex)?.lowerBound
        guard let secondScheme = [secondHTTP, secondHTTPS].compactMap({ $0 }).min() else {
            return raw
        }

        let firstSegment = raw[..<secondScheme]
        if firstSegment.contains("?") || firstSegment.contains("#") {
            return raw
        }
        return String(raw[secondScheme...])
    }

    private func replacingEncodedLineBreaks(in raw: String) -> String {
        var output = raw
        for token in ["%0D%0A", "%0A", "%0D", "%5Cr%5Cn", "%5Cn", "%5Cr"] {
            output = output.replacingOccurrences(of: token, with: "\n", options: .caseInsensitive)
        }
        return output
    }

    private func isLikelyURLCandidate(_ value: String) -> Bool {
        let lowered = value.lowercased()
        if lowered.hasPrefix("http://") || lowered.hasPrefix("https://") || lowered.hasPrefix("file://") || lowered.hasPrefix("//") || lowered.hasPrefix("/") {
            return true
        }
        if value.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
            return false
        }
        return value.contains("/") || value.contains(".") || value.contains("?") || value.contains("=")
    }
}
