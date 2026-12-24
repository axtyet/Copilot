//
//  MTSKCJKTypesetter.swift
//  mtsk
//
//  「精排」中文排印：相邻标点挤压、段首开始夹注符挤压、优先推入式避头尾、页底对齐。
//  规则取自 W3C clreq 与阅文 YUX 公开的移动阅读排印方案，微信读书的翻页版式同样做到页底对齐。
//
//  约束：只改属性（kern / 段落样式），绝不改字符。朗读 Cue、进度与选区都按 UTF-16 偏移定位。
//

import CoreGraphics
import CoreText
import Foundation
import UIKit

/// 正文排版算法。存储值即 rawValue，`reader.typeset.style`。
public enum ReaderTypesetStyle: Int, CaseIterable, Identifiable, Sendable {
    /// 现有 CoreText 排版，逐像素不变。
    case classic = 0
    /// 中文精排：标点挤压 + 推入避头尾 + 页底对齐。
    case refined = 1

    public var id: Int { rawValue }

    var title: String {
        switch self {
        case .classic: return "经典"
        case .refined: return "精排"
        }
    }

    var detail: String {
        switch self {
        case .classic: return "系统排版，与之前完全一致"
        case .refined: return "标点挤压、推入避头尾、页底对齐"
        }
    }
}

enum MTSKCJKTypesetter {
    /// 标在非章末页切片首字符上：渲染时把页底剩余高度分到行间，末行落到页底基线。
    static let verticalJustifyAttribute = NSAttributedString.Key("mtsk.reader.vertical-justify")

    /// 结束类标点：字面靠左，右侧留白可挤压。问号、叹号、冒号、分号字面位置随字体变化大，不参与。
    static let closingPunctuation: Set<unichar> = Set("，。、．」』）》〉】〕〗］｝".utf16)
    /// 开始类标点：字面靠右，左侧留白可挤压。
    static let openingPunctuation: Set<unichar> = Set("「『（《〈【〔〖［｛".utf16)
    /// 避头标点：不能出现在行首。
    static let noLineStart: Set<unichar> = closingPunctuation.union("！？：；…—·・".utf16).union("”’".utf16)

    /// 标在切片最后一个字符上：这一页在段落中间结束。单独排这一页时 CoreText 会把它当段尾、不做两端对齐，
    /// 页底末行因此参差；渲染时按列宽补做两端对齐（整章分页时这一行本来就是对齐的）。
    static let continuesAttribute = NSAttributedString.Key("mtsk.reader.continues-paragraph")

    /// 超长段落只做挤压，不做逐行推入模拟，避免单段极端文本拖慢分页。
    static let pushInParagraphLimit = 4000
    /// 每个标点最多压掉半个字宽。
    static let maxCompressionEm: CGFloat = 0.5
    /// 相邻标点挤压后至少保留的留白，防止字面粘连。
    static let minimumGapEm: CGFloat = 0.12
    /// 中日韩汉字与拉丁字母/阿拉伯数字之间的视觉微间距（clreq 建议 1/6～1/4 em）。
    static let cjkLatinSpacingEm: CGFloat = 0.15
    /// 精排模式下的英文连字符断词权重，缓解中英混排或英文段落行尾大段留白。
    static let refinedHyphenationFactor: Float = 0.8

    // MARK: - Entry

    /// 对整章富文本执行精排。`lineWidth` 是排版列宽（与分页、渲染用的 path 宽度一致）。
    static func apply(to text: NSMutableAttributedString, lineWidth: CGFloat) {
        guard text.length > 0, lineWidth > 1 else { return }
        let string = text.string
        let source = string as NSString
        var metrics = GlyphMetricsCache()
        var compressed: [Int: CGFloat] = [:]

        var location = 0
        while location < source.length {
            var start = 0, end = 0, contentsEnd = 0
            source.getParagraphStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            let contents = NSRange(location: start, length: contentsEnd - start)
            if contents.length > 0, !containsInlineMedia(text, in: contents) {
                let hasPunctuation = containsCompressiblePunctuation(source, in: contents)
                applyCJKLatinAutoSpacing(text, source: source, in: contents)
                if hasPunctuation {
                    compressAdjacentPunctuation(text, source: source, in: contents, metrics: &metrics, compressed: &compressed)
                    compressParagraphStartOpening(text, source: source, paragraph: NSRange(location: start, length: end - start), metrics: &metrics)
                    if contents.length <= pushInParagraphLimit {
                        pushInLineBreaks(text, source: source, in: contents, lineWidth: lineWidth, metrics: &metrics, compressed: &compressed)
                    }
                }
                MTSKEnglishHyphenation.markBreaks(in: text, source: string, paragraph: contents, width: lineWidth)
            }
            guard end > location else { break }
            location = end
        }
    }

    /// 给非末页的切片打上页底对齐标记。带插图的页不对齐（插图高度不可拉伸，行间会被拉得过开）。
    static func markVerticalJustify(_ slice: NSAttributedString) -> NSAttributedString {
        guard slice.length > 0, !containsInlineMedia(slice, in: NSRange(location: 0, length: slice.length)) else { return slice }
        let marked = NSMutableAttributedString(attributedString: slice)
        marked.addAttribute(verticalJustifyAttribute, value: true, range: NSRange(location: 0, length: 1))
        return marked
    }

    /// 页底对齐：返回调整后的行原点（CoreText 坐标，原点在左下）。不满足条件时原样返回。
    /// 剩余高度按「段间 3 : 行间 1」分配，段落节奏不变。
    static func verticallyJustifiedOrigins(
        lines: [CTLine],
        origins: [CGPoint],
        string: NSString,
        frameMinY: CGFloat,
        offsets: MTSKHyphenationOffsets = .init()
    ) -> [CGPoint] {
        guard lines.count >= 3, lines.count == origins.count else { return origins }
        var descent: CGFloat = 0
        var ascent: CGFloat = 0
        CTLineGetTypographicBounds(lines[lines.count - 1], &ascent, &descent, nil)
        let extra = origins[origins.count - 1].y - descent - frameMinY
        // 剩余超过约三行说明这页本就排不满（例如后面紧跟大图），不拉伸。
        guard extra > 0.5, extra <= (ascent + descent) * 3 else { return origins }

        var weights: [CGFloat] = [0]
        for index in 1..<lines.count {
            let previous = CTLineGetStringRange(lines[index - 1])
            let lastChar = previous.location + previous.length - 1
            let endsParagraph = lastChar >= 0 && lastChar < string.length
                && isParagraphSeparator(string.character(at: lastChar)) && !offsets.isInserted(at: lastChar)
            weights.append(endsParagraph ? 3 : 1)
        }
        let total = weights.reduce(0, +)
        guard total > 0 else { return origins }

        var shift: CGFloat = 0
        var adjusted = origins
        for index in 1..<adjusted.count {
            shift += extra * weights[index] / total
            adjusted[index].y -= shift
        }
        return adjusted
    }

    /// 续段末行两端对齐：返回替换后的末行；不需要或做不到时返回 nil。
    static func justifiedContinuationLine(
        lines: [CTLine],
        origins: [CGPoint],
        attributedString: NSAttributedString,
        frameWidth: CGFloat,
        offsets: MTSKHyphenationOffsets = .init()
    ) -> CTLine? {
        guard let last = lines.last, lines.count == origins.count, attributedString.length > 0,
              attributedString.attribute(continuesAttribute, at: attributedString.length - 1, effectiveRange: nil) != nil else { return nil }
        let range = CTLineGetStringRange(last)
        guard range.location + range.length == attributedString.length,
              let style = attributedString.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
              style.alignment == .justified else { return nil }
        let string = attributedString.string as NSString
        let startsParagraph = range.location == 0 || (isParagraphSeparator(string.character(at: range.location - 1))
            && !offsets.isInserted(at: range.location - 1))
        let indent = startsParagraph ? style.firstLineHeadIndent : style.headIndent
        let tail = style.tailIndent > 0 ? frameWidth - style.tailIndent : -min(style.tailIndent, 0)
        let width = frameWidth - indent - tail
        let natural = CGFloat(CTLineGetTypographicBounds(last, nil, nil, nil)) - CGFloat(CTLineGetTrailingWhitespaceWidth(last))
        // 只补很小的空隙；差得多说明这一行本就不满（例如紧跟插图），拉开反而难看。
        guard width > 0, natural < width - 0.5, natural >= width * 0.85 else { return nil }
        return CTLineCreateJustifiedLine(last, 1.0, Double(width))
    }

    // MARK: - A. 相邻标点挤压

    private static func compressAdjacentPunctuation(
        _ text: NSMutableAttributedString,
        source: NSString,
        in range: NSRange,
        metrics: inout GlyphMetricsCache,
        compressed: inout [Int: CGFloat]
    ) {
        let upper = range.location + range.length
        var index = range.location
        while index + 1 < upper {
            let a = source.character(at: index)
            let b = source.character(at: index + 1)
            guard isPunctuation(a), isPunctuation(b),
                  let fa = font(in: text, at: index), let fb = font(in: text, at: index + 1) else {
                index += 1
                continue
            }
            let em = fa.pointSize
            let slack = metrics.blanks(for: a, font: fa).right + metrics.blanks(for: b, font: fb).left
            let amount = min(maxCompressionEm * em, slack - minimumGapEm * em)
            if amount >= 0.2 * em {
                addKern(-amount, to: text, at: index)
                compressed[index, default: 0] += amount
            }
            index += 1
        }
    }

    // MARK: - B. 段首开始夹注符

    private static func compressParagraphStartOpening(
        _ text: NSMutableAttributedString,
        source: NSString,
        paragraph: NSRange,
        metrics: inout GlyphMetricsCache
    ) {
        var first = paragraph.location
        let upper = paragraph.location + paragraph.length
        while first < upper, isSpace(source.character(at: first)) { first += 1 }
        guard first < upper else { return }
        let char = source.character(at: first)
        guard openingPunctuation.contains(char), let font = font(in: text, at: first) else { return }
        let left = metrics.blanks(for: char, font: font).left
        let amount = min(maxCompressionEm * font.pointSize, left - 0.04 * font.pointSize)
        guard amount > 0.1 * font.pointSize else { return }
        let style = (text.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle)?
            .mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        style.firstLineHeadIndent -= amount
        text.addAttribute(.paragraphStyle, value: style, range: paragraph)
    }

    // MARK: - C. 优先推入式避头尾

    /// 对每一行：CoreText 因避头规则把字推到下一行（推出）时，先尝试压缩本行标点把避头标点拉回本行（推入）。
    /// 压缩量按各标点剩余可压空间加权平均分摊；复核断点不符就撤销，保留推出。
    private static func pushInLineBreaks(
        _ text: NSMutableAttributedString,
        source: NSString,
        in range: NSRange,
        lineWidth: CGFloat,
        metrics: inout GlyphMetricsCache,
        compressed: inout [Int: CGFloat]
    ) {
        guard let style = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle else { return }
        var typesetter = makeTypesetter(text, range: range)
        let length = range.length
        var position = 0
        var isFirstLine = true

        while position < length {
            let indent = isFirstLine ? style.firstLineHeadIndent : style.headIndent
            let width = Double(lineWidth - indent + min(style.tailIndent, 0))
            guard width > 1 else { return }
            let legal = CTTypesetterSuggestLineBreak(typesetter, position, width)
            let fits = CTTypesetterSuggestClusterBreak(typesetter, position, width)
            defer { isFirstLine = false }

            if legal > 0, legal < fits, position + fits < length,
               noLineStart.contains(source.character(at: range.location + position + fits)) {
                var target = position + fits
                while target < length, noLineStart.contains(source.character(at: range.location + target)), target - position - fits < 2 {
                    target += 1
                }
                if let applied = tryPushIn(text, source: source, paragraph: range, lineStart: position, lineEnd: target,
                                           width: CGFloat(width), metrics: &metrics, compressed: compressed) {
                    let candidate = makeTypesetter(text, range: range)
                    if CTTypesetterSuggestLineBreak(candidate, position, width) == target - position {
                        typesetter = candidate
                        for (index, amount) in applied { compressed[index, default: 0] += amount }
                        position = target
                        continue
                    }
                    for (index, amount) in applied { addKern(amount, to: text, at: index) }
                }
            }
            position += max(legal, 1)
        }
    }

    /// 返回施加的压缩量（正数，单位 pt）；不可行时不改动并返回 nil。
    private static func tryPushIn(
        _ text: NSMutableAttributedString,
        source: NSString,
        paragraph: NSRange,
        lineStart: Int,
        lineEnd: Int,
        width: CGFloat,
        metrics: inout GlyphMetricsCache,
        compressed: [Int: CGFloat]
    ) -> [(Int, CGFloat)]? {
        let lineRange = NSRange(location: paragraph.location + lineStart, length: lineEnd - lineStart)
        let line = CTLineCreateWithAttributedString(text.attributedSubstring(from: lineRange) as CFAttributedString)
        let natural = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) - CGFloat(CTLineGetTrailingWhitespaceWidth(line))
        let overflow = natural - width
        guard overflow > 0 else { return nil }

        var slots: [(index: Int, capacity: CGFloat)] = []
        let upper = lineRange.location + lineRange.length
        for index in lineRange.location..<upper {
            let char = source.character(at: index)
            guard let font = font(in: text, at: index) else { continue }
            let em = font.pointSize
            var capacity: CGFloat = 0
            if closingPunctuation.contains(char) {
                capacity += metrics.blanks(for: char, font: font).right
            }
            if index + 1 < upper, openingPunctuation.contains(source.character(at: index + 1)),
               let next = self.font(in: text, at: index + 1) {
                capacity += metrics.blanks(for: source.character(at: index + 1), font: next).left
            }
            capacity = min(capacity, maxCompressionEm * em) - compressed[index, default: 0] - 0.04 * em
            if capacity > 0.05 * em { slots.append((index, capacity)) }
        }
        let total = slots.reduce(0) { $0 + $1.capacity }
        // 多压 0.5pt 余量，抵消 CoreText 宽度累加的浮点误差。
        let needed = overflow + 0.5
        guard total >= needed else { return nil }

        var applied: [(Int, CGFloat)] = []
        for slot in slots {
            let amount = needed * slot.capacity / total
            addKern(-amount, to: text, at: slot.index)
            applied.append((slot.index, amount))
        }
        return applied
    }

    // MARK: - A0. 中英/数字混排微间距

    private static func applyCJKLatinAutoSpacing(
        _ text: NSMutableAttributedString,
        source: NSString,
        in range: NSRange
    ) {
        var previous: (kind: Script, range: NSRange)?
        var offset = range.location
        for character in source.substring(with: range) {
            let span = NSRange(location: offset, length: character.utf16.count)
            let kind = script(of: character)
            if let previous, let kind, previous.kind != kind, let font = font(in: text, at: previous.range.location) {
                addKern(font.pointSize * cjkLatinSpacingEm, to: text, at: previous.range.location, length: previous.range.length)
            }
            previous = kind.map { ($0, span) }
            offset = NSMaxRange(span)
        }
    }

    private enum Script { case cjk, latinOrDigit }

    private static func script(of character: Character) -> Script? {
        guard let value = character.unicodeScalars.first?.value else { return nil }
        switch value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F, 0x30000...0x3347F,
             0x3040...0x30FF, 0xAC00...0xD7A3:
            return .cjk
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x00C0...0x024F, 0x1E00...0x1EFF:
            return character.isLetter || character.isNumber ? .latinOrDigit : nil
        default:
            return nil
        }
    }

    // MARK: - Helpers

    private static func makeTypesetter(_ text: NSAttributedString, range: NSRange) -> CTTypesetter {
        CTTypesetterCreateWithAttributedString(text.attributedSubstring(from: range) as CFAttributedString)
    }

    private static func addKern(_ delta: CGFloat, to text: NSMutableAttributedString, at index: Int, length: Int = 1) {
        let current = (text.attribute(.kern, at: index, effectiveRange: nil) as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
        text.addAttribute(.kern, value: current + delta, range: NSRange(location: index, length: length))
    }

    private static func font(in text: NSAttributedString, at index: Int) -> UIFont? {
        text.attribute(.font, at: index, effectiveRange: nil) as? UIFont
    }

    private static func isPunctuation(_ char: unichar) -> Bool {
        closingPunctuation.contains(char) || openingPunctuation.contains(char)
    }

    private static func isSpace(_ char: unichar) -> Bool {
        char == 0x20 || char == 0x3000 || char == 0x09 || char == 0xA0
    }

    private static func isParagraphSeparator(_ char: unichar) -> Bool {
        char == 0x0A || char == 0x0D || char == 0x2029 || char == 0x2028
    }

    private static func containsCompressiblePunctuation(_ source: NSString, in range: NSRange) -> Bool {
        for index in range.location..<(range.location + range.length) where isPunctuation(source.character(at: index)) {
            return true
        }
        return false
    }

    private static func containsInlineMedia(_ text: NSAttributedString, in range: NSRange) -> Bool {
        var found = false
        text.enumerateAttribute(ReaderInlineMedia.attribute, in: range) { value, _, stop in
            if value != nil { found = true; stop.pointee = true }
        }
        return found
    }

    /// 标点字面两侧留白（pt），按实际字体的字形包围盒量取，而不是假设大陆规范的位置：
    /// 繁体字体的句读居中，量出来的右侧留白自然变小，不会把字面压进下一个字。
    struct GlyphMetricsCache {
        private var cache: [String: (left: CGFloat, right: CGFloat)] = [:]

        mutating func blanks(for char: unichar, font: UIFont) -> (left: CGFloat, right: CGFloat) {
            let key = "\(font.fontName)|\(font.pointSize)|\(char)"
            if let cached = cache[key] { return cached }
            let value = Self.measure(char, font: font as CTFont)
            cache[key] = value
            return value
        }

        private static func measure(_ char: unichar, font: CTFont) -> (left: CGFloat, right: CGFloat) {
            var characters = [char]
            var glyphs = [CGGlyph](repeating: 0, count: 1)
            var resolved = font
            if !CTFontGetGlyphsForCharacters(font, &characters, &glyphs, 1) {
                resolved = CTFontCreateForString(font, String(utf16CodeUnits: characters, count: 1) as CFString, CFRange(location: 0, length: 1))
                guard CTFontGetGlyphsForCharacters(resolved, &characters, &glyphs, 1) else { return (0, 0) }
            }
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(resolved, .horizontal, &glyphs, &advance, 1)
            let em = CTFontGetSize(resolved)
            // 半角（比例宽）标点本身没有可挤压的留白。
            guard advance.width >= em * 0.85 else { return (0, 0) }
            let ink = CTFontGetBoundingRectsForGlyphs(resolved, .horizontal, &glyphs, nil, 1)
            guard !ink.isNull, ink.width > 0 else { return (0, 0) }
            return (max(0, ink.minX), max(0, advance.width - ink.maxX))
        }
    }
}
