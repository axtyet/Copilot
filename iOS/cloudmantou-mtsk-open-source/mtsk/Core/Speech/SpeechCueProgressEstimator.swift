import Foundation

/// Maps audio time and system speech ranges to a position among the cue's visible characters.
struct SpeechCueProgressEstimator {
    private struct Boundary {
        let stringIndex: String.Index
        let utf16Offset: Int
        let weight: Double
    }

    private let startIndex: String.Index
    private let boundaries: [Boundary]

    init(text: String) {
        startIndex = text.startIndex
        var boundaries: [Boundary] = []
        var utf16Offset = 0
        var weight = 0.0
        for index in text.indices {
            let end = text.index(after: index)
            let units = text[index..<end].utf16
            utf16Offset += units.count
            guard let first = units.first else { continue }
            let duration = Self.weight(of: first)
            // Space stays in the text, but does not advance the audible highlight.
            guard duration > 0 else { continue }
            weight += duration
            boundaries.append(Boundary(stringIndex: end, utf16Offset: utf16Offset, weight: weight))
        }
        self.boundaries = boundaries
    }

    var characterCount: Int { boundaries.count }

    func textRange(for characters: Range<Int>) -> Range<String.Index> {
        boundary(after: characters.lowerBound)..<boundary(after: characters.upperBound)
    }

    private func boundary(after count: Int) -> String.Index {
        count == 0 ? startIndex : boundaries[count - 1].stringIndex
    }

    func position(atPlaybackTime time: TimeInterval, start: TimeInterval?, end: TimeInterval?) -> Double {
        guard let start, let end, end > start, let last = boundaries.last, time.isFinite,
              start.isFinite, end.isFinite, time > start else { return 0 }
        guard time < end else { return Double(characterCount) }
        let targetWeight = last.weight * ((time - start) / (end - start))
        guard let index = boundaries.firstIndex(where: { $0.weight > targetWeight }) else {
            return Double(characterCount)
        }
        let before = index == 0 ? 0 : boundaries[index - 1].weight
        let withinCharacter = (targetWeight - before) / (boundaries[index].weight - before)
        return Double(index) + withinCharacter
    }

    /// System speech ranges use absolute chapter UTF-16 offsets. Never split a grapheme.
    func position(in cueRange: NSRange, spokenRange: NSRange?) -> Double {
        guard let spokenRange, NSIntersectionRange(cueRange, spokenRange).length > 0 else { return 0 }
        let relativeEnd = min(NSMaxRange(spokenRange), NSMaxRange(cueRange)) - cueRange.location
        return Double(boundaries.firstIndex(where: { $0.utf16Offset > relativeEnd }) ?? characterCount)
    }

    /// Relative pronunciation weights, including punctuation pauses and shorter Latin sounds.
    private static func weight(of unit: unichar) -> Double {
        switch unit {
        case 0x20, 0x09, 0x0A, 0x0D, 0x3000, 0xA0:
            return 0
        case 0xFF0C, 0x3001, 0x002C, 0xFF1A, 0x003A, 0x00B7, 0x30FB: // ，、,：:·・
            return 0.6
        case 0x3002, 0xFF01, 0xFF1F, 0x0021, 0x003F, 0xFF1B, 0x003B, 0x2026, 0x002E: // 。！？!?；;….
            return 1
        case 0x201C, 0x201D, 0x2018, 0x2019, 0x300C, 0x300D, 0x300E, 0x300F,
             0xFF08, 0xFF09, 0x0028, 0x0029, 0x300A, 0x300B, 0x0022, 0x0027:
            return 0.1
        default:
            return unit < 0x80 ? 0.35 : 1
        }
    }
}

/// The leading edge spans at most three characters and reaches full color at the end of the cue.
struct SpeechCueHighlightBand {
    let completedCount: Int
    let fading: Range<Int>
    private let front: Double
    private let width: Double

    init(position: Double, count: Int) {
        let length = Double(count)
        let position = position.isNaN ? 0 : min(max(position, 0), length)
        width = min(3, max(length, 1))
        front = count == 0 ? 0 : position + (width - 1) * (position / length)
        completedCount = min(count, max(0, Int((front - width).rounded(.down)) + 1))
        fading = completedCount..<min(count, Int(front.rounded(.up)))
    }

    func intensity(at index: Int) -> Double {
        let fraction = min(max((front - Double(index)) / width, 0), 1)
        return fraction * fraction * (3 - 2 * fraction)
    }
}

/// Smooths only confirmed system-speech updates. A backward update resets immediately.
struct SpeechCueHighlightTransition {
    private var start: Double
    private(set) var target: Double
    private var startTime: TimeInterval = 0
    private var duration: TimeInterval = 0

    init(position: Double) {
        start = position
        target = position
    }

    func position(at time: TimeInterval) -> Double {
        guard duration > 0 else { return start }
        let fraction = min(max((time - startTime) / duration, 0), 1)
        return start + (target - start) * fraction
    }

    mutating func update(to position: Double, playing: Bool, reduceMotion: Bool, at time: TimeInterval) {
        guard position >= target, !reduceMotion else {
            self = Self(position: position)
            return
        }
        start = self.position(at: time)
        target = position
        startTime = time
        duration = playing ? 0.1 : 0
    }
}
