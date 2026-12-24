import CoreText
import UIKit

enum MTSKEnglishHyphenation {
    // The marker lives on the preceding source character so it survives a page slice.
    static let breakAfter = NSAttributedString.Key("mtsk.reader.hyphenate-after")
    private static let locale = Locale(identifier: "en_US") as CFLocale
    private static let available = CFStringIsHyphenationAvailableForLocale(locale)
    private static let englishWord = try! NSRegularExpression(pattern: "[A-Za-z]{5}")

    static func markBreaks(in text: NSMutableAttributedString, source chapter: String, paragraph: NSRange, width: CGFloat) {
        guard let style = text.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle,
              style.hyphenationFactor > 0, available,
              englishWord.firstMatch(in: chapter, range: paragraph) != nil else { return }
        let content = text.attributedSubstring(from: paragraph)
        let source = content.string as NSString
        let typesetter = CTTypesetterCreateWithAttributedString(content)
        var start = 0
        while start < content.length {
            let indent = start == 0 ? style.firstLineHeadIndent : style.headIndent
            let right = style.tailIndent > 0 ? style.tailIndent : width + style.tailIndent
            let lineWidth = Double(right - indent)
            guard lineWidth > 1 else { return }
            let length = CTTypesetterSuggestLineBreak(typesetter, start, lineWidth)
            let end = start + length
            guard length > 0, end < content.length else { break }
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: length))
            let occupied = CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)
            let insideWord = isLetter(source.character(at: end - 1)) && isLetter(source.character(at: end))
            if (insideWord || occupied < lineWidth * Double(style.hyphenationFactor)),
               let word = wordRange(in: source, at: end),
               content.attribute(.link, at: end, effectiveRange: nil) == nil {
                let attrs = content.attributes(at: end, effectiveRange: nil)
                let hyphen = CTLineCreateWithAttributedString(NSAttributedString(string: "‐", attributes: attrs))
                let remaining = lineWidth - CTLineGetTypographicBounds(hyphen, nil, nil, nil)
                let fits = start + CTTypesetterSuggestClusterBreak(typesetter, start, max(0, remaining))
                let last = min(fits, NSMaxRange(word) - 2)
                if last >= max(start + 1, word.location + 2) {
                    let point = CFStringGetHyphenationLocationBeforeIndex(source, last + 1,
                        CFRange(location: word.location, length: word.length), 0, locale, nil)
                    if point >= max(start + 1, word.location + 2), insideWord || point > end {
                        text.addAttribute(breakAfter, value: true,
                                          range: NSRange(location: paragraph.location + point - 1, length: 1))
                        start = point
                        continue
                    }
                }
            }
            start = end
        }
    }

    private static func isLetter(_ value: unichar) -> Bool {
        (65...90).contains(value) || (97...122).contains(value)
    }

    private static func wordRange(in source: NSString, at index: Int) -> NSRange? {
        guard isLetter(source.character(at: index)) else { return nil }
        var start = index
        var end = index + 1
        // Avoid treating long unbroken identifiers as English or rescanning them on every line.
        while start > 0, index - start < 64, isLetter(source.character(at: start - 1)) { start -= 1 }
        while end < source.length, end - start <= 64, isLetter(source.character(at: end)) { end += 1 }
        guard (5...64).contains(end - start) else { return nil }
        for boundary in [start - 1, end] where boundary >= 0 && boundary < source.length {
            let value = source.character(at: boundary)
            if isLetter(value) || value == 95 || (48...57).contains(value) { return nil }
        }
        return NSRange(location: start, length: end - start)
    }
}

/// Only Core Text sees the inserted characters. Every reader-facing offset is in the source string.
struct MTSKHyphenatedLayout {
    let text: NSAttributedString
    let offsets: MTSKHyphenationOffsets

    init(_ source: NSAttributedString) {
        var breaks: [Int] = []
        source.enumerateAttribute(MTSKEnglishHyphenation.breakAfter, in: NSRange(location: 0, length: source.length)) { value, range, _ in
            guard value != nil else { return }
            for position in range.location..<NSMaxRange(range) { breaks.append(position + 1) }
        }
        guard !breaks.isEmpty else { text = source; offsets = .init(); return }
        let layout = NSMutableAttributedString(string: "")
        var insertions: [Int] = []
        var start = 0
        for end in breaks {
            layout.append(source.attributedSubstring(from: NSRange(location: start, length: end - start)))
            let attributes = source.attributes(at: end - 1, effectiveRange: nil)
            // Core Text can wrap at a soft hyphen without drawing a glyph. Materialize
            // just the measured breaks, using a line separator within the same paragraph.
            let marks = end == source.length ? "‐" : "‐\u{2028}"
            layout.append(NSAttributedString(string: marks, attributes: attributes))
            insertions.append(end)
            if end < source.length { insertions.append(end) }
            start = end
        }
        layout.append(source.attributedSubstring(from: NSRange(location: start, length: source.length - start)))
        text = layout
        offsets = MTSKHyphenationOffsets(sourceBreaks: insertions)
    }
}

struct MTSKHyphenationOffsets {
    // One source boundary per inserted UTF-16 code unit. The hyphen and line separator share a boundary.
    var sourceBreaks: [Int] = []

    func layoutOffset(forSource offset: Int) -> Int { offset + precedingBreaks(at: offset, inLayout: false) }
    func sourceOffset(forLayout offset: Int) -> Int { offset - precedingBreaks(at: offset, inLayout: true) }

    func isInserted(at index: Int) -> Bool {
        !sourceBreaks.isEmpty && sourceOffset(forLayout: index) == sourceOffset(forLayout: index + 1)
    }

    private func precedingBreaks(at offset: Int, inLayout: Bool) -> Int {
        var low = 0
        var high = sourceBreaks.count
        while low < high {
            let mid = low + (high - low) / 2
            let boundary = sourceBreaks[mid] + (inLayout ? mid + 1 : 0)
            if boundary <= offset { low = mid + 1 } else { high = mid }
        }
        return low
    }
}
