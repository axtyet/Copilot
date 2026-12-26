import Foundation

enum MediaUtility {
    private static let mediaPattern = try! NSRegularExpression(
        pattern: "(http[s]?://.*?\\.m3u8)|(http[s]?://.*?\\.mp4)",
        options: [.caseInsensitive]
    )

    private static let episodeNumberPattern = try! NSRegularExpression(
        pattern: "第?(\\d+)[话集]?"
    )

    static func decodeVideoSource(_ iframeUrl: String) -> String {
        let decoded = iframeUrl.removingPercentEncoding ?? iframeUrl
        var matched = iframeUrl
        if let components = URLComponents(string: decoded) {
            for item in components.queryItems ?? [] {
                let value = item.value ?? ""
                if isMediaURL(value) {
                    matched = value
                    break
                }
            }
        }
        return encodeFull(matched)
    }

    static func isMediaURL(_ value: String) -> Bool {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return mediaPattern.firstMatch(in: value, options: [], range: range) != nil
    }

    static func encodeFull(_ url: String) -> String {
        var allowed = CharacterSet.urlFragmentAllowed
        allowed.insert(charactersIn: "#%[]")
        return url.addingPercentEncoding(withAllowedCharacters: allowed) ?? url
    }

    static func extractEpisodeNumber(_ input: String) -> Int {
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        guard let match = episodeNumberPattern.firstMatch(in: input, options: [], range: range),
              match.numberOfRanges > 1,
              let numberRange = Range(match.range(at: 1), in: input) else {
            return 0
        }
        return Int(input[numberRange]) ?? 0
    }
}
