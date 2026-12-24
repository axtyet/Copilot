//
//  DiagnosticDescription.swift
//  mtsk
//

import Foundation

/// Log-safe descriptions for diagnostics. Exported logs leave the device,
/// so query values (sessions, keys, keywords) are dropped and only the
/// shape that explains a failure is kept.
enum DiagnosticDescription {
    /// `https://host/path?a=…&b=…` from a raw source URL, without parsing it
    /// through `URL(string:)` (which is exactly what fails on iOS 15/16).
    /// Flags: `options` when a Legado `,{…}` option tail is present,
    /// `raw-non-ascii` when the URL part carries characters a strict
    /// parser rejects unencoded.
    static func url(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "<empty>" }
        let optionRange = trimmed.range(of: #"\s*,\s*(?=\{)"#, options: .regularExpression)
        let urlPart = optionRange.map { String(trimmed[..<$0.lowerBound]) } ?? trimmed
        let beforeFragment = urlPart.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? urlPart
        let pieces = beforeFragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var described = String(pieces.first ?? "")
        if pieces.count > 1 {
            let keys = pieces[1].split(separator: "&").map { pair -> String in
                let name = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                return "\(name)=…"
            }
            described += "?" + keys.joined(separator: "&")
        }
        if described.count > 160 {
            described = String(described.prefix(160)) + "…"
        }
        var flags: [String] = []
        if optionRange != nil { flags.append("options") }
        if URL.encodingInvalidCharacters(in: urlPart) != urlPart { flags.append("raw-non-ascii") }
        return flags.isEmpty ? described : "\(described) [\(flags.joined(separator: ","))]"
    }

    /// `ReaderError.invalidRequestInfo: …` / `NSURLErrorDomain(-1001): …`.
    /// URLs inside messages go through `url(_:)`.
    static func error(_ error: Error) -> String {
        let message = scrubbingURLs(in: error.localizedDescription)
        if let readerError = error as? ReaderError {
            return "ReaderError.\(caseName(of: readerError)): \(clipped(message))"
        }
        if error is CancellationError {
            return "CancellationError"
        }
        let nsError = error as NSError
        return "\(nsError.domain)(\(nsError.code)): \(clipped(message))"
    }

    private static func caseName(of error: ReaderError) -> String {
        let label = String(describing: error)
        return String(label.prefix { $0 != "(" })
    }

    private static func scrubbingURLs(in text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"https?://[^\s"'<>）)，,]+"#) else { return text }
        var output = text
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: output) else { continue }
            output.replaceSubrange(range, with: url(String(output[range])))
        }
        return output
    }

    private static func clipped(_ text: String) -> String {
        text.count > 200 ? String(text.prefix(200)) + "…" : text
    }
}
