import XCTest
import UIKit
@testable import mtsk

final class BookshelfRowCustomizationTests: XCTestCase {
    private let canvasWidth: CGFloat = 282

    private var sampleValues: ShelfCustomRowValues {
        ShelfCustomRowValues(
            title: "长宁夜雨", author: "沈知微", readingPosition: "第 18 章 旧伞",
            percentage: 0.3642, latestChapter: "第 48 章 渡口", unreadCount: 30,
            updateStatus: "更新中", bookType: "文本"
        )
    }

    private var longValues: ShelfCustomRowValues {
        ShelfCustomRowValues(
            title: "长宁夜雨之南城旧事与一封漂洋过海的家书", author: "檐下听雨的旅人",
            readingPosition: "第 109 章 从旧渡口一路向北直到灯火阑珊处", percentage: 0.8721,
            latestChapter: "第 125 章 一场迟到了十年的重逢与久别后的第一场雨", unreadCount: 16,
            updateStatus: "停更", bookType: "漫画"
        )
    }

    private func fakeMeasure(_ field: ShelfCustomField, _ text: String, _ style: ShelfFieldStyle) -> CGSize {
        let size = CGFloat(style.fontSize)
        let width = text.reduce(CGFloat(0)) { partial, character in
            partial + (character.isASCII ? size * 0.56 : size)
        }
        return CGSize(width: ceil(width), height: ceil(size * 1.18))
    }

    private func layout(
        _ configuration: BookshelfRowCustomizationConfiguration,
        values: ShelfCustomRowValues? = nil,
        width: CGFloat? = nil
    ) -> ShelfRowLayoutResult {
        ShelfRowLayoutEngine.layout(
            configuration: configuration, values: values ?? sampleValues,
            canvasWidth: width ?? canvasWidth, measure: fakeMeasure
        )
    }

    private func idealWidth(_ text: String, style: ShelfFieldStyle) -> CGFloat {
        fakeMeasure(.title, text, style).width
    }

    private func assertNoOverlap(
        _ result: ShelfRowLayoutResult, file: StaticString = #filePath, line: UInt = #line
    ) {
        for (index, item) in result.blocks.enumerated() {
            XCTAssertGreaterThanOrEqual(item.frame.minX, -0.01, file: file, line: line)
            XCTAssertLessThanOrEqual(item.frame.maxX, result.infoWidth + 0.01, file: file, line: line)
            XCTAssertGreaterThanOrEqual(item.frame.minY, -0.01, file: file, line: line)
            XCTAssertLessThanOrEqual(item.frame.maxY, result.infoHeight + 0.01, file: file, line: line)
            XCTAssertGreaterThan(item.frame.width, 0, file: file, line: line)
            for other in result.blocks.dropFirst(index + 1) {
                let a = item.frame
                let b = other.frame
                let apart = a.maxX <= b.minX + 0.01 || b.maxX <= a.minX + 0.01
                    || a.maxY <= b.minY + 0.01 || b.maxY <= a.minY + 0.01
                XCTAssertTrue(apart, "\(item.field) 与 \(other.field) 发生重叠", file: file, line: line)
            }
        }
    }

    private func block(
        _ field: ShelfCustomField, in result: ShelfRowLayoutResult
    ) -> ShelfRowBlockFrame? {
        result.blocks.first { $0.field == field }
    }

    func testDefaultUsesDailyThreeLineLayout() {
        let config = BookshelfRowCustomizationConfiguration()
        XCTAssertEqual(config.lines, ShelfLayoutPreset.daily.lines)
        XCTAssertEqual(config.lines.count, 3)
        XCTAssertEqual(config.lines, [ShelfLine([.title]), ShelfLine([.author, .readingPosition]),
                                      ShelfLine([.latestChapter])])
        XCTAssertFalse(config.lines.flatMap(\.fields).contains(.percentage), "默认样式不含阅读进度")
        XCTAssertTrue(config.unusedFields.contains(.percentage))
        XCTAssertEqual(config.separator, .dot)
        XCTAssertEqual(config.lineSpacing, 3)
        XCTAssertEqual(config.styles.count, ShelfCustomField.allCases.count)
        XCTAssertEqual(config.style(for: .title).fontSize, 17)
        XCTAssertTrue(config.style(for: .title).isBold)
        XCTAssertEqual(config.style(for: .title).color, .primary)
        XCTAssertEqual(config.style(for: .percentage).color, .accent)
        XCTAssertFalse(config.style(for: .percentage).isBold)
        XCTAssertEqual(config.style(for: .percentage).weightDelta, 0)
        XCTAssertEqual(config.style(for: .percentage).resolvedWeightValue, 0)
        XCTAssertEqual(config.style(for: .percentage).percentageFractionDigits, 1)
        XCTAssertEqual(config.style(for: .readingPosition).showsPrefix, true)
        XCTAssertEqual(config.style(for: .readingPosition).fontSize, 13)
        XCTAssertEqual(config.style(for: .latestChapter).fontSize, 13)
        XCTAssertEqual(config.style(for: .bookType).fontSize, 12)
    }

    func testFieldNamesAndLargeUnreadCountFormatting() {
        XCTAssertEqual(ShelfCustomField.percentage.title, "阅读进度")
        XCTAssertEqual(ShelfCustomField.readingPosition.title, "读到章节")
        XCTAssertEqual(ShelfCustomField.latestChapter.title, "最新章节")
        let style = ShelfCustomField.unreadCount.defaultStyle
        XCTAssertEqual(ShelfCustomRowValues(title: "书", unreadCount: 2000).text(for: .unreadCount, style: style),
                       "2000 章未读")
        XCTAssertEqual(ShelfCustomRowValues(title: "书", unreadCount: 12345).text(for: .unreadCount, style: style),
                       "12345 章未读")
        XCTAssertEqual(ShelfCustomRowValues(title: "书", unreadCount: 30).text(for: .unreadCount, style: style),
                       "30 章未读")
    }

    func testDefaultLayoutFitsCoverAndKeepsFieldsInTheirLines() {
        let result = layout(BookshelfRowCustomizationConfiguration())
        XCTAssertEqual(result.blocks.count, 4)
        XCTAssertEqual(result.infoWidth, canvasWidth)
        XCTAssertEqual(result.infoHeight, 84)
        XCTAssertEqual(result.rowHeight, 108)
        assertNoOverlap(result)
        let title = block(.title, in: result)!
        XCTAssertEqual(title.frame.minX, 0, accuracy: 0.01)
        XCTAssertNil(block(.percentage, in: result), "默认日常预设不显示阅读进度")
        let author = block(.author, in: result)!
        let position = block(.readingPosition, in: result)!
        XCTAssertEqual(author.frame.midY, position.frame.midY, accuracy: 0.01)
        XCTAssertLessThan(author.frame.maxX, position.frame.minX)
        let latest = block(.latestChapter, in: result)!
        XCTAssertGreaterThan(latest.frame.minY, author.frame.maxY)
        // 只有作者与读到章节在同一行连续排列，圆点只出现在它们之间。
        XCTAssertEqual(result.separators.count, 1)
    }

    func testLongTitleShrinksWithoutMovingTrailingPercentageOrOtherLines() {
        var config = BookshelfRowCustomizationConfiguration()
        config.lineSpacing = 3
        // 默认预设已不含阅读进度，这里显式把进度放进首行以验证靠右字段不随长书名移动。
        config.lines = [ShelfLine([.title, .percentage], trailing: .percentage),
                        ShelfLine([.author, .readingPosition]),
                        ShelfLine([.latestChapter])]
        let short = layout(config)
        let result = layout(config, values: longValues)
        let title = block(.title, in: result)!
        let percentage = block(.percentage, in: result)!
        let shortPercentage = block(.percentage, in: short)!
        XCTAssertEqual(percentage.frame.maxX, canvasWidth, accuracy: 0.01)
        XCTAssertEqual(percentage.frame.midY, title.frame.midY, accuracy: 0.01)
        XCTAssertEqual(percentage.frame.width, shortPercentage.frame.width, accuracy: 0.01)
        let titleStyle = config.style(for: .title)
        XCTAssertLessThan(title.frame.width, idealWidth(longValues.text(for: .title, style: titleStyle), style: titleStyle))
        XCTAssertGreaterThanOrEqual(percentage.frame.minX - title.frame.maxX, 12 - 0.01)
        XCTAssertEqual(title.text, longValues.title, "省略交给标签，不截断原始文本")
        let author = block(.author, in: result)!
        let position = block(.readingPosition, in: result)!
        XCTAssertEqual(author.frame.midY, position.frame.midY, accuracy: 0.01)
        XCTAssertLessThan(author.frame.maxX, position.frame.minX)
        XCTAssertGreaterThan(author.frame.minY, title.frame.maxY)
        assertNoOverlap(result)
    }

    func testSeparatorsReserveSpaceAndDotMarkersOnlyAppearForDot() {
        var config = BookshelfRowCustomizationConfiguration()
        config.lines = [ShelfLine([.author, .readingPosition])]
        for separator in ShelfFieldSeparator.allCases {
            config.separator = separator
            let result = layout(config)
            let author = block(.author, in: result)!
            let position = block(.readingPosition, in: result)!
            XCTAssertEqual(author.frame.midY, position.frame.midY, accuracy: 0.01)
            let expectedGap: CGFloat = separator == .none ? 2 : (separator == .space ? 7 : 12)
            XCTAssertEqual(position.frame.minX - author.frame.maxX, expectedGap, accuracy: 0.01)
            XCTAssertEqual(result.separators.count, separator == .dot ? 1 : 0)
            assertNoOverlap(result)
        }
    }

    func testSeparatorOnlyAppliesToAdjacentInlineFieldsAndNotRightAlignedFields() {
        var config = BookshelfRowCustomizationConfiguration()
        config.separator = .dot
        config.lines = [ShelfLine([.title, .percentage], trailing: .percentage)]
        let trailingRow = layout(config)
        XCTAssertEqual(block(.percentage, in: trailingRow)!.frame.maxX, canvasWidth, accuracy: 0.01)
        XCTAssertTrue(trailingRow.separators.isEmpty, "靠右对齐字段前不显示圆点")

        config.lines = [ShelfLine([.percentage], trailing: .percentage)]
        XCTAssertTrue(layout(config).separators.isEmpty, "靠右字段独占一行时没有相邻字段，不显示圆点")

        config.lines = [ShelfLine([.title, .author])]
        let adjacentRow = layout(config)
        XCTAssertEqual(adjacentRow.separators.count, 1, "连续排列的相邻字段仍显示圆点")
    }

    func testThreeFieldsOnOneLineKeepShortFieldsIntact() {
        var config = BookshelfRowCustomizationConfiguration()
        config.lines = [ShelfLine([.title, .author, .percentage], trailing: .percentage)]
        let values = longValues
        let result = layout(config, values: values)
        XCTAssertEqual(result.blocks.count, 3)
        let title = block(.title, in: result)!
        let author = block(.author, in: result)!
        let percentage = block(.percentage, in: result)!
        XCTAssertEqual(percentage.frame.width, idealWidth("87.2%", style: config.style(for: .percentage)), accuracy: 0.01)
        XCTAssertEqual(percentage.frame.maxX, canvasWidth, accuracy: 0.01)
        XCTAssertEqual(title.frame.midY, percentage.frame.midY, accuracy: 0.01)
        XCTAssertEqual(author.frame.midY, percentage.frame.midY, accuracy: 0.01)
        XCTAssertLessThan(title.frame.maxX, author.frame.minX)
        XCTAssertLessThan(author.frame.maxX, percentage.frame.minX)
        XCTAssertEqual(result.separators.count, 1)
        assertNoOverlap(result)
    }

    func testMissingValuesCollapseWithoutDanglingSeparators() {
        var config = BookshelfRowCustomizationConfiguration()
        config.lines = [ShelfLine([.author, .readingPosition, .latestChapter])]
        let values = ShelfCustomRowValues(title: "山间来信", author: "未知作者", readingPosition: "第 3 章 回信",
                                          latestChapter: " ", unreadCount: 0)
        let result = layout(config, values: values)
        XCTAssertEqual(result.blocks.map(\.field), [.readingPosition])
        XCTAssertTrue(result.separators.isEmpty)
        XCTAssertEqual(block(.readingPosition, in: result)!.frame.minX, 0, accuracy: 0.01)
        XCTAssertEqual(result.infoHeight, 84)
        // 只有未读章数没有进度时仍显示书名，避免整行空白。
        config.lines = [ShelfLine([.unreadCount])]
        let empty = layout(config, values: ShelfCustomRowValues(title: "山间来信"))
        XCTAssertEqual(empty.blocks.map(\.field), [.title])
    }

    func testLayoutEditingOperationsKeepStylesAndSingleField() {
        var config = BookshelfRowCustomizationConfiguration()
        config.setStyle(ShelfFieldStyle(fontSize: 23, fontName: "STSong"), for: .author)
        config.hide(.latestChapter)
        XCTAssertTrue(config.unusedFields.contains(.latestChapter))
        XCTAssertEqual(config.unusedFields.count, 5)
        XCTAssertEqual(config.style(for: .author).fontSize, 23)

        config.place(.percentage, in: 1)
        XCTAssertEqual(config.lineIndex(of: .percentage), 1)
        XCTAssertEqual(config.lines[0].fields, [.title])
        XCTAssertEqual(config.lines[1].fields, [.author, .readingPosition, .percentage])

        config.toggleTrailing(.author)
        XCTAssertEqual(config.lines[1].trailing, .author)
        XCTAssertEqual(config.lines[1].fields, [.readingPosition, .percentage, .author])
        let result = layout(config)
        XCTAssertEqual(block(.author, in: result)!.frame.maxX, canvasWidth, accuracy: 0.01)

        config.toggleTrailing(.author)
        XCTAssertNil(config.lines[1].trailing)
        XCTAssertEqual(config.lines[1].fields, [.readingPosition, .percentage, .author])

        config.split(.percentage)
        XCTAssertEqual(config.lines[2].fields, [.percentage])
        XCTAssertFalse(config.lines[1].fields.contains(.percentage))

        var single = BookshelfRowCustomizationConfiguration()
        single.lines = [ShelfLine([.title])]
        single.hide(.title)
        XCTAssertEqual(single.lines, [ShelfLine([.title])])
        single.toggleTrailing(.title)
        XCTAssertEqual(single.lines, [ShelfLine([.title], trailing: .title)])
        single.split(.title)
        XCTAssertEqual(single.lines, [ShelfLine([.title], trailing: .title)])
        XCTAssertEqual(single.unusedFields.count, ShelfCustomField.allCases.count - 1)
    }

    func testHidingLeftFieldKeepsRightOnlyLineAndAlignment() {
        var config = BookshelfRowCustomizationConfiguration()
        config.lines = [ShelfLine([.title, .percentage], trailing: .percentage)]
        config.hide(.title)
        XCTAssertEqual(config.lines, [ShelfLine([.percentage], trailing: .percentage)])
        let result = layout(config)
        let percentage = block(.percentage, in: result)!
        XCTAssertEqual(percentage.frame.maxX, canvasWidth, accuracy: 0.01)
        XCTAssertEqual(percentage.frame.minX, canvasWidth - percentage.frame.width, accuracy: 0.01)
        XCTAssertFalse(result.isExpanded)
        // 再隐藏唯一剩下的字段会被拒绝，避免整行变空。
        config.hide(.percentage)
        XCTAssertEqual(config.lines, [ShelfLine([.percentage], trailing: .percentage)])
    }

    func testSingleFieldCanToggleRightAlignmentWithoutDisappearing() {
        var config = BookshelfRowCustomizationConfiguration()
        config.lines = [ShelfLine([.author])]
        XCTAssertNil(config.lines[0].trailing)
        config.toggleTrailing(.author)
        XCTAssertEqual(config.lines, [ShelfLine([.author], trailing: .author)])
        let rightAligned = layout(config)
        XCTAssertEqual(block(.author, in: rightAligned)!.frame.maxX, canvasWidth, accuracy: 0.01)
        XCTAssertLessThan(block(.author, in: rightAligned)!.frame.minX, canvasWidth)
        config.toggleTrailing(.author)
        XCTAssertNil(config.lines[0].trailing)
        let leftAligned = layout(config)
        XCTAssertEqual(block(.author, in: leftAligned)!.frame.minX, 0, accuracy: 0.01)
    }

    func testManualLineReorderingAndMovingAcrossLines() {
        var config = BookshelfRowCustomizationConfiguration()
        config.lines[0] = ShelfLine([.title, .percentage], trailing: .percentage)
        let original = config.lines
        config.moveLine(from: 2, to: 0)
        XCTAssertEqual(config.lines, [original[2], original[0], original[1]])
        config.moveLine(from: 0, to: 2)
        XCTAssertEqual(config.lines, original)
        config.moveLine(from: 0, to: 9)
        XCTAssertEqual(config.lines, original)
        config.moveLine(from: 1, to: 1)
        XCTAssertEqual(config.lines, original)

        // 把书名移到下一行：上一行只剩靠右的百分比，不会因为左侧为空而消失。
        config.place(.title, in: 1)
        XCTAssertEqual(config.lines[0], ShelfLine([.percentage], trailing: .percentage))
        XCTAssertEqual(config.lines[1].fields, [.author, .readingPosition, .title])
        XCTAssertNil(config.lines[1].trailing)
        XCTAssertEqual(config.lineIndex(of: .title), 1)

        // 行内前移不影响靠右字段仍处在末尾。
        config.place(.title, in: 1, at: 0)
        XCTAssertEqual(config.lines[1].fields, [.title, .author, .readingPosition])
        let result = layout(config)
        XCTAssertEqual(block(.percentage, in: result)!.frame.maxX, canvasWidth, accuracy: 0.01)
    }

    func testHideRevealsFieldAgainWithPreviousStyle() {
        var config = BookshelfRowCustomizationConfiguration()
        config.setStyle(ShelfFieldStyle(fontSize: 25, fontName: "STSong", color: .accent), for: .latestChapter)
        config.hide(.latestChapter)
        XCTAssertNil(config.lineIndex(of: .latestChapter))
        config.place(.latestChapter, in: config.lines.count)
        XCTAssertEqual(config.lineIndex(of: .latestChapter), config.lines.count - 1)
        XCTAssertEqual(config.style(for: .latestChapter).fontSize, 25)
        XCTAssertEqual(config.style(for: .latestChapter).fontName, "STSong")
        XCTAssertEqual(config.style(for: .latestChapter).color, .accent)
    }

    func testLargeFontsGrowRowAndNeverOverlap() {
        var config = BookshelfRowCustomizationConfiguration()
        config.lines = ShelfLayoutPreset.updates.lines
        for field in ShelfCustomField.allCases {
            var style = config.style(for: field)
            style.fontSize = 32
            style.isBold = true
            style.showsPrefix = true
            config.setStyle(style, for: field)
        }
        let result = layout(config, values: longValues)
        XCTAssertGreaterThan(result.infoHeight, 84)
        XCTAssertEqual(result.rowHeight, result.infoHeight + 24)
        // 书名；作者、未读章数；读到章节；最新章节。
        XCTAssertEqual(result.blocks.count, 5)
        assertNoOverlap(result)
    }

    func testNarrowAndWideWidthsNeverOverlap() {
        var config = BookshelfRowCustomizationConfiguration()
        config.lines = [
            ShelfLine([.title, .author, .percentage], trailing: .percentage),
            ShelfLine([.readingPosition, .latestChapter, .unreadCount, .bookType])
        ]
        for width in [80.0, 120.0, 220.0, 282.0, 560.0] as [CGFloat] {
            let result = layout(config, values: longValues, width: width)
            XCTAssertGreaterThanOrEqual(result.infoWidth, width - 0.01)
            XCTAssertEqual(result.isExpanded, result.infoWidth > width + 0.5)
            assertNoOverlap(result)
        }
        let wide = layout(config, values: longValues, width: 560)
        XCTAssertFalse(wide.isExpanded)
        XCTAssertEqual(wide.infoWidth, 560, accuracy: 0.01)
    }

    func testAllEightFieldsOnOneLineWidenWholeRowToFitEveryField() {
        var config = BookshelfRowCustomizationConfiguration()
        config.lines = [ShelfLine(ShelfCustomField.allCases)]
        let result = layout(config, values: sampleValues, width: canvasWidth)
        XCTAssertTrue(result.isExpanded)
        XCTAssertGreaterThan(result.infoWidth, canvasWidth)
        XCTAssertEqual(result.blocks.count, ShelfCustomField.allCases.count)
        for item in result.blocks {
            let style = config.style(for: item.field)
            let text = sampleValues.text(for: item.field, style: style)
            XCTAssertEqual(item.frame.width, fakeMeasure(item.field, text, style).width, accuracy: 0.01,
                           "\(item.field) 应完整显示")
        }
        XCTAssertEqual(result.blocks.last!.frame.maxX, result.infoWidth, accuracy: 0.01)
        XCTAssertEqual(result.infoHeight, 84)
        assertNoOverlap(result)
    }

    func testManyFieldsStillWidenWhenOnlyIdealWidthExceedsCanvas() {
        var config = BookshelfRowCustomizationConfiguration()
        config.lines = [ShelfLine(ShelfCustomField.allCases)]
        let fullWidth = ShelfCustomField.allCases.reduce(CGFloat(0)) { partial, field in
            let style = config.style(for: field)
            let text = sampleValues.text(for: field, style: style)
            return partial + fakeMeasure(field, text, style).width
        } + CGFloat(ShelfCustomField.allCases.count - 1) * 12
        // 500 大于基本可读宽度、小于完整理想宽度；字段最多的行仍应拓宽以完整显示。
        let result = layout(config, values: sampleValues, width: 500)
        XCTAssertGreaterThan(fullWidth, 500)
        XCTAssertTrue(result.isExpanded)
        XCTAssertEqual(result.infoWidth, fullWidth, accuracy: 0.01)
        for item in result.blocks {
            let style = config.style(for: item.field)
            let text = sampleValues.text(for: item.field, style: style)
            XCTAssertEqual(item.frame.width, fakeMeasure(item.field, text, style).width, accuracy: 0.01)
        }
        assertNoOverlap(result)
    }

    func testExpandedWidthIsCalculatedFromLineWithMostFields() {
        let fields: [ShelfCustomField] = [.title, .author, .percentage, .readingPosition,
                                          .unreadCount, .updateStatus, .bookType]
        var config = BookshelfRowCustomizationConfiguration()
        config.lines = [ShelfLine(fields), ShelfLine([.latestChapter])]
        let result = layout(config, values: sampleValues, width: canvasWidth)
        XCTAssertTrue(result.isExpanded)
        let expectedWidth = fields.reduce(CGFloat(0)) { partial, field in
            let style = config.style(for: field)
            let text = sampleValues.text(for: field, style: style)
            return partial + fakeMeasure(field, text, style).width
        } + CGFloat(fields.count - 1) * 12
        XCTAssertEqual(result.infoWidth, expectedWidth, accuracy: 0.01)
        XCTAssertEqual(result.blocks.count, fields.count + 1)
        let latest = block(.latestChapter, in: result)!
        XCTAssertGreaterThan(latest.frame.minY, result.blocks.first!.frame.maxY)
        XCTAssertLessThanOrEqual(latest.frame.maxX, result.infoWidth + 0.01)
        assertNoOverlap(result)
    }

    func testOrdinaryLayoutsStillTruncateInsteadOfExpanding() {
        let daily = layout(BookshelfRowCustomizationConfiguration(), values: longValues)
        XCTAssertFalse(daily.isExpanded)
        XCTAssertEqual(daily.infoWidth, canvasWidth)
        let title = block(.title, in: daily)!
        let style = BookshelfRowCustomizationConfiguration().style(for: .title)
        XCTAssertLessThan(title.frame.width,
                          fakeMeasure(.title, longValues.text(for: .title, style: style), style).width)
        // 单字段的超长文本也不拓宽整行。
        var single = BookshelfRowCustomizationConfiguration()
        single.lines = [ShelfLine([.title])]
        let longSingle = layout(single, values: longValues)
        XCTAssertFalse(longSingle.isExpanded)
        XCTAssertEqual(longSingle.infoWidth, canvasWidth)
        XCTAssertEqual(block(.title, in: longSingle)!.frame.width, canvasWidth, accuracy: 0.01)
    }

    func testCustomFieldColorNormalizesPersistsAndFallsBack() throws {
        XCTAssertEqual(ShelfHexColor.normalized(" #ff00aa "), "#FF00AA")
        XCTAssertEqual(ShelfHexColor.normalized("f0a"), "#FF00AA")
        XCTAssertNil(ShelfHexColor.normalized("#12"))
        let rgb = try XCTUnwrap(ShelfHexColor.rgb("#FF8000"))
        XCTAssertEqual(rgb.red, 1, accuracy: 0.001)
        XCTAssertEqual(rgb.green, 128.0 / 255.0, accuracy: 0.001)
        XCTAssertEqual(rgb.blue, 0, accuracy: 0.001)

        var config = BookshelfRowCustomizationConfiguration()
        var style = config.style(for: .title)
        style.color = .custom
        style.customColorHex = " #12ab34 "
        config.setStyle(style, for: .title)
        XCTAssertEqual(config.style(for: .title).color, .custom)
        XCTAssertEqual(config.style(for: .title).customColorHex, "#12AB34")
        style.customColorHex = "not-a-color"
        config.setStyle(style, for: .title)
        XCTAssertEqual(config.style(for: .title).customColorHex, ShelfHexColor.fallback)
        style.customColorHex = "#ABCDEF"
        config.setStyle(style, for: .title)
        let encoded = try XCTUnwrap(BookshelfRowCustomizationStore.encode(ShelfLayoutLibrary(current: config)))
        let decoded = try XCTUnwrap(BookshelfRowCustomizationStore.decode(encoded))
        XCTAssertEqual(decoded.current.style(for: .title).color, .custom)
        XCTAssertEqual(decoded.current.style(for: .title).customColorHex, "#ABCDEF")
    }

    @MainActor
    func testClassicThemeAccentUsesBlueSystemAccent() {
        XCTAssertNil(AppSkinPalette.classic.optional(.appTint))
        XCTAssertEqual(ShelfCustomizationTheme.accentUIColor(for: .classic), UIColor.systemBlue)
    }

    func testPercentageFormattingDigitsAndFinishedState() {
        XCTAssertEqual(ShelfProgressTextFormatter.percentage(fraction: 0.3642, digits: 0), "36%")
        XCTAssertEqual(ShelfProgressTextFormatter.percentage(fraction: 0.3642, digits: 1), "36.4%")
        XCTAssertEqual(ShelfProgressTextFormatter.percentage(fraction: 0.3642, digits: 2), "36.42%")
        XCTAssertEqual(ShelfProgressTextFormatter.percentage(fraction: 0.999, digits: 2), "99.90%")
        XCTAssertEqual(ShelfProgressTextFormatter.percentage(fraction: 1, digits: 2), String(localized: "已读完"))
        XCTAssertEqual(ShelfProgressTextFormatter.percentage(fraction: 1.2, digits: 1), String(localized: "已读完"))
        XCTAssertEqual(ShelfProgressTextFormatter.percentage(fraction: nil, digits: 2), "")
        XCTAssertEqual(ShelfProgressTextFormatter.percentage(fraction: .nan, digits: 2), "")
        XCTAssertEqual(ShelfProgressTextFormatter.percentage(fraction: -1, digits: 1), "0.0%")
    }

    func testPrefixToggleAndMissingAuthorAreHandledByRenderer() {
        var config = BookshelfRowCustomizationConfiguration()
        var positionStyle = config.style(for: .readingPosition)
        let values = sampleValues
        XCTAssertEqual(values.text(for: .readingPosition, style: positionStyle), "读到 第 18 章 旧伞")
        XCTAssertEqual(values.text(for: .latestChapter, style: config.style(for: .latestChapter)), "最新 第 48 章 渡口")
        positionStyle.showsPrefix = false
        XCTAssertEqual(values.text(for: .readingPosition, style: positionStyle), "第 18 章 旧伞")
        var unreadStyle = config.style(for: .unreadCount)
        unreadStyle.showsPrefix = false
        XCTAssertEqual(values.text(for: .unreadCount, style: unreadStyle), "30 章未读")
        let pending = ShelfCustomRowValues(title: "书", readingPosition: "继续阅读", latestChapter: "读到 第 2 章")
        XCTAssertEqual(pending.text(for: .readingPosition, style: positionStyle), "继续阅读")
        XCTAssertEqual(pending.text(for: .latestChapter, style: config.style(for: .latestChapter)), "读到 第 2 章")
        XCTAssertEqual(pending.text(for: .author, style: config.style(for: .author)), "")
        config.setStyle(ShelfFieldStyle(fontSize: 200, weightDelta: -99, percentageFractionDigits: 7), for: .author)
        XCTAssertEqual(config.style(for: .author).fontSize, 36)
        XCTAssertEqual(config.style(for: .author).weightDelta, -3)
        XCTAssertEqual(config.style(for: .author).percentageFractionDigits, 2)
    }

    func testLegacySlotConfigurationMigratesEnabledFieldsAndStyles() throws {
        let raw = """
        {"version":1,"separator":"space","fields":[
          {"field":"title","isEnabled":false,"slot":{"column":0,"row":0},"offsetX":999,
           "style":{"fontSize":18,"fontName":"","isBold":true,"weightDelta":0,"isItalic":false}},
          {"field":"author","isEnabled":true,"slot":{"column":0,"row":1},"anchor":"leading",
           "style":{"fontSize":200,"fontName":"  PingFangSC-Regular ","isBold":true,"weightDelta":99,"isItalic":true}},
          {"field":"percentage","isEnabled":true,"slot":{"column":2,"row":0},"anchor":"top",
           "style":{"fontSize":15,"fontName":"","isBold":true,"weightDelta":0,"isItalic":false},"percentageFractionDigits":2},
          {"field":"readingPosition","isEnabled":true,"slot":{"column":1,"row":1},"anchor":"leading",
           "style":{"fontSize":13,"fontName":"","isBold":false,"weightDelta":0,"isItalic":false}},
          {"field":"unknownField","isEnabled":true,"slot":{"column":0,"row":2}}
        ]}
        """
        let library = try XCTUnwrap(BookshelfRowCustomizationStore.decode(raw))
        let config = library.current
        XCTAssertEqual(config.separator, .space)
        XCTAssertTrue(library.saved.isEmpty)
        XCTAssertEqual(config.lines, [ShelfLine([.percentage]),
                                      ShelfLine([.author, .readingPosition], trailing: .readingPosition)])
        XCTAssertFalse(config.lines.flatMap(\.fields).contains(.title))
        XCTAssertEqual(config.style(for: .author).fontSize, 36)
        XCTAssertEqual(config.style(for: .author).fontName, "PingFangSC-Regular")
        XCTAssertTrue(config.style(for: .author).isBold)
        XCTAssertEqual(config.style(for: .author).weightDelta, 3)
        XCTAssertTrue(config.style(for: .author).isItalic)
        XCTAssertEqual(config.style(for: .percentage).percentageFractionDigits, 2)
        XCTAssertFalse(config.style(for: .percentage).isBold, "旧版布局的阅读进度字重同样迁移为常规")
        XCTAssertEqual(config.style(for: .percentage).weightDelta, 0)
        XCTAssertEqual(config.style(for: .title).fontSize, 17, "未迁移的字段采用新版默认样式")
    }

    func testLegacyAllDisabledFallsBackToTitleLineAndGarbageIsRejected() throws {
        let disabled = """
        {"version":1,"separator":"dot","fields":[{"field":"title","isEnabled":false},{"field":"author","isEnabled":false}]}
        """
        let library = try XCTUnwrap(BookshelfRowCustomizationStore.decode(disabled))
        XCTAssertEqual(library.current.lines, [ShelfLine([.title])])
        XCTAssertNil(BookshelfRowCustomizationStore.decode(""))
        XCTAssertNil(BookshelfRowCustomizationStore.decode("not json"))
        XCTAssertNil(BookshelfRowCustomizationStore.decode("{}"))
        XCTAssertNil(BookshelfRowCustomizationStore.decode("[]"))
    }

    func testLibraryRoundTripNormalizesNamesAndLimits() throws {
        var config = BookshelfRowCustomizationConfiguration()
        config.lines = ShelfLayoutPreset.compact.lines
        config.setStyle(ShelfFieldStyle(fontSize: 22, fontName: "STSong", isItalic: true), for: .title)
        var saved: [ShelfLayoutEntry] = [ShelfLayoutEntry(name: "   ", configuration: config),
                                         ShelfLayoutEntry(name: String(repeating: "书", count: 40), configuration: config)]
        for index in 2..<24 {
            saved.append(ShelfLayoutEntry(name: "样式 \(index)", configuration: config))
        }
        let library = ShelfLayoutLibrary(current: config, saved: saved)
        let encoded = try XCTUnwrap(BookshelfRowCustomizationStore.encode(library))
        let decoded = try XCTUnwrap(BookshelfRowCustomizationStore.decode(encoded))
        XCTAssertEqual(decoded, library)
        XCTAssertEqual(decoded.saved.count, ShelfLayoutLibrary.maxSavedCount)
        XCTAssertEqual(decoded.saved[0].name, "自定义")
        XCTAssertEqual(decoded.saved[1].name, String(repeating: "书", count: ShelfLayoutLibrary.nameLimit))
        XCTAssertEqual(decoded.current.lines, ShelfLayoutPreset.compact.lines)
        XCTAssertEqual(decoded.current.style(for: .title).fontSize, 22)
        XCTAssertEqual(decoded.current.style(for: .title).fontName, "STSong")
        XCTAssertTrue(decoded.current.style(for: .title).isItalic)
        XCTAssertEqual(decoded.saved[0].configuration, config)
    }

    func testVersionedDecodeToleratesUnknownFieldsAndMissingStyleKeys() throws {
        let raw = """
        {"version":2,"current":{"lines":[{"fields":["title","futureField","percentage"],"trailing":"percentage"}],
         "separator":"dot","lineSpacing":99,"styles":[{"fontSize":30,"fontName":"  STSong  ","fontNameExtra":1}]},
         "saved":[{"id":"not-a-uuid","name":"我的样式","configuration":{"lines":[{"fields":["futureField"],"trailing":"nope"}]}},
                  "broken-entry"]}
        """
        let library = try XCTUnwrap(BookshelfRowCustomizationStore.decode(raw))
        XCTAssertEqual(library.current.lines, [ShelfLine([.title, .percentage], trailing: .percentage)])
        XCTAssertEqual(library.current.lineSpacing, 16)
        XCTAssertEqual(library.current.style(for: .title).fontSize, 30)
        XCTAssertEqual(library.current.style(for: .title).fontName, "STSong")
        XCTAssertEqual(library.current.style(for: .title).customColorHex, ShelfHexColor.fallback)
        XCTAssertEqual(library.current.style(for: .author).fontSize, 13)
        XCTAssertEqual(library.saved.count, 1)
        XCTAssertEqual(library.saved[0].name, "我的样式")
        XCTAssertEqual(library.saved[0].configuration.lines, [ShelfLine([.title])])
    }

    func testWeightUsesRelativeBaseline() {
        XCTAssertEqual(ShelfFieldStyle(isBold: false, weightDelta: 0).resolvedWeightValue, 0)
        XCTAssertEqual(ShelfFieldStyle(isBold: true, weightDelta: 0).resolvedWeightValue, 2)
        XCTAssertEqual(ShelfFieldStyle(isBold: true, weightDelta: 1).resolvedWeightValue, 3)
        XCTAssertEqual(ShelfFieldStyle(isBold: false, weightDelta: -2).resolvedWeightValue, -2)
    }

    func testVersion2LibraryMigratesProgressWeightToRegular() throws {
        var config = BookshelfRowCustomizationConfiguration()
        config.setStyle(ShelfFieldStyle(fontSize: 16, fontName: "STSong", isBold: true, weightDelta: 1,
                                        isItalic: true, color: .accent, showsPrefix: true,
                                        percentageFractionDigits: 2),
                        for: .percentage)
        var savedConfig = config
        savedConfig.setStyle(ShelfFieldStyle(fontSize: 12, isBold: true, color: .primary), for: .percentage)
        let stored = ShelfLayoutLibrary(current: config,
                                        saved: [ShelfLayoutEntry(name: "旧样式", configuration: savedConfig)])
        let raw = try XCTUnwrap(BookshelfRowCustomizationStore.encode(stored))
        // 模拟 v3 之前写入本机的记录。
        let legacyV2 = try mutateJSONObject(raw) { $0["version"] = 2 }
        let decoded = try XCTUnwrap(BookshelfRowCustomizationStore.decode(legacyV2))
        XCTAssertEqual(decoded.version, ShelfLayoutLibrary.currentVersion)
        XCTAssertEqual(decoded.saved.count, 1)
        let savedStyle = decoded.saved[0].configuration.style(for: .percentage)
        for style in [decoded.current.style(for: .percentage), savedStyle] {
            XCTAssertFalse(style.isBold)
            XCTAssertEqual(style.weightDelta, 0)
            XCTAssertEqual(style.resolvedWeightValue, 0)
        }
        let current = decoded.current.style(for: .percentage)
        XCTAssertEqual(current.fontSize, 16)
        XCTAssertEqual(current.fontName, "STSong")
        XCTAssertTrue(current.isItalic)
        XCTAssertEqual(current.color, .accent)
        XCTAssertEqual(current.percentageFractionDigits, 2)
        XCTAssertEqual(savedStyle.fontSize, 12)
        XCTAssertEqual(savedStyle.color, .primary)
        XCTAssertTrue(decoded.current.style(for: .title).isBold, "迁移不影响其他字段")
        XCTAssertTrue(decoded.saved[0].configuration.style(for: .title).isBold)
    }

    func testCurrentVersionKeepsCustomProgressWeightAndAcceptsV2Import() throws {
        var config = BookshelfRowCustomizationConfiguration()
        config.setStyle(ShelfFieldStyle(fontSize: 14, isBold: true, weightDelta: 1, color: .accent),
                        for: .percentage)
        let raw = try XCTUnwrap(BookshelfRowCustomizationStore.encode(ShelfLayoutLibrary(current: config)))
        let decoded = try XCTUnwrap(BookshelfRowCustomizationStore.decode(raw))
        XCTAssertEqual(decoded.current.style(for: .percentage).resolvedWeightValue, 3,
                       "迁移只执行一次，之后用户仍可自定义字重")
        let legacyV2 = try mutateJSONObject(raw) { $0["version"] = 2 }
        XCTAssertTrue(BookshelfRowCustomizationStore.isValidImportRecord(legacyV2),
                      "旧版 v2 导出仍可导入")
        let wrongStructuredVersion = try mutateJSONObject(raw) { $0["version"] = 1 }
        XCTAssertFalse(BookshelfRowCustomizationStore.isValidImportRecord(wrongStructuredVersion))
    }

    // MARK: - 配置导入校验

    private func makeValidV2ImportRecord() throws -> String {
        var configuration = BookshelfRowCustomizationConfiguration()
        configuration.lines = [ShelfLine([.title, .author, .latestChapter], trailing: .latestChapter)]
        configuration.setStyle(ShelfFieldStyle(fontSize: 20, isBold: true, color: .accent,
                                               showsPrefix: true, percentageFractionDigits: 2),
                               for: .title)
        let saved = [ShelfLayoutEntry(name: "我的样式", configuration: configuration)]
        return try XCTUnwrap(BookshelfRowCustomizationStore.encode(
            ShelfLayoutLibrary(current: configuration, saved: saved)
        ))
    }

    private func validLegacyLayoutJSON() -> String {
        """
        {"version":1,"separator":"space","fields":[
          {"field":"title","isEnabled":true,"slot":{"column":0,"row":0},"anchor":"top","offsetX":0,"offsetY":0,
           "style":{"fontSize":18,"fontName":"","isBold":true,"weightDelta":0,"isItalic":false},"percentageFractionDigits":2},
          {"field":"author","isEnabled":true,"slot":{"column":0,"row":1},"anchor":"leading","offsetX":0,"offsetY":0,
           "style":{"fontSize":13,"fontName":"","isBold":false,"weightDelta":0,"isItalic":false},"percentageFractionDigits":2},
          {"field":"percentage","isEnabled":true,"slot":{"column":2,"row":0},"anchor":"top","offsetX":0,"offsetY":0,
           "style":{"fontSize":15,"fontName":"","isBold":true,"weightDelta":0,"isItalic":false},"percentageFractionDigits":2},
          {"field":"readingPosition","isEnabled":true,"slot":{"column":1,"row":1},"anchor":"leading","offsetX":0,"offsetY":0,
           "style":{"fontSize":13,"fontName":"","isBold":false,"weightDelta":0,"isItalic":false},"percentageFractionDigits":1},
          {"field":"latestChapter","isEnabled":true,"slot":{"column":0,"row":3},"anchor":"bottom","offsetX":0,"offsetY":0,
           "style":{"fontSize":13,"fontName":"","isBold":false,"weightDelta":0,"isItalic":false},"percentageFractionDigits":1}
        ]}
        """
    }

    private func mutateJSONObject(
        _ raw: String, _ change: (inout [String: Any]) throws -> Void
    ) throws -> String {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        try change(&object)
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private func mutateV2Current(
        _ raw: String, _ change: (inout [String: Any]) throws -> Void
    ) throws -> String {
        try mutateJSONObject(raw) { root in
            var current = try XCTUnwrap(root["current"] as? [String: Any])
            try change(&current)
            root["current"] = current
        }
    }

    private func mutateLegacyField(
        _ raw: String, at index: Int = 0, _ change: (inout [String: Any]) throws -> Void
    ) throws -> String {
        try mutateJSONObject(raw) { root in
            var fields = try XCTUnwrap(root["fields"] as? [[String: Any]])
            var field = fields[index]
            try change(&field)
            fields[index] = field
            root["fields"] = fields
        }
    }

    func testImportValidatorRejectsMalformedAndDamagedRecords() throws {
        for raw in ["", "   ", "not json", "{}", "[]", "null", "\"text\""] {
            XCTAssertFalse(BookshelfRowCustomizationStore.isValidImportRecord(raw))
        }
        let validV2 = try makeValidV2ImportRecord()
        let validLegacy = validLegacyLayoutJSON()

        let wrongVersion = try mutateJSONObject(validV2) { $0["version"] = 99 }
        let malformedCurrent = try mutateJSONObject(validV2) { $0["current"] = ["lines": "broken"] }
        let malformedSaved = try mutateJSONObject(validV2) { $0["saved"] = "broken" }
        let malformedSavedEntry = try mutateJSONObject(validV2) { root in
            var saved = try XCTUnwrap(root["saved"] as? [[String: Any]])
            saved[0]["configuration"] = "broken"
            root["saved"] = saved
        }
        let invalidSeparator = try mutateV2Current(validV2) { $0["separator"] = "invalid" }
        let invalidLineSpacing = try mutateV2Current(validV2) { $0["lineSpacing"] = 99 }
        let missingStyles = try mutateV2Current(validV2) { $0.removeValue(forKey: "styles") }
        let invalidFontSize = try mutateV2Current(validV2) { current in
            var styles = try XCTUnwrap(current["styles"] as? [[String: Any]])
            styles[0]["fontSize"] = 999
            current["styles"] = styles
        }
        let invalidColor = try mutateV2Current(validV2) { current in
            var styles = try XCTUnwrap(current["styles"] as? [[String: Any]])
            styles[0]["color"] = "futureColor"
            current["styles"] = styles
        }
        let unknownField = try mutateV2Current(validV2) { current in
            var lines = try XCTUnwrap(current["lines"] as? [[String: Any]])
            lines[0]["fields"] = ["title", "futureField", "latestChapter"]
            current["lines"] = lines
        }
        let duplicateField = try mutateV2Current(validV2) { current in
            var lines = try XCTUnwrap(current["lines"] as? [[String: Any]])
            lines[0]["fields"] = ["title", "title", "latestChapter"]
            current["lines"] = lines
        }
        let danglingTrailing = try mutateV2Current(validV2) { current in
            var lines = try XCTUnwrap(current["lines"] as? [[String: Any]])
            lines[0]["trailing"] = "author"
            current["lines"] = lines
        }
        for damaged in [wrongVersion, malformedCurrent, malformedSaved, malformedSavedEntry,
                        invalidSeparator, invalidLineSpacing, missingStyles, invalidFontSize,
                        invalidColor, unknownField, duplicateField, danglingTrailing] {
            XCTAssertFalse(BookshelfRowCustomizationStore.isValidImportRecord(damaged))
        }

        let invalidLegacySeparator = try mutateJSONObject(validLegacy) { $0["separator"] = "comma" }
        let invalidLegacyField = try mutateLegacyField(validLegacy) { $0["field"] = "futureField" }
        let invalidLegacySlot = try mutateLegacyField(validLegacy) { $0["slot"] = ["column": 9, "row": 0] }
        let invalidLegacyStyle = try mutateLegacyField(validLegacy) { field in
            var style = try XCTUnwrap(field["style"] as? [String: Any])
            style["fontSize"] = "large"
            field["style"] = style
        }
        for damaged in [invalidLegacySeparator, invalidLegacyField, invalidLegacySlot, invalidLegacyStyle] {
            XCTAssertFalse(BookshelfRowCustomizationStore.isValidImportRecord(damaged))
        }
    }

    @MainActor
    func testValidV2AndLegacyLayoutsPassImportValidation() throws {
        let validV2 = try makeValidV2ImportRecord()
        let validLegacy = validLegacyLayoutJSON()
        XCTAssertTrue(BookshelfRowCustomizationStore.isValidImportRecord(validV2))
        XCTAssertTrue(BookshelfRowCustomizationStore.isValidImportRecord(validLegacy))

        let migrated = try XCTUnwrap(BookshelfRowCustomizationStore.decode(validLegacy))
        XCTAssertEqual(migrated.current.separator, .space)
        XCTAssertEqual(migrated.current.lines.count, 3)
        XCTAssertEqual(migrated.current.lines[0], ShelfLine([.title, .percentage], trailing: .percentage))

        let suiteName = "bookshelf.customization.import.positive.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let v2Package = ConfigTransferPackage(entries: [
            ConfigTransferEntry(key: BookshelfRowCustomizationStore.storageKey, kind: .string, value: validV2)
        ])
        _ = try ConfigTransferService.apply(v2Package, to: defaults)
        let loadedV2 = BookshelfRowCustomizationStore.load(from: defaults)
        XCTAssertEqual(loadedV2.saved.map(\.name), ["我的样式"])
        XCTAssertEqual(loadedV2.current.lines,
                       [ShelfLine([.title, .author, .latestChapter], trailing: .latestChapter)])

        defaults.removeObject(forKey: BookshelfRowCustomizationStore.storageKey)
        let legacyPackage = ConfigTransferPackage(entries: [
            ConfigTransferEntry(key: BookshelfRowCustomizationStore.storageKey, kind: .string, value: validLegacy)
        ])
        _ = try ConfigTransferService.apply(legacyPackage, to: defaults)
        let loadedLegacy = BookshelfRowCustomizationStore.load(from: defaults)
        XCTAssertEqual(loadedLegacy.current.separator, .space)
        XCTAssertEqual(loadedLegacy.current.lines.count, 3)
    }

    @MainActor
    func testInvalidImportIsRejectedAndPreservesSavedStyles() throws {
        let validLibraryRaw = try makeValidV2ImportRecord()
        let suiteName = "bookshelf.customization.import.reject.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(validLibraryRaw, forKey: BookshelfRowCustomizationStore.storageKey)

        let damagedRecord = try mutateJSONObject(validLibraryRaw) { root in
            root["current"] = ["lines": "broken"]
            root["saved"] = "broken"
        }
        XCTAssertNotNil(BookshelfRowCustomizationStore.decode(damagedRecord),
                        "本地容错读取会退回默认值，因此导入校验必须与它分开")
        XCTAssertFalse(BookshelfRowCustomizationStore.isValidImportRecord(damagedRecord))

        let invalidPackage = ConfigTransferPackage(entries: [
            ConfigTransferEntry(key: BookshelfRowCustomizationStore.storageKey, kind: .string, value: damagedRecord)
        ])
        XCTAssertThrowsError(try ConfigTransferService.apply(invalidPackage, to: defaults))
        XCTAssertEqual(defaults.string(forKey: BookshelfRowCustomizationStore.storageKey), validLibraryRaw)

        let mixedPackage = ConfigTransferPackage(entries: [
            ConfigTransferEntry(key: "bs_showUpdateBadge", kind: .bool, value: "true"),
            ConfigTransferEntry(key: BookshelfRowCustomizationStore.storageKey, kind: .string, value: damagedRecord)
        ])
        XCTAssertThrowsError(try ConfigTransferService.apply(mixedPackage, to: defaults))
        XCTAssertNil(defaults.object(forKey: "bs_showUpdateBadge"), "拒绝导入时不能留下部分写入")
        XCTAssertEqual(defaults.string(forKey: BookshelfRowCustomizationStore.storageKey), validLibraryRaw)

        let reloaded = BookshelfRowCustomizationStore.load(from: defaults)
        XCTAssertEqual(reloaded.saved.map(\.name), ["我的样式"])
        XCTAssertEqual(reloaded.current.lines,
                       [ShelfLine([.title, .author, .latestChapter], trailing: .latestChapter)])
    }

    func testLocalPDFTitleDoesNotMoveBetweenCompactAndUpdatesPresets() {
        let pdfValues = ShelfCustomRowValues(title: "江南园林图录", author: "作者",
                                             readingPosition: "第 126 页", percentage: 0.625,
                                             bookType: "PDF")
        var compact = BookshelfRowCustomizationConfiguration()
        compact.lines = ShelfLayoutPreset.compact.lines
        var updates = BookshelfRowCustomizationConfiguration()
        updates.lines = ShelfLayoutPreset.updates.lines
        let compactResult = layout(compact, values: pdfValues)
        let updatesResult = layout(updates, values: pdfValues)
        let compactTitle = block(.title, in: compactResult)!
        let updatesTitle = block(.title, in: updatesResult)!
        XCTAssertEqual(compactTitle.frame.minY, updatesTitle.frame.minY, accuracy: 0.01)
        XCTAssertEqual(compactTitle.frame.height, updatesTitle.frame.height, accuracy: 0.01)
        XCTAssertEqual(compactTitle.frame.minY, ShelfRowLayoutEngine.topContentInset, accuracy: 0.01)
    }

    func testAllPreviewSamplesUseUniformFieldHeightInEveryPreset() {
        for preset in ShelfLayoutPreset.allCases {
            var config = BookshelfRowCustomizationConfiguration()
            config.lines = preset.lines
            for sample in ShelfPreviewSample.allCases {
                let result = layout(config, values: sample.values)
                let ownHeights = result.blocks.map { fakeMeasure($0.field, $0.text, $0.style).height }
                let expected = ownHeights.max() ?? 0
                XCTAssertEqual(result.blocks.count, ownHeights.count)
                for block in result.blocks {
                    XCTAssertEqual(block.frame.height, expected, accuracy: 0.01,
                                   "\(sample.title) / \(preset.title) 的「\(block.field.title)」应与整行字段等高")
                }
                if let top = result.blocks.map(\.frame.minY).min() {
                    XCTAssertEqual(top, ShelfRowLayoutEngine.topContentInset, accuracy: 0.01)
                }
                assertNoOverlap(result)
            }
        }
    }

    func testLocalPDFUsesSameFieldHeightInAllDefaultPresets() {
        let values = ShelfPreviewSample.pdf.values
        var heights: [CGFloat] = []
        for preset in ShelfLayoutPreset.allCases {
            var config = BookshelfRowCustomizationConfiguration()
            config.lines = preset.lines
            let result = layout(config, values: values)
            // 默认预设都不含阅读进度：本地 PDF 在三个预设下只显示书名与读到章节。
            XCTAssertEqual(Set(result.blocks.map(\.field)), [.title, .readingPosition])
            heights.append(contentsOf: result.blocks.map(\.frame.height))
        }
        XCTAssertFalse(heights.isEmpty)
        // 书名（17pt）是本地 PDF 可见字段中最高的一个，三个默认样式都应统一到同一字段高度。
        let expected = fakeMeasure(.title, values.title, ShelfCustomField.title.defaultStyle).height
        for height in heights {
            XCTAssertEqual(height, expected, accuracy: 0.01)
        }
    }

    func testUpdatesPresetGrowsRowToFitUniformFieldHeight() {
        var config = BookshelfRowCustomizationConfiguration()
        config.lines = ShelfLayoutPreset.updates.lines
        let result = layout(config)
        let fieldHeight = fakeMeasure(.title, sampleValues.title, config.style(for: .title)).height
        XCTAssertEqual(fieldHeight, 21)
        XCTAssertEqual(result.blocks.count, 5)
        XCTAssertTrue(result.blocks.allSatisfy { abs($0.frame.height - fieldHeight) < 0.01 })
        XCTAssertEqual(result.infoHeight,
                       ShelfRowLayoutEngine.topContentInset + fieldHeight * 4 + 3 * 3, accuracy: 0.01)
        XCTAssertEqual(result.infoHeight, 96)
        XCTAssertEqual(result.rowHeight, result.infoHeight + 24)
        assertNoOverlap(result)
        // 日常三行仍落在 84pt 字段区内，行高不变。
        config.lines = ShelfLayoutPreset.daily.lines
        let daily = layout(config)
        XCTAssertEqual(daily.infoHeight, 84)
        XCTAssertTrue(daily.blocks.allSatisfy { abs($0.frame.height - fieldHeight) < 0.01 })
    }

    @MainActor
    func testEditingDraftAutosavesWithoutChangingAppliedLibraryUntilApply() throws {
        let suiteName = "bookshelf.customization.draft.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = BookshelfRowCustomizationStore(defaults: defaults)
        let applied = store.library
        var edited = applied
        edited.current.lines = ShelfLayoutPreset.compact.lines
        edited.current.setStyle(ShelfFieldStyle(fontSize: 21, isBold: true, color: .accent,
                                                showsPrefix: true, percentageFractionDigits: 1),
                                for: .title)
        edited.saved.append(ShelfLayoutEntry(name: "我的样式", configuration: edited.current))
        store.saveDraft(edited)
        XCTAssertEqual(store.library.current, applied.current)
        XCTAssertTrue(store.library.saved.isEmpty)
        XCTAssertEqual(BookshelfRowCustomizationStore.load(from: defaults).current, applied.current)

        // 个人样式保存后立即进入已保存样式库和存储，不等待“应用”；书架当前样式保持旧值。
        store.persistSavedStyles(edited.saved)
        XCTAssertEqual(store.library.current, applied.current)
        XCTAssertEqual(store.library.saved.map(\.name), ["我的样式"])
        XCTAssertEqual(BookshelfRowCustomizationStore.load(from: defaults).current, applied.current)
        XCTAssertEqual(BookshelfRowCustomizationStore.load(from: defaults).saved.map(\.name), ["我的样式"])

        let reopened = BookshelfRowCustomizationStore(defaults: defaults)
        XCTAssertEqual(reopened.editingLibrary().current.lines, ShelfLayoutPreset.compact.lines)
        XCTAssertEqual(reopened.editingLibrary().saved.map(\.name), ["我的样式"])
        XCTAssertEqual(reopened.library.current, applied.current)

        XCTAssertTrue(reopened.replace(with: reopened.editingLibrary()))
        let afterApply = BookshelfRowCustomizationStore(defaults: defaults)
        XCTAssertEqual(afterApply.library.current.lines, ShelfLayoutPreset.compact.lines)
        XCTAssertEqual(afterApply.library.saved.map(\.name), ["我的样式"])
    }

    func testUnnamedStyleNameAutoNumbers() {
        let config = BookshelfRowCustomizationConfiguration()
        let first = ShelfLayoutEntry(name: "自定义", configuration: config)
        let second = ShelfLayoutEntry(name: "自定义 2", configuration: config)
        let other = ShelfLayoutEntry(name: "日常", configuration: config)
        XCTAssertEqual(ShelfLayoutLibrary.unnamedStyleName(existing: []), "自定义")
        XCTAssertEqual(ShelfLayoutLibrary.unnamedStyleName(existing: [first]), "自定义 2")
        XCTAssertEqual(ShelfLayoutLibrary.unnamedStyleName(existing: [first, second]), "自定义 3")
        XCTAssertEqual(ShelfLayoutLibrary.unnamedStyleName(existing: [other]), "自定义")
    }

    @MainActor
    func testUndoLayoutAndApplyKeepsSavedStylesAddedAfterHistorySnapshot() throws {
        let suiteName = "bookshelf.customization.undoApply.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = BookshelfRowCustomizationStore(defaults: defaults)
        let initialCurrent = store.library.current

        var adjusted = initialCurrent
        adjusted.lines = ShelfLayoutPreset.compact.lines
        // 布局回退历史只保存 current 快照；另存 A 立即写入已保存样式库，不进入回退历史。
        let historySnapshot = initialCurrent
        let styleA = ShelfLayoutEntry(name: "A", configuration: adjusted)
        XCTAssertTrue(store.persistSavedStyles([styleA]))

        var draftAfterUndo = store.editingLibrary()
        draftAfterUndo.current = historySnapshot
        draftAfterUndo.saved = []
        store.saveDraft(draftAfterUndo)
        XCTAssertEqual(store.library.saved.map(\.name), ["A"])
        XCTAssertEqual(store.library.current, initialCurrent)

        XCTAssertTrue(store.applyConfiguration(historySnapshot))
        let reopened = BookshelfRowCustomizationStore(defaults: defaults)
        XCTAssertEqual(reopened.library.current, initialCurrent)
        XCTAssertEqual(reopened.library.saved.map(\.name), ["A"])
        XCTAssertEqual(reopened.library.saved.first?.configuration.lines, ShelfLayoutPreset.compact.lines)
        XCTAssertEqual(reopened.editingLibrary().saved.map(\.name), ["A"])
    }

    // MARK: - 书封模式

    func testCoverDefaultsAndPresets() {
        let config = BookshelfRowCustomizationConfiguration(mode: .cover)
        XCTAssertEqual(config.lines, [ShelfLine([.title]), ShelfLine([.readingPosition])])
        XCTAssertEqual(config.lineSpacing, 2)
        XCTAssertEqual(config.booksPerRow, 3)
        XCTAssertEqual(config.style(for: .title).fontSize, 14)
        XCTAssertTrue(config.style(for: .title).isBold)
        XCTAssertEqual(config.style(for: .title).maxLines, 1)
        XCTAssertEqual(config.style(for: .title).align, .left)
        XCTAssertEqual(config.style(for: .readingPosition).showsPrefix, false)
        XCTAssertEqual(config.style(for: .percentage).showsPrefix, false)
        XCTAssertEqual(config.style(for: .unreadCount).color, .secondary)
        XCTAssertEqual(config.style(for: .updateStatus).color, .accent)
        // 列表默认保持不变
        let list = BookshelfRowCustomizationConfiguration()
        XCTAssertEqual(list.style(for: .title).fontSize, 17)
        XCTAssertEqual(list.style(for: .unreadCount).color, .accent)
        // 预设顺序：作者 / 读到 / 进度 / 追更；默认（读到）不含阅读进度，「进度」预设为书名 / 阅读进度
        XCTAssertEqual(ShelfCoverLayoutPreset.allCases.map(\.title), ["作者", "读到", "进度", "追更"])
        XCTAssertEqual(ShelfCoverLayoutPreset.author.lines, [ShelfLine([.title]), ShelfLine([.author])])
        XCTAssertEqual(ShelfCoverLayoutPreset.readTo.lines, [ShelfLine([.title]), ShelfLine([.readingPosition])])
        XCTAssertEqual(ShelfCoverLayoutPreset.progress.lines, [ShelfLine([.title]), ShelfLine([.percentage])])
        XCTAssertEqual(ShelfCoverLayoutPreset.updates.lines,
                       [ShelfLine([.title]), ShelfLine([.unreadCount]), ShelfLine([.latestChapter])])
        XCTAssertFalse(config.lines.flatMap(\.fields).contains(.percentage), "书封默认预设不含阅读进度")
        XCTAssertEqual(ShelfLayoutLibrary(mode: .cover).current, config)
    }

    func testListPresetsExcludeReadingProgressByDefaultAndProgressCanBeAddedManually() {
        for preset in ShelfLayoutPreset.allCases {
            XCTAssertFalse(preset.lines.flatMap(\.fields).contains(.percentage),
                           "列表预设「\(preset.title)」默认不含阅读进度")
        }
        // 列表与书封默认都可在逐行排版里自行加入阅读进度。
        var config = BookshelfRowCustomizationConfiguration()
        XCTAssertTrue(config.unusedFields.contains(.percentage))
        config.place(.percentage, in: 0)
        XCTAssertEqual(config.lines[0].fields, [.title, .percentage])
        var cover = BookshelfRowCustomizationConfiguration(mode: .cover)
        XCTAssertTrue(cover.unusedFields.contains(.percentage))
        cover.place(.percentage, in: 1)
        XCTAssertEqual(cover.lines[1].fields, [.readingPosition, .percentage])
    }

    func testBuiltInPresetListFollowsModeCatalog() {
        XCTAssertEqual(ShelfCustomizationMode.list.builtInPresets.map(\.id),
                       ["preset.compact", "preset.daily", "preset.updates"])
        XCTAssertEqual(ShelfCustomizationMode.list.builtInPresets.map(\.title), ["精简", "日常", "追更"])
        XCTAssertEqual(ShelfCustomizationMode.list.builtInPresets.map(\.lines),
                       ShelfLayoutPreset.allCases.map(\.lines))

        XCTAssertEqual(ShelfCustomizationMode.cover.builtInPresets.map(\.id),
                       ["preset.author", "preset.readTo", "preset.progress", "preset.updates"])
        XCTAssertEqual(ShelfCustomizationMode.cover.builtInPresets.map(\.title), ["作者", "读到", "进度", "追更"])
        XCTAssertEqual(ShelfCustomizationMode.cover.builtInPresets.map(\.lines),
                       ShelfCoverLayoutPreset.allCases.map(\.lines))
    }

    func testPercentagePrefixOnlyWhenEnabledAndNotFinished() {
        let values = sampleValues
        var style = ShelfFieldStyle(fontSize: 11, showsPrefix: false)
        XCTAssertEqual(values.text(for: .percentage, style: style), "36.4%")
        style.showsPrefix = true
        XCTAssertEqual(values.text(for: .percentage, style: style), "读到 36.4%")
        let finished = ShelfCustomRowValues(title: "书", percentage: 1)
        XCTAssertEqual(finished.text(for: .percentage, style: style), "已读完")
        style.percentageFractionDigits = 0
        XCTAssertEqual(values.text(for: .percentage, style: style), "读到 36%")
    }

    private func coverLayout(_ config: BookshelfRowCustomizationConfiguration, width: CGFloat,
                             values: ShelfCustomRowValues? = nil,
                             scale: CGFloat = 1) -> ShelfRowLayoutResult {
        let options = ShelfTextLayoutOptions.cover(scale: scale)
        return ShelfRowLayoutEngine.layout(
            configuration: config, values: values ?? sampleValues, canvasWidth: width,
            options: options, measureHeight: { field, text, style, maxWidth in
                let single = self.fakeMeasure(field, text, style)
                guard style.maxLines > 1 else { return single.height }
                let lines = max(1, min(style.maxLines, Int(ceil(single.width / max(1, maxWidth)))))
                return single.height * CGFloat(lines)
            }, measure: fakeMeasure
        )
    }

    func testCoverLayoutSupportsPerFieldAlignment() {
        var config = BookshelfRowCustomizationConfiguration(mode: .cover)
        var titleStyle = config.style(for: .title)
        titleStyle.align = .center
        config.setStyle(titleStyle, for: .title)
        var readStyle = config.style(for: .readingPosition)
        readStyle.align = .right
        config.setStyle(readStyle, for: .readingPosition)
        let result = coverLayout(config, width: 100)
        XCTAssertEqual(result.blocks.count, 2)
        let title = block(.title, in: result)!
        let read = block(.readingPosition, in: result)!
        XCTAssertEqual(title.alignment, .center)
        XCTAssertEqual(title.frame.minX, 0, accuracy: 0.01)
        XCTAssertEqual(title.frame.width, 100, accuracy: 0.01)
        XCTAssertEqual(read.alignment, .right)
        XCTAssertEqual(read.frame.width, 100, accuracy: 0.01)
        XCTAssertLessThan(result.infoHeight, ShelfRowLayoutResult.baseInfoHeight)

        // 同一行多个字段有剩余空间：靠左在左、靠右在右
        var mixed = BookshelfRowCustomizationConfiguration(mode: .cover)
        mixed.lines = [ShelfLine([.author, .percentage])]
        var pct = mixed.style(for: .percentage)
        pct.align = .right
        mixed.setStyle(pct, for: .percentage)
        let mixedResult = coverLayout(mixed, width: 282)
        let author = block(.author, in: mixedResult)!
        let percentage = block(.percentage, in: mixedResult)!
        XCTAssertEqual(author.frame.minX, 0, accuracy: 0.01)
        XCTAssertEqual(percentage.frame.maxX, 282, accuracy: 0.01)
        XCTAssertEqual(mixedResult.separators.count, 0)
        XCTAssertFalse(mixedResult.isExpanded)
    }

    func testCoverLayoutNeverExpandsEvenWithManyFields() {
        var config = BookshelfRowCustomizationConfiguration(mode: .cover)
        config.lines = [ShelfLine(ShelfCustomField.allCases)]
        let result = coverLayout(config, width: 60)
        XCTAssertFalse(result.isExpanded)
        XCTAssertEqual(result.infoWidth, 60, accuracy: 0.01)
        XCTAssertEqual(result.blocks.count, ShelfCustomField.allCases.count)
        for item in result.blocks {
            XCTAssertGreaterThanOrEqual(item.frame.minX, -0.01)
            XCTAssertLessThanOrEqual(item.frame.maxX, 60.01)
        }
    }

    func testCoverScaleKeepsTextLegibleAtFourAndFivePerRow() {
        // 相对 3 列基准，下限 0.90、上限 1.75：4–5 本/行时字号不再继续缩小
        XCTAssertEqual(ShelfCoverTextMetrics.scale(itemWidth: 59, referenceWidth: 109), 0.9, accuracy: 0.0001)
        XCTAssertEqual(ShelfCoverTextMetrics.scale(itemWidth: 78, referenceWidth: 109), 0.9, accuracy: 0.0001)
        XCTAssertEqual(ShelfCoverTextMetrics.scale(itemWidth: 109, referenceWidth: 109), 1.0, accuracy: 0.0001)
        XCTAssertEqual(ShelfCoverTextMetrics.scale(itemWidth: 173, referenceWidth: 109), 173.0 / 109.0, accuracy: 0.001)
        XCTAssertEqual(ShelfCoverTextMetrics.scale(itemWidth: 361, referenceWidth: 109), 1.75, accuracy: 0.0001)

        let config = BookshelfRowCustomizationConfiguration(mode: .cover)
        let result = coverLayout(config, width: 59, scale: 0.9)
        let title = block(.title, in: result)!
        XCTAssertEqual(title.style.fontSize, 13, "14pt × 0.9 四舍五入为 13pt")
        XCTAssertEqual(result.blocks.first(where: { $0.field == .readingPosition })?.style.fontSize, 10,
                       "11pt × 0.9 四舍五入为 10pt")
    }

    func testCoverStyleMaxLinesAndAlignmentDecodeDefaults() throws {
        var config = BookshelfRowCustomizationConfiguration(mode: .cover)
        var style = config.style(for: .title)
        style.align = .center
        style.maxLines = 2
        config.setStyle(style, for: .title)
        config.booksPerRow = 5
        let raw = try XCTUnwrap(BookshelfRowCustomizationStore.encode(ShelfLayoutLibrary(current: config)))
        XCTAssertTrue(BookshelfRowCustomizationStore.isValidImportRecord(raw))
        let decoded = try XCTUnwrap(BookshelfRowCustomizationStore.decode(raw))
        XCTAssertEqual(decoded.current.style(for: .title).align, .center)
        XCTAssertEqual(decoded.current.style(for: .title).maxLines, 2)
        XCTAssertEqual(decoded.current.booksPerRow, 5)

        // 越界值在严格校验中被拒绝
        let badBooksPerRow = try mutateJSONObject(raw) { root in
            var current = try XCTUnwrap(root["current"] as? [String: Any])
            current["booksPerRow"] = 6
            root["current"] = current
        }
        XCTAssertFalse(BookshelfRowCustomizationStore.isValidImportRecord(badBooksPerRow))
        let badAlign = try mutateV2Current(raw) { current in
            var styles = try XCTUnwrap(current["styles"] as? [[String: Any]])
            styles[0]["align"] = "justify"
            current["styles"] = styles
        }
        XCTAssertFalse(BookshelfRowCustomizationStore.isValidImportRecord(badAlign))
        let badMaxLines = try mutateV2Current(raw) { current in
            var styles = try XCTUnwrap(current["styles"] as? [[String: Any]])
            styles[0]["maxLines"] = 4
            current["styles"] = styles
        }
        XCTAssertFalse(BookshelfRowCustomizationStore.isValidImportRecord(badMaxLines))
    }

    func testVersion3RecordMigratesPercentagePrefixOff() throws {
        var config = BookshelfRowCustomizationConfiguration()
        var pct = config.style(for: .percentage)
        pct.showsPrefix = true
        config.setStyle(pct, for: .percentage)
        config.booksPerRow = 4
        let raw = try XCTUnwrap(BookshelfRowCustomizationStore.encode(ShelfLayoutLibrary(current: config)))
        let legacyV3 = try mutateJSONObject(raw) { $0["version"] = 3 }
        XCTAssertTrue(BookshelfRowCustomizationStore.isValidImportRecord(legacyV3))
        let decoded = try XCTUnwrap(BookshelfRowCustomizationStore.decode(legacyV3))
        XCTAssertEqual(decoded.current.style(for: .percentage).showsPrefix, false)
        XCTAssertEqual(decoded.current.style(for: .title).align, .left)
        XCTAssertEqual(decoded.current.booksPerRow, 4)
        // v4 记录保留用户主动开启的前缀
        let v4 = try XCTUnwrap(BookshelfRowCustomizationStore.decode(raw))
        XCTAssertEqual(v4.current.style(for: .percentage).showsPrefix, true)
    }
}
