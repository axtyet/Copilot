import Foundation

/// The narrow name/author projection performed by Android's BookHelp.
///
/// This belongs at the final BookList/BookInfo field boundary.  It is not a
/// generic rule-parser transform: raw rule values remain available to the
/// analyzer and URL handling remains unchanged.
enum LegadoBookHelpFormatter {
    private static let authorPattern = #"^\s*作\s*者[:：\s]+|\s+著"#
    private static let namePattern = #"\s+作\s*者.*|\s+\S+\s+著"#
    private static let htmlTagPattern = #"(?is)<[^>]*>"#
    /// Whole non-content blocks, including their contents. Some sources
    /// return the intro as a styled HTML card (`<style>…</style>` plus body
    /// markup); stripping only the tags would leave the CSS itself behind as
    /// visible text. The tag name must end at whitespace, `/` or `>`: a
    /// `\b` boundary would also match the hyphen in a custom element such
    /// as `<style-card>`, deleting its visible text. An unclosed block runs
    /// to the end of the string, the same way a browser would treat the
    /// remainder as raw-text block content. `title` is included so head
    /// contents cannot leak when `head` itself is left unclosed (below).
    private static let nonContentBlockPattern =
        #"(?is)<(style|script|title|noscript|template)(?=[\s/>])[^>]*>.*?(?:</\1(?=[\s/>])[^>]*>|$)"#
    /// `head` ends implicitly where `body` begins, so an omitted `</head>`
    /// must not swallow the intro: the block stops at `</head>` or just
    /// before `<body…>`, and an unclosed `head` with no `body` after it is
    /// not stripped as a block at all (its `style`/`title` contents are
    /// removed by the pattern above, visible text after it is kept).
    private static let headBlockPattern =
        #"(?is)<head(?=[\s/>])[^>]*>.*?(?:</head(?=[\s/>])[^>]*>|(?=<body(?=[\s/>])))"#

    /// Mirrors `BookHelp.formatBookAuthor`, plus HTML tag/entity cleanup:
    /// some sources return `<b>nick</b>` style author fields.
    static func author(_ raw: String) -> String {
        let plain = plainText(raw)
        return trimAndroidWhitespace(
            plain.replacingOccurrences(
                of: authorPattern,
                with: "",
                options: .regularExpression
            )
        )
    }

    /// BookInfo / search intro: strip markup and decode common entities.
    static func intro(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        // Drop style/script/head blocks before `format` runs: it removes
        // the tags themselves, after which the CSS/JS contents could no
        // longer be told apart from intro text.
        return plainText(LegadoHtmlFormatter.format(stripNonContentBlocks(raw)))
    }

    /// Remove HTML tags and decode common named/numeric entities.
    static func plainText(_ raw: String) -> String {
        var text = stripNonContentBlocks(raw).replacingOccurrences(
            of: htmlTagPattern,
            with: "",
            options: .regularExpression
        )
        text = decodeHTMLEntities(text)
        return text
    }

    private static func stripNonContentBlocks(_ raw: String) -> String {
        // Non-content blocks first: a `</head>` or `<body>` string inside
        // CSS/JS must not terminate the head block early.
        raw.replacingOccurrences(
            of: nonContentBlockPattern,
            with: "",
            options: .regularExpression
        ).replacingOccurrences(
            of: headBlockPattern,
            with: "",
            options: .regularExpression
        )
    }

    private static func decodeHTMLEntities(_ raw: String) -> String {
        guard raw.contains("&") else { return raw }
        var text = raw
        let named: [(String, String)] = [
            ("&nbsp;", " "), ("&ensp;", " "), ("&emsp;", " "), ("&thinsp;", ""),
            ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&mdash;", "—"), ("&ndash;", "–"), ("&hellip;", "…"), ("&middot;", "·")
        ]
        for (entity, replacement) in named {
            text = text.replacingOccurrences(of: entity, with: replacement, options: .caseInsensitive)
        }
        text = decodeNumericEntities(text)
        // `&amp;` last so `&amp;lt;` becomes `&lt;`, not `<`.
        return text.replacingOccurrences(of: "&amp;", with: "&", options: .caseInsensitive)
    }

    private static func decodeNumericEntities(_ raw: String) -> String {
        guard raw.contains("&#") else { return raw }
        guard let regex = try? NSRegularExpression(pattern: "&#(?:x([0-9A-Fa-f]+)|([0-9]+));") else {
            return raw
        }
        let ns = raw as NSString
        let matches = regex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return raw }
        var result = ""
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            let hexRange = match.range(at: 1)
            let decRange = match.range(at: 2)
            let scalarValue: UInt32?
            if hexRange.location != NSNotFound {
                scalarValue = UInt32(ns.substring(with: hexRange), radix: 16)
            } else if decRange.location != NSNotFound {
                scalarValue = UInt32(ns.substring(with: decRange), radix: 10)
            } else {
                scalarValue = nil
            }
            if let value = scalarValue, let scalar = UnicodeScalar(value) {
                result.append(Character(String(scalar)))
            } else {
                result += ns.substring(with: match.range)
            }
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            result += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
        }
        return result
    }

    /// Mirrors `BookHelp.formatBookName`.
    static func name(_ raw: String) -> String {
        trimAndroidWhitespace(
            raw.replacingOccurrences(
                of: namePattern,
                with: "",
                options: .regularExpression
            )
        )
    }

    /// Android uses `trim { it <= ' ' }`, which is narrower than Foundation's
    /// Unicode whitespace set.  Keep the boundary behavior explicit.
    private static func trimAndroidWhitespace(_ value: String) -> String {
        let scalars = Array(value.unicodeScalars)
        var lower = 0
        var upper = scalars.count
        while lower < upper, scalars[lower].value <= 0x20 {
            lower += 1
        }
        while upper > lower, scalars[upper - 1].value <= 0x20 {
            upper -= 1
        }
        return String(String.UnicodeScalarView(scalars[lower..<upper]))
    }
}
