import Foundation

/// BookList field projection, not a UI formatter or a generic rule conversion.
enum LegadoSearchBookFieldMaterializer {
    /// Android StringUtils.wordCountFormat(String?): numeric means -?[0-9]+,
    /// parsed as a Java Int. Overflow throws there and leaves SearchBook unset.
    static func wordCount(_ raw: String) -> String? {
        let digits = raw.hasPrefix("-") ? raw.dropFirst() : raw[...]
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) else {
            return raw
        }
        guard let words = Int32(raw) else { return nil }
        guard words > 0 else { return "" }
        guard words > 10_000 else { return "\(words)字" }
        // Match Android's Float multiplication followed by Double division.
        let count = Double(Float(words)) / 10_000
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 1
        formatter.roundingMode = .halfEven
        return formatter.string(from: NSNumber(value: count)).map { $0 + "万字" }
    }
}
