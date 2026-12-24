import Foundation

/// NetworkUtils.getAbsoluteURL's model representation, distinct from the
/// encoded URI used by a transport. Existing percent escapes are opaque:
/// `%252F`, `%2F`, and `/` must never collapse into the same identity.
enum LegadoModelURL {
    static func absolute(base: String, relative: String) -> String {
        let value = relative.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = value.lowercased()
        if lowered.hasPrefix("http://") || lowered.hasPrefix("https://") || lowered.hasPrefix("data:") {
            return value
        }
        if value.hasPrefix("javascript") { return "" }
        let baseValue = String(base.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)[0])
        guard !baseValue.isEmpty else { return value }
        // Encode non-ASCII characters for Foundation's resolver, first
        // protecting *every original percent sign*. A single decode after
        // resolution restores only this temporary encoding, not source data.
        let allowed = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=%")
        func encoded(_ raw: String) -> String? {
            raw.replacingOccurrences(of: "%", with: "%25").addingPercentEncoding(withAllowedCharacters: allowed)
        }
        guard let encodedBase = encoded(baseValue), let baseURL = URL(string: encodedBase),
              let encodedValue = encoded(value),
              let resolved = URL(string: encodedValue, relativeTo: baseURL)?.absoluteURL.absoluteString,
              let restored = resolved.removingPercentEncoding else { return value }
        return restored
    }
}
