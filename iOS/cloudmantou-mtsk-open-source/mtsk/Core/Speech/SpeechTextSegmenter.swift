//
//  SpeechTextSegmenter.swift
//  mtsk
//
//  Created by Antigravity on 2026/9/18.
//

import Foundation

enum SpeechTextSegmenter {
    private static let silentScalars = CharacterSet.whitespacesAndNewlines
        .union(.punctuationCharacters)
        .union(.controlCharacters)
        .union(CharacterSet(charactersIn: "\u{fffc}"))

    static func hasSpeakableContent(_ text: String) -> Bool {
        text.unicodeScalars.contains { !silentScalars.contains($0) }
    }

    /// Keep UTF-16 positions stable for system speech callbacks and reader page following.
    static func synthesisText(_ text: String) -> String {
        let body = text.replacingOccurrences(of: "\u{fffc}", with: " ")
        guard body.first(where: { $0.isNewline }) != nil else { return body }
        let original = body as NSString
        let output = NSMutableString(string: body)
        original.enumerateSubstrings(in: NSRange(location: 0, length: original.length), options: [.byLines, .reverse]) { line, range, _, _ in
            guard let line, !hasSpeakableContent(line) else { return }
            output.replaceCharacters(in: range, with: String(repeating: " ", count: range.length))
        }
        return output as String
    }

    /// Segments chapter text into natural speech chunks with precise source ranges.
    ///
    /// 全链路坐标统一为 UTF-16 / NSRange（与 Reader 页位置、AVSpeech Range 一致）。
    /// 实现基于字素簇枚举定位 UTF-16 范围：emoji、组合字符不会错位，
    /// 且切分永不打断代理对（surrogate pair）。
    ///
    /// 不变量：`segment.text == (text as NSString).substring(with: segment.sourceUTF16Range)`。
    /// 合并短段落时，range 直接横跨原文分隔符（取原文子串），因此同样精确可重建。
    ///
    /// - Parameters:
    ///   - text: The clean raw chapter content.
    ///   - chapterID: Identifier for the chapter.
    ///   - targetLength: Ideal grapheme count per segment (default ~120).
    ///   - softMaxLength: Upper bound before triggering sentence splitting (default ~240).
    ///   - hardMaxLength: Absolute maximum chunk length (default ~400).
    /// - Returns: An ordered array of `SpeechSegment` items.
    static func segment(
        text: String,
        chapterID: String,
        targetLength: Int = 120,
        softMaxLength: Int = 240,
        hardMaxLength: Int = 400
    ) -> [SpeechSegment] {
        guard !text.isEmpty else { return [] }
        let nsText = text as NSString
        let paragraphs = rawParagraphs(in: nsText)
        guard !paragraphs.isEmpty else { return [] }

        var segments: [SpeechSegment] = []
        var segmentIndex = 0

        // Accumulator spans original separators so merged text stays an exact substring.
        var accStart: Int?
        var accCount = 0
        var accEnd = 0
        var accParagraphIndex = 0

        func flushAccumulator() {
            guard let start = accStart, accEnd > start else { return }
            let range = NSRange(location: start, length: accEnd - start)
            segments.append(SpeechSegment(
                id: "\(chapterID)_\(segmentIndex)",
                chapterID: chapterID,
                sourceParagraphIndex: accParagraphIndex,
                sourceUTF16Range: range,
                text: nsText.substring(with: range)
            ))
            segmentIndex += 1
            accStart = nil
            accCount = 0
        }

        for p in paragraphs {
            if p.trimmedGraphemeCount > softMaxLength {
                // Flush any accumulated short paragraphs first
                flushAccumulator()

                // Split long paragraph into sentence-level chunks
                let subRanges = splitRangeIntoSentences(
                    nsText: nsText,
                    range: p.trimmedRange,
                    targetLength: targetLength,
                    hardMaxLength: hardMaxLength
                )

                for subRange in subRanges {
                    segments.append(SpeechSegment(
                        id: "\(chapterID)_\(segmentIndex)",
                        chapterID: chapterID,
                        sourceParagraphIndex: p.paragraphIndex,
                        sourceUTF16Range: subRange,
                        text: nsText.substring(with: subRange)
                    ))
                    segmentIndex += 1
                }
            } else {
                // Short or medium paragraph: test if it can merge with accumulator
                let potentialCount = accCount + p.trimmedGraphemeCount + (accStart == nil ? 0 : 1)
                if accStart != nil && potentialCount <= targetLength {
                    // Merge into current accumulator (range spans the original separator)
                    accCount = potentialCount
                    accEnd = NSMaxRange(p.trimmedRange)
                } else {
                    // Flush existing accumulator and start new
                    flushAccumulator()
                    accStart = p.trimmedRange.location
                    accEnd = NSMaxRange(p.trimmedRange)
                    accCount = p.trimmedGraphemeCount
                    accParagraphIndex = p.paragraphIndex
                }
            }
        }

        flushAccumulator()
        return segments
    }

    // MARK: - UTF-16 Grapheme Machinery

    struct Grapheme {
        let string: String
        let range: NSRange
    }

    struct RawParagraph {
        let paragraphIndex: Int
        let trimmedRange: NSRange
        let trimmedGraphemeCount: Int
    }

    /// 字素簇枚举（附带各自的 UTF-16 范围），切分点天然落在字符边界上。
    static func graphemes(nsText: NSString, in range: NSRange) -> [Grapheme] {
        guard range.length > 0 else { return [] }
        var out: [Grapheme] = []
        nsText.enumerateSubstrings(in: range, options: .byComposedCharacterSequences) { substr, substrRange, _, _ in
            guard let substr else { return }
            out.append(Grapheme(string: substr, range: substrRange))
        }
        return out
    }

    private static func isTrimmableGrapheme(_ string: String) -> Bool {
        guard let first = string.first else { return true }
        return first.isWhitespace || first.isNewline
    }

    private static func isLineBreakGrapheme(_ string: String) -> Bool {
        string == "\n" || string == "\r" || string == "\r\n"
    }

    /// 按换行切出原始段落，并记录 trim 后的精确 UTF-16 范围。
    /// 注意：range 起点跟随 trim 收缩（修复旧实现 trim 后起点未调整的漂移）。
    static func rawParagraphs(in nsText: NSString) -> [RawParagraph] {
        let fullRange = NSRange(location: 0, length: nsText.length)
        let gs = graphemes(nsText: nsText, in: fullRange)
        guard !gs.isEmpty else { return [] }

        var out: [RawParagraph] = []
        var paragraphStart = 0
        var paragraphIndex = 0

        func flush(end: Int) {
            var lo = paragraphStart
            var hi = end
            while lo < hi, isTrimmableGrapheme(gs[lo].string) { lo += 1 }
            while hi > lo, isTrimmableGrapheme(gs[hi - 1].string) { hi -= 1 }
            guard lo < hi else { return }
            let location = gs[lo].range.location
            let last = gs[hi - 1]
            let range = NSRange(location: location, length: (last.range.location + last.range.length) - location)
            out.append(RawParagraph(
                paragraphIndex: paragraphIndex,
                trimmedRange: range,
                trimmedGraphemeCount: hi - lo
            ))
            paragraphIndex += 1
        }

        for idx in gs.indices where isLineBreakGrapheme(gs[idx].string) {
            flush(end: idx)
            paragraphStart = idx + 1
        }
        if paragraphStart < gs.count {
            flush(end: gs.count)
        }
        return out
    }

    // MARK: - Sentence Splitting

    /// 在给定 UTF-16 范围内按句末标点切分，返回原文绝对坐标的子范围（均为 trim 后的精确子串）。
    static func splitRangeIntoSentences(
        nsText: NSString,
        range: NSRange,
        targetLength: Int,
        hardMaxLength: Int
    ) -> [NSRange] {
        let delimiters: Set<Character> = ["。", "！", "？", "!", "?", "；", ";", "…", "\n", "\r"]
        let closingQuotes: Set<Character> = ["”", "’", "\"", "'", "」", "』", "）", ")", "】"]

        let gs = graphemes(nsText: nsText, in: range)
        guard !gs.isEmpty else { return [] }

        var chunks: [Range<Int>] = []
        var chunkStart = 0
        var i = 0

        while i < gs.count {
            let single = gs[i].string.count == 1
            let char: Character? = single ? gs[i].string.first : nil
            let isDelimiter = char.map { delimiters.contains($0) } ?? false
            let count = i - chunkStart + 1

            if (isDelimiter && count >= targetLength) || count >= hardMaxLength {
                // Include any immediately following closing quote
                var splitEnd = i + 1
                if isDelimiter {
                    while splitEnd < gs.count,
                          gs[splitEnd].string.count == 1,
                          let next = gs[splitEnd].string.first,
                          closingQuotes.contains(next) {
                        splitEnd += 1
                    }
                }
                chunks.append(chunkStart..<splitEnd)
                chunkStart = splitEnd
                i = splitEnd
            } else {
                i += 1
            }
        }

        if chunkStart < gs.count {
            chunks.append(chunkStart..<gs.count)
        }

        var out: [NSRange] = []
        for chunk in chunks {
            var lo = chunk.lowerBound
            var hi = chunk.upperBound
            while lo < hi, isTrimmableGrapheme(gs[lo].string) { lo += 1 }
            while hi > lo, isTrimmableGrapheme(gs[hi - 1].string) { hi -= 1 }
            guard lo < hi else { continue }
            let location = gs[lo].range.location
            let last = gs[hi - 1]
            out.append(NSRange(location: location, length: (last.range.location + last.range.length) - location))
        }

        if out.isEmpty {
            // Fallback: trimmed whole range (never return empty for non-blank input)
            var lo = 0
            var hi = gs.count
            while lo < hi, isTrimmableGrapheme(gs[lo].string) { lo += 1 }
            while hi > lo, isTrimmableGrapheme(gs[hi - 1].string) { hi -= 1 }
            if lo < hi {
                let location = gs[lo].range.location
                let last = gs[hi - 1]
                out.append(NSRange(location: location, length: (last.range.location + last.range.length) - location))
            }
        }
        return out
    }
}
