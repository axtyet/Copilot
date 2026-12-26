import Foundation

enum SkipSource: String, Codable, Sendable, Equatable {
    case aniskip
}

enum SkipKind: String, Codable, Sendable, Equatable {
    case opening
    case ending

    var label: String { self == .opening ? String(localized: "片头") : String(localized: "片尾") }
}

struct SkipRange: Codable, Sendable, Equatable {
    let start: Double
    let end: Double
    let source: SkipSource

    var length: Double { end - start }

    func contains(_ seconds: Double) -> Bool {
        seconds >= start && seconds < end
    }

    func isSame(_ other: SkipRange) -> Bool {
        abs(other.start - start) < 0.05 && abs(other.end - end) < 0.05 && other.source == source
    }
}

struct SkipSegments: Sendable, Equatable {
    var opening: SkipRange?
    var ending: SkipRange?

    static let empty = SkipSegments()

    var isEmpty: Bool { opening == nil && ending == nil }

    func activeAt(_ seconds: Double) -> (kind: SkipKind, range: SkipRange)? {
        if let opening, opening.contains(seconds) { return (.opening, opening) }
        if let ending, ending.contains(seconds) { return (.ending, ending) }
        return nil
    }

    func upcomingAt(_ seconds: Double, lead: Double) -> (kind: SkipKind, range: SkipRange)? {
        func startsSoon(_ range: SkipRange?) -> Bool {
            guard let range else { return false }
            return seconds < range.start && range.start - seconds <= lead
        }
        if startsSoon(opening) { return (.opening, opening!) }
        if startsSoon(ending) { return (.ending, ending!) }
        return nil
    }
}
