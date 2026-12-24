import Foundation
import SwiftUI
import Testing
import UIKit
@testable import mtsk

@Suite("Reader long-press word selection")
struct ReaderSelectionGrabTests {
    private func substring(_ range: NSRange, _ text: String) -> String {
        (text as NSString).substring(with: range)
    }

    @Test func wordRangeSelectsMoreThanOneCharacterInChinese() {
        let text = "他缓缓抬起头来，望向远处的山峦。" as NSString
        let range = ReaderSelectionGrab.wordRange(at: 1, in: text)
        #expect(range.location <= 1)
        #expect(NSMaxRange(range) > 1, "选中应覆盖到按下的字之后，而不是只选一个字")
        #expect(NSMaxRange(range) <= text.length)
    }

    @Test func wordRangeOnWhitespaceSnapsToNeighbouringWord() {
        let text = "第五章\n\n  山雨欲来风满楼" as NSString
        let newlineIndex = text.range(of: "\n").location
        let range = ReaderSelectionGrab.wordRange(at: newlineIndex, in: text)
        #expect(range.length > 0)
        #expect(!substring(range, text as String).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @Test func wordRangeClampsOutOfBoundsIndices() {
        let text = "正文内容" as NSString
        #expect(ReaderSelectionGrab.wordRange(at: -5, in: text).length > 0)
        #expect(ReaderSelectionGrab.wordRange(at: 999, in: text).length > 0)
        #expect(ReaderSelectionGrab.wordRange(at: 0, in: "" as NSString).length == 0)
    }

    @Test func dragRightKeepsAnchorStartAndExtends() {
        let text = "他缓缓抬起头来，望向远处。" as NSString
        let anchor = ReaderSelectionGrab.wordRange(at: 1, in: text)
        let unchanged = ReaderSelectionGrab.dragRange(wordRange: anchor, hitIndex: 1, text: text)
        #expect(unchanged == anchor, "手指还在锚点词内时选区不跳变")

        let extended = ReaderSelectionGrab.dragRange(wordRange: anchor, hitIndex: 9, text: text)
        #expect(extended.location == anchor.location, "向右拖动时起点固定在锚点词起点")
        #expect(NSMaxRange(extended) > NSMaxRange(anchor))
        #expect(NSMaxRange(extended) <= text.length)
    }

    @Test func dragLeftKeepsAnchorEndAndMovesStart() {
        let text = "他缓缓抬起头来，望向远处。" as NSString
        let anchor = ReaderSelectionGrab.wordRange(at: 5, in: text)
        let extended = ReaderSelectionGrab.dragRange(wordRange: anchor, hitIndex: 0, text: text)
        #expect(extended.location < anchor.location)
        #expect(NSMaxRange(extended) >= NSMaxRange(anchor) - 1)
    }

    @Test func dragRangeIgnoresNilHitAndClampsToTextBounds() {
        let text = "短短一句。" as NSString
        let anchor = NSRange(location: 0, length: 2)
        #expect(ReaderSelectionGrab.dragRange(wordRange: anchor, hitIndex: nil, text: text) == anchor)

        let clamped = ReaderSelectionGrab.clamp(NSRange(location: 3, length: 999), in: text)
        #expect(clamped.location == 3)
        #expect(NSMaxRange(clamped) == text.length)

        #expect(ReaderSelectionGrab.clamp(NSRange(location: 0, length: 5), in: "" as NSString).length == 0)
    }

    @Test func dragRangeBoundariesStayInsideTextAndOffWhitespace() {
        let text = "张青衫缓缓抬起头，笑道：“原来如此。”" as NSString
        let anchor = ReaderSelectionGrab.wordRange(at: 1, in: text)
        for hit in 0..<text.length {
            let range = ReaderSelectionGrab.dragRange(wordRange: anchor, hitIndex: hit, text: text)
            #expect(range.length > 0)
            #expect(range.location >= 0)
            #expect(NSMaxRange(range) <= text.length)
            let first = text.character(at: range.location)
            #expect(!CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(UInt32(first))!))
            #expect(!CharacterSet.punctuationCharacters.contains(UnicodeScalar(UInt32(first))!))
        }
    }

    @Test func contentCharacterClassifiesPunctuationAndWhitespace() {
        #expect(ReaderSelectionGrab.isContentCharacter(("中" as NSString).character(at: 0)))
        #expect(ReaderSelectionGrab.isContentCharacter(("a" as NSString).character(at: 0)))
        #expect(!ReaderSelectionGrab.isContentCharacter(("，" as NSString).character(at: 0)))
        #expect(!ReaderSelectionGrab.isContentCharacter((" " as NSString).character(at: 0)))
        #expect(!ReaderSelectionGrab.isContentCharacter(("\n" as NSString).character(at: 0)))
    }

    // MARK: - 代理对（扩展区汉字）

    /// `𠮷` 占两个 UTF-16 码元。两个代理码元都必须按完整字符判定为正文，
    /// 否则会跳过该字和左侧空格、吸附到左边的 `甲`。
    @Test func wordRangeCoversGraphemeAtBothSurrogateOffsets() {
        let text = "甲 𠮷 乙" as NSString
        // 甲=0，空格=1，𠮷=2..3，空格=4，乙=5
        let jiyi = text.range(of: "𠮷")
        #expect(jiyi.location == 2 && jiyi.length == 2, "测试前提：𠮷 位于偏移 2，占两个码元")

        for offset in [jiyi.location, jiyi.location + 1] {
            let glyph = ReaderSelectionGrab.glyphRange(at: offset, in: text)
            #expect(glyph == jiyi, "偏移 \(offset) 应归到 𠮷 的完整范围")
            #expect(ReaderSelectionGrab.isContentCharacter(glyph, in: text), "扩展区汉字应判定为正文")

            let range = ReaderSelectionGrab.wordRange(at: offset, in: text)
            #expect(NSLocationInRange(jiyi.location, range), "选区必须覆盖 𠮷")
            #expect(NSLocationInRange(jiyi.location + 1, range), "选区必须覆盖 𠮷 的第二个码元")
            #expect(range.location != 0, "不应吸附到左侧的 甲")
        }
    }

    /// 拖动时手指落在代理对中间，不能把选区掉回锚点词之外。
    @Test func dragRangeExtendsAcrossSupplementaryPlaneCharacter() {
        let text = "甲 𠮷 乙" as NSString
        let jiyi = text.range(of: "𠮷")
        let anchor = ReaderSelectionGrab.wordRange(at: 0, in: text)

        for offset in [jiyi.location, jiyi.location + 1] {
            let range = ReaderSelectionGrab.dragRange(wordRange: anchor, hitIndex: offset, text: text)
            #expect(NSLocationInRange(jiyi.location, range))
            #expect(NSLocationInRange(jiyi.location + 1, range))
            #expect(NSMaxRange(range) <= text.length)
        }
    }

    // MARK: - 手势状态机

    /// 拖动状态不能用「选区是否等于整段」推断：两词短段落拖到词尾时，选区恰好等于整段。
    /// 如果这时再拖回锚点附近，必须缩回锚点词，而不是卡在整段。
    @Test func draggingBackToAnchorAfterSelectingWholeParagraphShrinksToAnchorWord() {
        let text = "alpha beta" as NSString
        let anchorStart = ReaderSelectionGrab.wordRange(at: 0, in: text)
        let fullRange = NSRange(location: 0, length: text.length)
        var state = ReaderSelectionDragState(anchorWord: anchorStart)

        // 1. 长按后手指未动：仍在防抖窗口内，不产生选区。
        #expect(state.update(hitIndex: 0, translation: CGSize(width: 2, height: 1), text: text) == nil)

        // 2. 拖到词尾：越过阈值，选中整段。
        let toEnd = state.update(hitIndex: text.length - 1, translation: CGSize(width: 60, height: 0), text: text)
        #expect(toEnd == fullRange, "拖到词尾时应覆盖整段，这一步的选区恰好等于整段")

        // 3. 快速拖回锚点附近（位移回到阈值内）：不应被防抖拦下，选区必须缩回锚点词。
        let backToAnchor = state.update(hitIndex: 0, translation: CGSize(width: 2, height: 1), text: text)
        #expect(backToAnchor == anchorStart, "拖回锚点附近后选区应缩回锚点词，而不是卡在整段")
    }

    @Test func dragStateLatchesOnceThresholdIsCrossed() {
        let text = "他缓缓抬起头来。" as NSString
        let anchor = ReaderSelectionGrab.wordRange(at: 1, in: text)
        var state = ReaderSelectionDragState(anchorWord: anchor)

        #expect(!state.hasStartedDragging)
        #expect(state.update(hitIndex: 1, translation: .zero, text: text) == nil)
        #expect(!state.hasStartedDragging)

        _ = state.update(hitIndex: 1, translation: CGSize(width: 8, height: 0), text: text)
        #expect(state.hasStartedDragging, "越过阈值后应锁存")

        // 锁存后即使位移归零，也继续返回选区而不是回到防抖分支。
        #expect(state.update(hitIndex: 1, translation: .zero, text: text) == anchor)
    }

    @Test func dragStateIgnoresHitFailureBeforeThreshold() {
        let text = "短短一句。" as NSString
        let anchor = ReaderSelectionGrab.wordRange(at: 0, in: text)
        var state = ReaderSelectionDragState(anchorWord: anchor)
        #expect(state.update(hitIndex: nil, translation: CGSize(width: 1, height: 1), text: text) == nil)
        #expect(!state.hasStartedDragging, "未越过阈值前不应锁存")
    }
}
