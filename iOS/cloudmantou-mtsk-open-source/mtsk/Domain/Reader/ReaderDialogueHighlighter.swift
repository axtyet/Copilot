import Foundation

public struct ReaderDialogueHighlightSettings: Codable, Hashable, Sendable {
    enum Mode: String, Codable, Sendable {
        case solid, alternating, mixed, gradient
    }

    public static let defaultColorHex = "B63730"
    static let defaultColors = [defaultColorHex, "167D78", "8059A9"]
    private static let suggestedColors = defaultColors + ["266BC0", "A45E1E", "B44E78"]

    var enabled: Bool
    var mode: Mode
    var includesQuotationMarks: Bool
    private(set) var colors: [String]
    var colorHex: String { colors[0] }

    public init(enabled: Bool = false) {
        self.init(enabled: enabled, mode: .alternating, colors: Self.defaultColors)
    }

    public init(enabled: Bool = false, colorHex: String) {
        self.init(enabled: enabled, mode: .solid, colors: [colorHex])
    }

    init(enabled: Bool, mode: Mode, colors: [String], includesQuotationMarks: Bool = false) {
        self.enabled = enabled
        self.mode = mode
        self.includesQuotationMarks = includesQuotationMarks
        let valid = colors.compactMap(Self.normalized)
        // A single-color book can switch to any multicolor mode immediately.
        self.colors = valid.count >= 2 ? valid : valid + Self.defaultColors.filter { !valid.contains($0) }
    }

    mutating func setColor(_ hex: String, at index: Int) {
        guard colors.indices.contains(index), let value = Self.normalized(hex) else { return }
        colors[index] = value
    }

    mutating func addColor() {
        let suggested = Self.suggestedColors
        colors.append(suggested.first { !colors.contains($0) } ?? suggested[colors.count % suggested.count])
    }

    mutating func removeColor(at index: Int) {
        guard colors.count > 2, colors.indices.contains(index) else { return }
        colors.remove(at: index)
    }

    private static func normalized(_ colorHex: String) -> String? {
        let value = colorHex.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = value.hasPrefix("#") ? value.dropFirst() : value[...]
        guard digits.count == 6, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return digits.uppercased()
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        let previousColor = try? values.decode(String.self, forKey: .colorHex)
        let rotated = try? values.decode(Bool.self, forKey: .rotateColors)
        let previousMode: Mode = (values.contains(.colorHex) || rotated == false) ? .solid : .alternating
        let mode = (try? values.decode(Mode.self, forKey: .mode)) ?? previousMode
        let palette = (try? values.decode([String].self, forKey: .colors)) ?? [previousColor].compactMap { $0 }
        let includesQuotationMarks = (try? values.decode(Bool.self, forKey: .includesQuotationMarks)) ?? false
        self.init(enabled: enabled, mode: mode, colors: palette, includesQuotationMarks: includesQuotationMarks)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(enabled, forKey: .enabled)
        try values.encode(mode, forKey: .mode)
        try values.encode(colors, forKey: .colors)
        try values.encode(colorHex, forKey: .colorHex)
        try values.encode(includesQuotationMarks, forKey: .includesQuotationMarks)
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, mode, colors, colorHex, rotateColors, includesQuotationMarks
    }
}

/// 对话引号识别。
///
/// 每种引号成对参与配对：中文双引号 `“”`、`「」`、`『』`、`【】` 各自成族；中文单引号 `‘’`
/// 与半角单引号 `'` 各自根据已打开的同类引号判断开闭；半角双引号 `"` 与 `'` 优先嵌套，
/// 只有在没有可配对的同类闭合引号时才按跨类引号收尾，兼容 `他喊 "hello'` 这类写法。
///
/// 配对结果保留嵌套关系。外层引号拥有嵌套层级之外的内容，内层引号拥有自己的内容与引号，
/// 供单色按外层颜色、多色为内层换色以及所有层级的引号着色使用。
enum ReaderDialogueHighlighter {
    private enum QuoteFamily: Equatable {
        case curlyDouble, corner, cornerDouble, lenticular, curlySingle, straightDouble, straightSingle

        var isStraight: Bool { self == .straightDouble || self == .straightSingle }

        /// 开引号与闭引号使用不同的码元：明确的开引号或明确的闭引号。
        init?(openingOnly scalar: UnicodeScalar) {
            switch scalar.value {
            case 0x201C: self = .curlyDouble // “
            case 0x300C: self = .corner // 「
            case 0x300E: self = .cornerDouble // 『
            case 0x3010: self = .lenticular // 【
            default: return nil
            }
        }

        init?(closingOnly scalar: UnicodeScalar) {
            switch scalar.value {
            case 0x201D: self = .curlyDouble // ”
            case 0x300D: self = .corner // 」
            case 0x300F: self = .cornerDouble // 』
            case 0x3011: self = .lenticular // 】
            default: return nil
            }
        }

        /// 开闭同形的码元，角色由扫描状态决定。
        init?(ambiguous scalar: UnicodeScalar) {
            switch scalar.value {
            case 0x2018, 0x2019: self = .curlySingle // ‘ ’
            case 0x0022: self = .straightDouble // "
            case 0x0027: self = .straightSingle // '
            default: return nil
            }
        }
    }

    private struct ScannedQuote {
        enum Kind {
            case opening(QuoteFamily)
            case closing(QuoteFamily)
            case ambiguous(QuoteFamily)
        }

        let location: Int
        let kind: Kind
    }

    private struct OpenQuote {
        let location: Int
        let family: QuoteFamily
    }

    private struct MatchedPair {
        /// 命中的开引号位置（UTF-16 坐标）。
        let openingLocation: Int
        /// 命中的闭引号位置（UTF-16 坐标）。
        let closingLocation: Int

        var content: NSRange {
            NSRange(location: openingLocation + 1, length: closingLocation - openingLocation - 1)
        }
    }

    private final class Node {
        let pair: MatchedPair
        var children: [Node] = []
        var pairIndex = 0
        var depth = 0

        init(pair: MatchedPair) {
            self.pair = pair
        }
    }

    /// 一个带所属对话与嵌套层级的着色范围。
    /// `pairIndex` 按引号打开顺序递增，`depth` 从最外层 0 开始，`rootIndex` 是最外层对话序号。
    struct Span {
        let range: NSRange
        let pairIndex: Int
        let depth: Int
        let rootIndex: Int
    }

    /// The returned UTF-16 ranges contain the text inside completed pairs.
    static func ranges(in text: String) -> [NSRange] {
        dialogues(in: text).flatMap { $0 }
    }

    /// A completed outer quote is one dialogue; nested quotes remain part of its spans.
    /// 每个元素是一条最外层对话的可着色片段，按文本顺序排列。
    static func dialogues(in text: String, includesQuotationMarks: Bool = false) -> [[NSRange]] {
        var grouped: [[NSRange]] = []
        for span in spans(in: text, includesQuotationMarks: includesQuotationMarks) {
            if span.rootIndex == grouped.count {
                grouped.append([span.range])
            } else {
                grouped[span.rootIndex].append(span.range)
            }
        }
        return grouped
    }

    /// 按所属引号对拆分后的着色范围，供渲染器按单色/多色方案分别上色。
    static func spans(in text: String, includesQuotationMarks: Bool = false) -> [Span] {
        let wordApostrophes = Self.wordApostropheLocations(in: text)
        let scanned = Self.scan(text, wordApostrophes: wordApostrophes)
        let roots = Self.buildTree(from: Self.matchedPairs(in: scanned))
        let delimiterLocations = scanned.map(\.location)

        var spans: [Span] = []
        var rootIndex = 0
        for root in roots {
            let content = Self.collectSpans(
                in: root, delimiterLocations: delimiterLocations, rootIndex: rootIndex, includesQuotationMarks: false
            )
            guard !content.isEmpty else { continue }
            if includesQuotationMarks {
                spans.append(contentsOf: Self.collectSpans(
                    in: root, delimiterLocations: delimiterLocations, rootIndex: rootIndex, includesQuotationMarks: true
                ))
            } else {
                spans.append(contentsOf: content)
            }
            rootIndex += 1
        }
        return spans
    }

    private static func scan(_ text: String, wordApostrophes: Set<Int>) -> [ScannedQuote] {
        var scanned: [ScannedQuote] = []
        var location = 0
        for scalar in text.unicodeScalars {
            defer { location += scalar.utf16.count }
            // 引号都是 BMP 内的单码元字符；其它标量只推进位置。
            guard scalar.utf16.count == 1 else { continue }

            if let family = QuoteFamily(openingOnly: scalar) {
                scanned.append(ScannedQuote(location: location, kind: .opening(family)))
            } else if let family = QuoteFamily(closingOnly: scalar) {
                scanned.append(ScannedQuote(location: location, kind: .closing(family)))
            } else if let family = QuoteFamily(ambiguous: scalar), !wordApostrophes.contains(location) {
                scanned.append(ScannedQuote(location: location, kind: .ambiguous(family)))
            }
        }
        return scanned
    }

    private static func matchedPairs(in scanned: [ScannedQuote]) -> [MatchedPair] {
        var openings: [OpenQuote] = []
        var matched: [MatchedPair] = []

        for (index, token) in scanned.enumerated() {
            switch token.kind {
            case .opening(let family):
                openings.append(OpenQuote(location: token.location, family: family))
            case .closing(let family):
                completePair(of: family, closingAt: token.location, openings: &openings, matched: &matched)
            case .ambiguous(let family):
                if family.isStraight {
                    // 半角符号没有开闭字形：先让同类引号闭合，再决定另一类是内层开引号还是跨类收尾。
                    guard let topIndex = openings.lastIndex(where: { $0.family.isStraight }) else {
                        openings.append(OpenQuote(location: token.location, family: family))
                        continue
                    }
                    if openings[topIndex].family == family {
                        completePair(at: topIndex, closingAt: token.location, openings: &openings, matched: &matched)
                    } else if nextStraightFamily(after: index, in: scanned) == family {
                        openings.append(OpenQuote(location: token.location, family: family))
                    } else {
                        completePair(at: topIndex, closingAt: token.location, openings: &openings, matched: &matched)
                    }
                } else if let matchIndex = openings.lastIndex(where: { $0.family == family }) {
                    completePair(at: matchIndex, closingAt: token.location, openings: &openings, matched: &matched)
                } else {
                    openings.append(OpenQuote(location: token.location, family: family))
                }
            }
        }
        return matched
    }

    private static func nextStraightFamily(after tokenIndex: Int, in scanned: [ScannedQuote]) -> QuoteFamily? {
        for token in scanned[(tokenIndex + 1)...] {
            switch token.kind {
            case .ambiguous(let family) where family.isStraight:
                return family
            default:
                continue
            }
        }
        return nil
    }

    private static func completePair(
        of family: QuoteFamily,
        closingAt location: Int,
        openings: inout [OpenQuote],
        matched: inout [MatchedPair]
    ) {
        guard let matchIndex = openings.lastIndex(where: { $0.family == family }) else { return }
        completePair(at: matchIndex, closingAt: location, openings: &openings, matched: &matched)
    }

    /// 用最近的悬空开引号收尾，并丢弃被它跨过的未闭合开引号。
    private static func completePair(
        at openingIndex: Int,
        closingAt location: Int,
        openings: inout [OpenQuote],
        matched: inout [MatchedPair]
    ) {
        let opening = openings[openingIndex]
        openings.removeSubrange(openingIndex...)
        let pair = MatchedPair(openingLocation: opening.location, closingLocation: location)
        // 空引号对不算对话，开闭之间必须有内容。
        guard pair.content.length > 0 else { return }
        matched.append(pair)
    }

    /// 将已完成的配对按文本包含关系还原为嵌套树，最外层对话保持打开顺序。
    private static func buildTree(from matched: [MatchedPair]) -> [Node] {
        let sorted = matched
            .filter { $0.content.length > 0 }
            .sorted {
                $0.openingLocation == $1.openingLocation
                    ? $0.closingLocation > $1.closingLocation
                    : $0.openingLocation < $1.openingLocation
            }
        var roots: [Node] = []
        var ancestors: [Node] = []
        for pair in sorted {
            let node = Node(pair: pair)
            while let parent = ancestors.last,
                  !(pair.openingLocation > parent.pair.openingLocation && pair.closingLocation < parent.pair.closingLocation) {
                ancestors.removeLast()
            }
            if let parent = ancestors.last {
                parent.children.append(node)
            } else {
                roots.append(node)
            }
            ancestors.append(node)
        }

        var nextIndex = 0
        func number(_ node: Node, depth: Int) {
            node.pairIndex = nextIndex
            nextIndex += 1
            node.depth = depth
            for child in node.children {
                number(child, depth: depth + 1)
            }
        }
        for root in roots {
            number(root, depth: 0)
        }
        return roots
    }

    /// 只输出属于指定引号对的区间；嵌套子对话由自己的节点递归输出，外层跳过子对话范围。
    private static func collectSpans(
        in node: Node,
        delimiterLocations: [Int],
        rootIndex: Int,
        includesQuotationMarks: Bool
    ) -> [Span] {
        var spans: [Span] = []
        var cursor = node.pair.openingLocation
        for child in node.children {
            appendOwnedSpans(
                from: cursor, to: child.pair.openingLocation, node: node,
                delimiterLocations: delimiterLocations, rootIndex: rootIndex,
                includesQuotationMarks: includesQuotationMarks, to: &spans
            )
            spans.append(contentsOf: collectSpans(
                in: child, delimiterLocations: delimiterLocations, rootIndex: rootIndex,
                includesQuotationMarks: includesQuotationMarks
            ))
            cursor = child.pair.closingLocation + 1
        }
        appendOwnedSpans(
            from: cursor, to: node.pair.closingLocation + 1, node: node,
            delimiterLocations: delimiterLocations, rootIndex: rootIndex,
            includesQuotationMarks: includesQuotationMarks, to: &spans
        )
        return spans
    }

    private static func appendOwnedSpans(
        from start: Int,
        to end: Int,
        node: Node,
        delimiterLocations: [Int],
        rootIndex: Int,
        includesQuotationMarks: Bool,
        to spans: inout [Span]
    ) {
        var cursor = start
        func appendRange(_ range: NSRange) {
            spans.append(Span(range: range, pairIndex: node.pairIndex, depth: node.depth, rootIndex: rootIndex))
        }
        func appendPlainText(until stop: Int) {
            if stop > cursor {
                appendRange(NSRange(location: cursor, length: stop - cursor))
            }
        }
        for location in delimiterLocations where location >= start && location < end {
            appendPlainText(until: location)
            if includesQuotationMarks {
                appendRange(NSRange(location: location, length: 1))
            }
            cursor = location + 1
        }
        appendPlainText(until: end)
    }

    /// 词内撇号的位置（UTF-16 坐标）：前后都是字母的 `'` 或 `’`。
    ///
    /// 英文缩写 `I'm`、`don't`、`It’s` 里的撇号属于正文。半角单引号与半角双引号同族时，
    /// 若不排除，`"I'm here."` 会在 `I'm` 处提前闭合，只高亮 `I`。
    /// 这些位置既不参与配对，也不当作分段点（分段会把它从高亮里切掉）。
    private static func wordApostropheLocations(in text: String) -> Set<Int> {
        // 先把每个字素簇连同它的 UTF-16 起点排好，再逐个检查撇号的左右邻居。
        var units: [(character: Character, location: Int)] = []
        var location = 0
        for character in text {
            units.append((character, location))
            location += character.utf16.count
        }

        var locations: Set<Int> = []
        for (index, unit) in units.enumerated() {
            guard unit.character == "'" || unit.character == "’" else { continue }
            guard index > 0, index + 1 < units.count else { continue }
            // 只认拉丁字母：汉字也算 `isLetter`，用它会吞掉 `她说'走'` 这类引号。
            guard units[index - 1].character.isLatinLetter,
                  units[index + 1].character.isLatinLetter else { continue }
            locations.insert(unit.location)
        }
        return locations
    }
}

private extension Character {
    /// 英文缩写里的撇号只夹在拉丁字母之间（`I'm`、`don't`、`It’s`）。
    /// 汉字同样是 Unicode 字母，但 `她说'走'` 里的是引号而不是撇号。
    var isLatinLetter: Bool {
        guard isLetter else { return false }
        return unicodeScalars.allSatisfy { scalar in
            (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
                // 带变音符的拉丁字母（é、ü 等）也算词内。
                || (0x00C0...0x024F).contains(scalar.value)
        }
    }
}
