import XCTest
import UIKit
@testable import mtsk

/// `ReaderDialogueHighlighter`: 中文单引号与半角单/双引号加入配对，
/// 原有 `“”`、`「」`、`『』` 的配对结果与范围坐标必须保持不变。
final class ReaderDialogueHighlighterTests: XCTestCase {
    private func texts(_ text: String, includesQuotationMarks: Bool = false) -> [[String]] {
        let source = text as NSString
        return ReaderDialogueHighlighter
            .dialogues(in: text, includesQuotationMarks: includesQuotationMarks)
            .map { $0.compactMap { range in
                NSIntersectionRange(range, NSRange(location: 0, length: source.length)) == range
                    ? source.substring(with: range)
                    : nil
            } }
    }

    // MARK: - 原有双引号回归

    func testExistingDoubleQuotesStillPair() {
        XCTAssertEqual(texts("她说：“山间有风。”"), [["山间有风。"]])
        XCTAssertEqual(texts("「月亮出来了。」"), [["月亮出来了。"]])
        XCTAssertEqual(texts("『夜行』"), [["夜行"]])
    }

    func testNestedQuotesCollapseToOuterDialogue() {
        XCTAssertEqual(texts("他说：“她喊「快走」。”"), [["她喊", "快走", "。"]])
    }

    func testEmptyPairIsIgnored() {
        XCTAssertEqual(texts("“”“”"), [])
    }

    // MARK: - 中文单引号

    func testCurlySingleQuotesPair() {
        XCTAssertEqual(texts("他说：‘走吧。’"), [["走吧。"]])
    }

    func testCurlySingleNestedInsideDoubleIsStripped() {
        XCTAssertEqual(texts("她说：“我听见‘风声’了。”"), [["我听见", "风声", "了。"]])
    }

    func testLoneApostropheIsNotADialogue() {
        XCTAssertEqual(texts("It’s fine"), [])
        XCTAssertEqual(texts("代号‘Z 的单引号"), [])
    }

    // MARK: - 半角引号

    func testStraightDoubleQuotesPair() {
        XCTAssertEqual(texts("He said \"go now\""), [["go now"]])
    }

    func testStraightSingleQuotesPair() {
        XCTAssertEqual(texts("He said 'go now'"), [["go now"]])
    }

    func testMixedStraightQuoteKindsPairTogether() {
        XCTAssertEqual(texts("他喊 \"hello'"), [["hello"]])
    }

    func testStraightQuotesNestedInsideCurlyDouble() {
        XCTAssertEqual(texts("她说：“听 \"风声\" 就行。”"), [["听 ", "风声", " 就行。"]])
    }

    func testStraightDoubleNestedSingleKeepsInnerDialogueAndQuoteMarks() {
        XCTAssertEqual(texts("他说：\"外层 '内层' 外层。\""), [["外层 ", "内层", " 外层。"]])
        XCTAssertEqual(
            texts("他说：\"外层 '内层' 外层。\"", includesQuotationMarks: true),
            [["\"", "外层 ", "'", "内层", "'", " 外层。", "\""]]
        )
    }

    func testCurlyDoubleNestedSingleIncludesBothQuoteLevels() {
        XCTAssertEqual(
            texts("“外层‘内层’外层”", includesQuotationMarks: true),
            [["“", "外层", "‘", "内层", "’", "外层", "”"]]
        )
    }

    func testLenticularBracketsPairAndColorNestedContent() {
        XCTAssertEqual(texts("【系统提示】"), [["系统提示"]])
        XCTAssertEqual(texts("【系统提示】", includesQuotationMarks: true), [["【", "系统提示", "】"]])
        XCTAssertEqual(texts("【外【内】外】"), [["外", "内", "外"]])
        XCTAssertEqual(
            texts("【外【内】外】", includesQuotationMarks: true),
            [["【", "外", "【", "内", "】", "外", "】"]]
        )
        XCTAssertEqual(
            texts("她说：“听见【提示】了。”", includesQuotationMarks: true),
            [["“", "听见", "【", "提示", "】", "了。", "”"]]
        )
        XCTAssertEqual(texts("【没有收尾"), [])
    }

    func testNestedSpansRetainOwnerAndDepth() {
        let sample = "\"A 'B' C\" \"D\""
        let source = sample as NSString
        let spans = ReaderDialogueHighlighter.spans(in: sample, includesQuotationMarks: true)
        XCTAssertEqual(
            spans.map { "\(source.substring(with: $0.range)):r\($0.rootIndex)p\($0.pairIndex)d\($0.depth)" },
            ["\":r0p0d0", "A :r0p0d0", "':r0p1d1", "B:r0p1d1", "':r0p1d1", " C:r0p0d0", "\":r0p0d0",
             "\":r1p2d0", "D:r1p2d0", "\":r1p2d0"]
        )
    }

    func testUnpairedStraightQuoteIsIgnored() {
        XCTAssertEqual(texts("Mark is 6\" tall"), [])
        XCTAssertEqual(texts("don't stop"), [])
    }

    // MARK: - 词内撇号

    /// PR #40 review：`I'm` 里的撇号曾与半角双引号同族配对，导致 `"I'm here."`
    /// 在 `I'm` 处提前收尾，只高亮 `I`。词内撇号必须当普通正文。
    func testApostropheInsideWordDoesNotCloseStraightDoubleQuote() {
        XCTAssertEqual(texts("He said \"I'm here.\""), [["I'm here."]])
    }

    func testApostropheInsideWordKeptInSingleQuotedDialogue() {
        XCTAssertEqual(texts("He said 'don't stop'"), [["don't stop"]])
    }

    func testCurlyApostropheInsideWordIsPreserved() {
        XCTAssertEqual(texts("她说：“It’s fine.”"), [["It’s fine."]])
    }

    func testApostropheInsideWordDoesNotSplitHighlight() {
        // 分段时撇号不是断点，整句中段不会被切成两截。
        XCTAssertEqual(texts("don't stop and don't go"), [])
        XCTAssertEqual(texts("\"don't stop\""), [["don't stop"]])
    }

    func testApostropheAtWordEdgeStillActsAsQuote() {
        // 只有「前后都是字母」才算词内撇号；引号紧贴词边时仍正常闭合。
        XCTAssertEqual(texts("'ask'"), [["ask"]])
        XCTAssertEqual(texts("她说'走'"), [["走"]])
    }

    func testContractionsAreNotDialogueBoundaries() {
        XCTAssertEqual(texts("John's friend won't go."), [])
        XCTAssertEqual(texts("John’s friend won’t go."), [])
        XCTAssertEqual(texts("他说 'go now'，John's ready."), [["go now"]])
    }

    // MARK: - includesQuotationMarks

    func testQuotationMarksIncludedForCurlySingle() {
        XCTAssertEqual(texts("‘走吧。’", includesQuotationMarks: true), [["‘", "走吧。", "’"]])
    }

    func testQuotationMarksIncludedForStraightQuotes() {
        XCTAssertEqual(texts("\"go\"", includesQuotationMarks: true), [["\"", "go", "\""]])
    }

    /// 半角引号不扩两格，否则会把前一格的空格当引号着色。
    func testIncludedQuotesNeverWidenBeyondThePair() {
        let text = "He said \"go\""
        let ranges = ReaderDialogueHighlighter.dialogues(in: text, includesQuotationMarks: true).flatMap { $0 }
        let source = text as NSString
        XCTAssertEqual(ranges.map { source.substring(with: $0) }, ["\"", "go", "\""])
    }

    // MARK: - 坐标与混合文本

    func testRangesUseUTF16Coordinates() {
        let text = "😀说：“好”"
        let ranges = ReaderDialogueHighlighter.ranges(in: text)
        let source = text as NSString
        XCTAssertEqual(ranges.map { source.substring(with: $0) }, ["好"])
    }

    func testMixedDialogueKindsInOneParagraph() {
        XCTAssertEqual(
            texts("“一。”然后 ‘二。’ 再 \"three\""),
            [["一。"], ["二。"], ["three"]]
        )
    }

    func testUnclosedQuotesProduceNothing() {
        XCTAssertEqual(texts("“没有收尾的对话"), [])
        XCTAssertEqual(texts("'unterminated"), [])
    }

    // MARK: - 与渲染器口径一致

    func testTextWithoutQuotesProducesNoDialogues() {
        XCTAssertTrue(ReaderDialogueHighlighter.dialogues(in: "平平无奇的正文。").isEmpty)
    }

    // MARK: - 单色与多色着色

    private func colorCodes(_ text: String, mode: ReaderDialogueHighlightSettings.Mode) -> String {
        let colors = ["FF0000", "00FF00", "0000FF"]
        let settings = ReaderDialogueHighlightSettings(
            enabled: true, mode: mode, colors: colors, includesQuotationMarks: true
        )
        let attributed = NSMutableAttributedString(
            string: text, attributes: [.foregroundColor: UIColor.black]
        )
        ReaderDialogueHighlightRenderer.apply(to: attributed, settings: settings)
        let palette = colors.map(ReaderAppearanceColor.uiColor)
        let source = text as NSString
        var result = ""
        var location = 0
        while location < source.length {
            let range = source.rangeOfComposedCharacterSequence(at: location)
            let color = attributed.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? UIColor
            if let color, let index = palette.firstIndex(where: { $0.isEqual(color) }) {
                result.append(["R", "G", "B"][index])
            } else if let color, color.isEqual(UIColor.black) {
                result.append(".")
            } else {
                result.append("+")
            }
            location += range.length
        }
        return result
    }

    func testSolidNestedQuotesAllUseOuterColorAndPaintBothQuoteLevels() {
        XCTAssertEqual(colorCodes("甲“乙‘丙’丁”戊", mode: .solid), ".RRRRRRR.")
        XCTAssertEqual(colorCodes("甲\"乙'丙'丁\"戊", mode: .solid), ".RRRRRRR.")
    }

    func testAlternatingNestedQuoteUsesNextColorAndRestoresOuterColor() {
        XCTAssertEqual(colorCodes("甲“乙‘丙’丁”戊“己”", mode: .alternating), ".RRGGGRR.GGG")
        XCTAssertEqual(colorCodes("甲\"乙'丙'丁\"戊\"己\"", mode: .alternating), ".RRGGGRR.GGG")
    }

    func testMixedNestedQuotesPaintQuoteMarksAndSwitchInnerColor() {
        XCTAssertEqual(colorCodes("甲“乙‘丙’丁”戊", mode: .mixed), ".RGGBRBR.")
        XCTAssertEqual(colorCodes("甲\"乙'丙'丁\"戊", mode: .mixed), ".RGGBRBR.")
    }

    func testGradientNestedQuotesPaintQuoteMarksAndShiftInnerPalette() {
        XCTAssertEqual(colorCodes("甲“乙‘丙’丁”戊", mode: .gradient), ".R+GBR+B.")
        XCTAssertEqual(colorCodes("甲\"乙'丙'丁\"戊", mode: .gradient), ".R+GBR+B.")
    }

    func testLenticularBracketsFollowAllColorModesAndPaintTheirMarks() {
        XCTAssertEqual(colorCodes("A【B【C】D】E", mode: .solid), ".RRRRRRR.")
        XCTAssertEqual(colorCodes("A【B【C】D】E【F】", mode: .alternating), ".RRGGGRR.GGG")
        XCTAssertEqual(colorCodes("A【B【C】D】E", mode: .mixed), ".RGGBRBR.")
        XCTAssertEqual(colorCodes("A【B【C】D】E", mode: .gradient), ".R+GBR+B.")
    }
}
