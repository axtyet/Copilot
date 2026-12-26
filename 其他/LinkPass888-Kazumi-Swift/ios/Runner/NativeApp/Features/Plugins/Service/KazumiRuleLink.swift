import Foundation

struct KazumiRuleLinkSegment: Sendable {
    var scheme: String
    var rawPayload: String
}

enum KazumiRuleLinkError: Error, LocalizedError, Sendable {
    case invalidLink
    case invalidEncoding
    case empty
    case invalidPayload

    var errorDescription: String? {
        switch self {
        case .invalidLink: "Invalid Kazumi rule link"
        case .invalidEncoding: "Invalid encoding in Kazumi rule link"
        case .empty: "Kazumi rule link is empty"
        case .invalidPayload: "Invalid Kazumi rule link payload"
        }
    }
}

enum KazumiRuleLink {
    private static let schemePattern = try! NSRegularExpression(
        pattern: "kazumi:(?://)?",
        options: [.caseInsensitive]
    )

    static func encode(json: String) -> String {
        "kazumi://" + Data(json.utf8).base64EncodedString()
    }

    static func segments(in input: String) -> [KazumiRuleLinkSegment] {
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        let matches = schemePattern.matches(in: input, options: [], range: range)
        var segments: [KazumiRuleLinkSegment] = []
        for (index, match) in matches.enumerated() {
            guard let schemeRange = Range(match.range, in: input),
                  let endRange = Range(match.range, in: input) else { continue }
            let payloadEnd: String.Index
            if index + 1 < matches.count,
               let nextStart = Range(matches[index + 1].range, in: input)?.lowerBound {
                payloadEnd = nextStart
            } else {
                payloadEnd = input.endIndex
            }
            segments.append(KazumiRuleLinkSegment(
                scheme: String(input[schemeRange]),
                rawPayload: String(input[endRange.upperBound..<payloadEnd])
            ))
        }
        return segments
    }

    static func decode(_ link: String) throws -> String {
        let input = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = schemePattern.firstMatch(
            in: input,
            options: [.anchored],
            range: NSRange(input.startIndex..<input.endIndex, in: input)
        ), let schemeRange = Range(match.range, in: input),
           schemeRange.lowerBound == input.startIndex else {
            throw KazumiRuleLinkError.invalidLink
        }

        let payload = String(input[schemeRange.upperBound...])
        guard let percentDecoded = payload.removingPercentEncoding else {
            throw KazumiRuleLinkError.invalidEncoding
        }
        var normalizedCharacters = ""
        normalizedCharacters.reserveCapacity(percentDecoded.count)
        for char in percentDecoded {
            if char == " " {
                normalizedCharacters.append("+")
            } else if !char.isWhitespace {
                normalizedCharacters.append(char)
            }
        }
        guard !normalizedCharacters.isEmpty else { throw KazumiRuleLinkError.empty }

        let normalized = normalizedCharacters
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        guard let data = normalizeBase64(normalized).flatMap({ Foundation.Data(base64Encoded: $0) }),
              let json = String(data: data, encoding: .utf8) else {
            throw KazumiRuleLinkError.invalidPayload
        }
        return json
    }

    private static func normalizeBase64(_ value: String) -> String? {
        var normalized = value
        if normalized.count % 4 != 0 {
            guard normalized.count % 4 != 1 else { return nil }
            normalized += String(repeating: "=", count: 4 - normalized.count % 4)
        }
        return normalized
    }
}
