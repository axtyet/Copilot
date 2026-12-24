import Foundation
import CoreGraphics

struct ShelfRowBlockFrame: Identifiable, Equatable, Sendable {
    let field: ShelfCustomField
    let style: ShelfFieldStyle
    let text: String
    let frame: CGRect
    let alignment: ShelfFieldAlignment

    var id: ShelfCustomField { field }

    init(field: ShelfCustomField, style: ShelfFieldStyle, text: String, frame: CGRect,
         alignment: ShelfFieldAlignment = .left) {
        self.field = field
        self.style = style
        self.text = text
        self.frame = frame
        self.alignment = alignment
    }
}

struct ShelfRowLayoutResult: Equatable, Sendable {
    static let baseInfoHeight: CGFloat = 84
    static let verticalInset: CGFloat = 12
    let infoWidth: CGFloat
    let infoHeight: CGFloat
    let blocks: [ShelfRowBlockFrame]
    let separators: [CGRect]
    /// 字段较多、可读宽度不足时整行拓宽；所有行共用拓宽后的 `infoWidth`。
    let isExpanded: Bool
    let separatorFontSize: CGFloat
    var rowHeight: CGFloat { infoHeight + 2 * Self.verticalInset }

    init(infoWidth: CGFloat, infoHeight: CGFloat, blocks: [ShelfRowBlockFrame], separators: [CGRect],
         isExpanded: Bool, separatorFontSize: CGFloat = 13) {
        self.infoWidth = infoWidth
        self.infoHeight = infoHeight
        self.blocks = blocks
        self.separators = separators
        self.isExpanded = isExpanded
        self.separatorFontSize = separatorFontSize
    }
}

/// 列表行与书封文字区共用的布局选项。
/// 列表：最小 84pt、可横向拓宽、所有行统一字段高度、行尾靠右沿用 trailing。
/// 书封：无最小高度、不拓宽、按行取高、每个字段独立对齐、字号/行距随块宽等比缩放。
struct ShelfTextLayoutOptions: Equatable, Sendable {
    var minHeight: CGFloat
    var topInset: CGFloat
    var allowsExpansion: Bool
    var uniformFieldHeight: Bool
    var usesFieldAlignment: Bool
    var fontScale: CGFloat
    var lineSpacingScale: CGFloat
    var separatorFontSize: CGFloat

    static let list = ShelfTextLayoutOptions(
        minHeight: ShelfRowLayoutResult.baseInfoHeight,
        topInset: ShelfRowLayoutEngine.topContentInset,
        allowsExpansion: true,
        uniformFieldHeight: true,
        usesFieldAlignment: false,
        fontScale: 1,
        lineSpacingScale: 1,
        separatorFontSize: 13
    )

    static func cover(scale: CGFloat) -> ShelfTextLayoutOptions {
        ShelfTextLayoutOptions(
            minHeight: 0,
            topInset: 0,
            allowsExpansion: false,
            uniformFieldHeight: false,
            usesFieldAlignment: true,
            fontScale: scale,
            lineSpacingScale: scale,
            separatorFontSize: max(8, (13 * scale).rounded())
        )
    }
}

/// 预览和列表 / 书封两种书架共用。每行独立计算，长文本只能消耗本行的剩余宽度；
/// 列表模式下字段多到无法保证基本可读宽度时按完整宽度拓宽整行（书封模式关闭拓宽，改为省略截断）。
enum ShelfRowLayoutEngine {
    private struct Item {
        let field: ShelfCustomField
        let style: ShelfFieldStyle
        let text: String
        let size: CGSize
        let lineH: CGFloat
        let trailing: Bool
        let alignment: ShelfFieldAlignment

        var fixedWidth: Bool {
            switch field {
            case .percentage, .unreadCount, .updateStatus, .bookType: return true
            default: return false
            }
        }
    }

    private struct Placement {
        let item: Item
        let x: CGFloat
        let width: CGFloat
        let sepBefore: CGFloat
    }

    /// 文本块从封面顶部统一位置排起，行数变化（例如本地 PDF 缺少作者/最新章节）不会让书名上下跳动。
    static let topContentInset: CGFloat = 3

    static func layout(
        configuration: BookshelfRowCustomizationConfiguration,
        values: ShelfCustomRowValues,
        canvasWidth: CGFloat,
        options: ShelfTextLayoutOptions = .list,
        measureHeight: ((ShelfCustomField, String, ShelfFieldStyle, CGFloat) -> CGFloat)? = nil,
        measure: (ShelfCustomField, String, ShelfFieldStyle) -> CGSize
    ) -> ShelfRowLayoutResult {
        let baseWidth = canvasWidth.isFinite ? max(canvasWidth, 0) : 0
        guard baseWidth > 0 else {
            return ShelfRowLayoutResult(infoWidth: baseWidth, infoHeight: options.minHeight,
                                        blocks: [], separators: [], isExpanded: false,
                                        separatorFontSize: options.separatorFontSize)
        }
        func effectiveStyle(_ field: ShelfCustomField) -> ShelfFieldStyle {
            var style = configuration.style(for: field)
            if options.fontScale != 1 {
                style.fontSize = max(1, Int((CGFloat(style.fontSize) * options.fontScale).rounded()))
            }
            return style
        }
        func item(_ field: ShelfCustomField, trailing: Bool) -> Item? {
            let style = effectiveStyle(field)
            let text = values.text(for: field, style: style)
            guard !text.isEmpty else { return nil }
            let size = measure(field, text, style)
            guard size.width.isFinite, size.height.isFinite else { return nil }
            let lineH = max(1, ceil(size.height))
            let alignment: ShelfFieldAlignment = options.usesFieldAlignment ? style.align : .left
            return Item(field: field, style: style, text: text,
                        size: CGSize(width: max(1, ceil(size.width)), height: lineH),
                        lineH: lineH, trailing: trailing, alignment: alignment)
        }
        var lines = configuration.lines.map { line in
            line.fields.compactMap { item($0, trailing: !options.usesFieldAlignment && line.trailing == $0) }
        }.filter { !$0.isEmpty }
        // 例如仅显示未读数的样式遇到没有目录的书，仍需能识别书籍。
        if lines.isEmpty, let title = item(.title, trailing: false) { lines = [[title]] }
        guard !lines.isEmpty else {
            return ShelfRowLayoutResult(infoWidth: baseWidth, infoHeight: options.minHeight,
                                        blocks: [], separators: [], isExpanded: false,
                                        separatorFontSize: options.separatorFontSize)
        }

        let preferredGap = preferredGapWidth(configuration.separator)
        let width = options.allowsExpansion
            ? resolvedInfoWidth(lines: lines, canvasWidth: baseWidth, preferredGap: preferredGap)
            : baseWidth
        let lineSpacing = max(0, Int((CGFloat(configuration.lineSpacing) * options.lineSpacingScale).rounded()))

        func wrappedHeight(_ entry: Item, width: CGFloat) -> CGFloat {
            guard entry.style.maxLines > 1, entry.field.supportsMaxLines, let measureHeight else {
                return entry.lineH
            }
            return max(entry.lineH, ceil(measureHeight(entry.field, entry.text, entry.style, width)))
        }

        let placedLines: [[Placement]] = lines.map { line in
            place(line: line, width: width, preferredGap: preferredGap,
                  separator: configuration.separator, options: options)
        }

        // 列表沿用「整行所有可见字段共用同一字段高度」；书封按每行本行最高字段取高。
        let lineHeights: [CGFloat]
        let fieldHeight: CGFloat
        if options.uniformFieldHeight {
            var tallest = 0 as CGFloat
            for (line, placements) in zip(lines, placedLines) {
                for (entry, placement) in zip(line, placements) {
                    tallest = max(tallest, wrappedHeight(entry, width: placement.width))
                }
            }
            fieldHeight = max(tallest, 0)
            lineHeights = Array(repeating: fieldHeight, count: lines.count)
        } else {
            fieldHeight = 0
            lineHeights = zip(lines, placedLines).map { pair in
                zip(pair.0, pair.1).map { entryPair in
                    wrappedHeight(entryPair.0, width: entryPair.1.width)
                }.max() ?? 0
            }
        }
        let gaps = CGFloat(max(0, lines.count - 1))
        let contentHeight: CGFloat = options.uniformFieldHeight
            ? fieldHeight * CGFloat(lines.count) + gaps * CGFloat(lineSpacing)
            : lineHeights.reduce(0, +) + gaps * CGFloat(lineSpacing)
        let height = max(options.minHeight, options.topInset + contentHeight)

        var blocks: [ShelfRowBlockFrame] = []
        var separators: [CGRect] = []
        var y = options.topInset
        for (index, placements) in placedLines.enumerated() {
            let lineHeight = max(1, lineHeights[index])
            let dotH = min(lineHeight, max(10, options.separatorFontSize + 3))
            for placement in placements {
                if placement.sepBefore > 0, configuration.separator == .dot, placement.sepBefore >= 6 {
                    separators.append(CGRect(
                        x: placement.x - placement.sepBefore + (placement.sepBefore - 6) / 2,
                        y: y + (lineHeight - dotH) / 2, width: 6, height: dotH
                    ))
                }
                let entry = placement.item
                blocks.append(ShelfRowBlockFrame(
                    field: entry.field, style: entry.style, text: entry.text,
                    frame: CGRect(x: placement.x, y: y, width: placement.width, height: lineHeight),
                    alignment: entry.alignment
                ))
            }
            y += lineHeight + (index < lines.count - 1 ? CGFloat(lineSpacing) : 0)
        }
        return ShelfRowLayoutResult(infoWidth: width, infoHeight: height, blocks: blocks,
                                    separators: separators, isExpanded: width > baseWidth + 0.5,
                                    separatorFontSize: options.separatorFontSize)
    }

    /// 计算一行内各字段的起点和宽度。
    private static func place(line: [Item], width: CGFloat, preferredGap: CGFloat,
                              separator: ShelfFieldSeparator,
                              options: ShelfTextLayoutOptions) -> [Placement] {
        let count = line.count
        if !options.usesFieldAlignment {
            // 列表模式：沿用原逻辑，最后字段可 trailing 贴右。
            let gap = min(preferredGap, width / (4 * CGFloat(max(1, count - 1))))
            let available = width - CGFloat(max(0, count - 1)) * gap
            let widths = distribute(line, available: available)
            var placements: [Placement] = []
            var x: CGFloat = 0
            for (index, entry) in line.enumerated() {
                let w = widths[index]
                if entry.trailing {
                    x = width - w
                } else if index > 0 {
                    x += gap
                }
                placements.append(Placement(item: entry, x: x, width: w,
                                            sepBefore: (!entry.trailing && index > 0) ? gap : 0))
                x += w
            }
            return placements
        }

        // 书封模式：单字段行占满整行宽度，由字段自身对齐决定文字位置。
        if count == 1 {
            return [Placement(item: line[0], x: 0, width: width, sepBefore: 0)]
        }
        let gap = min(preferredGap, width / (4 * CGFloat(max(1, count - 1))))
        let idealSum = line.reduce(0 as CGFloat) { $0 + $1.size.width }
        if idealSum + CGFloat(count - 1) * gap <= width + 0.01 {
            // 有剩余空间：按字段自身的对齐分成左 / 中 / 右三组摆放。
            let groups: (left: [Item], center: [Item], right: [Item]) = (
                line.filter { $0.alignment == .left },
                line.filter { $0.alignment == .center },
                line.filter { $0.alignment == .right }
            )
            func placeGroup(_ items: [Item], startX: CGFloat) -> (placements: [Placement], end: CGFloat) {
                var x = startX
                var out: [Placement] = []
                for (index, entry) in items.enumerated() {
                    if index > 0 { x += gap }
                    out.append(Placement(item: entry, x: x, width: entry.size.width,
                                         sepBefore: index > 0 ? gap : 0))
                    x += entry.size.width
                }
                return (out, x)
            }
            func totalWidth(_ items: [Item]) -> CGFloat {
                items.reduce(0 as CGFloat) { $0 + $1.size.width } + CGFloat(max(0, items.count - 1)) * gap
            }
            let left = placeGroup(groups.left, startX: 0)
            let right = placeGroup(groups.right, startX: width - totalWidth(groups.right))
            let center = placeGroup(groups.center, startX: (width - totalWidth(groups.center)) / 2)
            let leftOverlapsCenter = !groups.left.isEmpty && !groups.center.isEmpty
                && left.end + gap > (center.placements.first?.x ?? .greatestFiniteMagnitude)
            let centerOverlapsRight = !groups.center.isEmpty && !groups.right.isEmpty
                && center.end + gap > (right.placements.first?.x ?? .greatestFiniteMagnitude)
            let leftOverlapsRight = groups.center.isEmpty && !groups.left.isEmpty && !groups.right.isEmpty
                && left.end + gap > (right.placements.first?.x ?? .greatestFiniteMagnitude)
            if !(leftOverlapsCenter || centerOverlapsRight || leftOverlapsRight) {
                return (left.placements + center.placements + right.placements)
                    .sorted { $0.x < $1.x }
            }
        }
        // 放不下或分组重叠：按顺序分配宽度，放不下的内容由标签尾部省略。
        let available = width - CGFloat(max(0, count - 1)) * gap
        let widths = distribute(line, available: available)
        var placements: [Placement] = []
        var x: CGFloat = 0
        for (index, entry) in line.enumerated() {
            if index > 0 { x += gap }
            placements.append(Placement(item: entry, x: x, width: widths[index],
                                        sepBefore: index > 0 ? gap : 0))
            x += widths[index]
        }
        return placements
    }

    /// 先找到字段最多的可见行；如果其中一行连基本可读宽度都放不下，就按该行完整理想宽度拓宽。
    /// 所有行随后共用同一 `infoWidth`，让各行左右边界保持一致。
    private static func resolvedInfoWidth(
        lines: [[Item]], canvasWidth: CGFloat, preferredGap: CGFloat
    ) -> CGFloat {
        guard let maxCount = lines.map(\.count).max(), maxCount >= 4 else { return canvasWidth }
        let candidates = lines.filter { $0.count == maxCount }
        let readable: (([Item]) -> CGFloat) = { line in
            line.reduce(0) { $0 + readableMinimumWidth(for: $1) }
                + CGFloat(max(0, line.count - 1)) * preferredGap
        }
        let full: (([Item]) -> CGFloat) = { line in
            line.reduce(0) { $0 + $1.size.width }
                + CGFloat(max(0, line.count - 1)) * preferredGap
        }
        // 字段很多时（6 个及以上）只要理想宽度放不下就拓宽到全部完整显示；
        // 字段较少时仅在连基本可读宽度都放不下时才拓宽，避免普通长书名行横滚。
        let overcrowded = candidates.contains { readable($0) > canvasWidth + 0.5 }
        let manyFieldsNeedFullWidth = maxCount >= 6 && candidates.contains { full($0) > canvasWidth + 0.5 }
        guard overcrowded || manyFieldsNeedFullWidth else { return canvasWidth }
        return max(canvasWidth, ceil(candidates.map(full).max() ?? canvasWidth))
    }

    /// 文本字段至少预留若干个字宽；短字段（百分比、未读数、状态、类型）始终完整显示。
    private static func readableMinimumWidth(for item: Item) -> CGFloat {
        let characters: CGFloat
        switch item.field {
        case .percentage, .unreadCount, .updateStatus, .bookType:
            return item.size.width
        case .title:
            characters = 4
        case .author:
            characters = 3
        case .readingPosition, .latestChapter:
            characters = 5
        }
        let floor = item.size.height * max(1.8, characters * 0.85)
        return min(item.size.width, floor)
    }

    private static func preferredGapWidth(_ separator: ShelfFieldSeparator) -> CGFloat {
        switch separator {
        case .none: return 2
        case .space: return 7
        case .dot: return 12
        }
    }

    private static func distribute(_ line: [Item], available: CGFloat) -> [CGFloat] {
        let ideal = line.map(\.size.width)
        guard ideal.reduce(0, +) > available else { return ideal }
        // 先给每段文字留出基本可见空间，再优先补足百分比等短字段。
        var widths = line.map { min($0.size.width, $0.size.height * 1.8) }
        let minimum = widths.reduce(0, +)
        if minimum > available { return widths.map { $0 * available / minimum } }
        var remaining = available - minimum
        for fixed in [true, false] {
            let indices = line.indices.filter { line[$0].fixedWidth == fixed }.sorted {
                ideal[$0] - widths[$0] < ideal[$1] - widths[$1]
            }
            for (offset, index) in indices.enumerated() {
                let extra = min(ideal[index] - widths[index], remaining / CGFloat(indices.count - offset))
                widths[index] += extra
                remaining -= extra
            }
        }
        return widths
    }
}
