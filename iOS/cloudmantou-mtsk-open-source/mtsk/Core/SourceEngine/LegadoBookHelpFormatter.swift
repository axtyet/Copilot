import Foundation

/// The narrow name/author projection performed by Android's BookHelp.
///
/// This belongs at the final BookList/BookInfo field boundary.  It is not a
/// generic rule-parser transform: raw rule values remain available to the
/// analyzer and URL handling remains unchanged.
enum LegadoBookHelpFormatter {
    private static let authorPattern = #"^\s*作\s*者[:：\s]+|\s+著"#
    private static let namePattern = #"\s+作\s*者.*|\s+\S+\s+著"#

    /// Mirrors `BookHelp.formatBookAuthor`.
    static func author(_ raw: String) -> String {
        trimAndroidWhitespace(
            raw.replacingOccurrences(
                of: authorPattern,
                with: "",
                options: .regularExpression
            )
        )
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
