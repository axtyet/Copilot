import CoreGraphics
import UIKit
import XCTest
@testable import mtsk

final class ReaderLivePreviewContextFactoryTests: XCTestCase {
    private let viewport = CGSize(width: 393, height: 852)
    private let safeArea = UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
    private var theme: ReaderThemeOption { ReaderThemeOption.option(forStorageIndex: 0) }

    func testLiveContextKeepsRealChapterContentAndClampsProgress() {
        let highlight = ReaderDialogueHighlightSettings(enabled: true, colorHex: "B63730")
        let context = ReaderLivePreviewContextFactory.liveOrSample(
            chapterTitle: "第七章 山雨欲来",
            contentTitle: "山雨欲来",
            bodyText: "暮色沿着青石长街缓缓漫开。",
            mediaHTML: "<p>插图</p>",
            textOffset: 42,
            viewportSize: viewport,
            safeAreaInsets: safeArea,
            theme: theme,
            dialogueHighlight: highlight,
            allowsDoubleColumn: true,
            turnPageType: 3,
            currentPageNumber: 4,
            totalPageCount: 12,
            bookProgress: 1.6
        )

        XCTAssertFalse(context.isSampleContent)
        XCTAssertEqual(context.chapterTitle, "第七章 山雨欲来")
        XCTAssertEqual(context.contentTitle, "山雨欲来")
        XCTAssertEqual(context.bodyText, "暮色沿着青石长街缓缓漫开。")
        XCTAssertEqual(context.mediaHTML, "<p>插图</p>")
        XCTAssertEqual(context.textOffset, 42)
        XCTAssertEqual(context.referenceViewportSize, viewport)
        XCTAssertEqual(context.referenceSafeAreaInsets, safeArea)
        XCTAssertEqual(context.theme.id, theme.id)
        XCTAssertEqual(context.dialogueHighlight, highlight)
        XCTAssertTrue(context.allowsDoubleColumn)
        XCTAssertEqual(context.turnPageType, 3)
        XCTAssertEqual(context.currentPageNumber, 4)
        XCTAssertEqual(context.totalPageCount, 12)
        XCTAssertEqual(context.bookProgress, 1, accuracy: 0.0001)
    }

    func testLiveContextFallsBackToSampleWhenBodyIsMissingOrBlank() {
        let highlight = ReaderDialogueHighlightSettings(enabled: true, colorHex: "167D78")
        let bodies: [String?] = [nil, "", "  \n\t "]
        for body in bodies {
            let context = ReaderLivePreviewContextFactory.liveOrSample(
                chapterTitle: "当前章节",
                contentTitle: "当前标题",
                bodyText: body,
                mediaHTML: "<p>不应出现在示例中</p>",
                textOffset: 120,
                viewportSize: viewport,
                safeAreaInsets: safeArea,
                theme: theme,
                dialogueHighlight: highlight,
                allowsDoubleColumn: true,
                turnPageType: 2,
                currentPageNumber: 5,
                totalPageCount: 20,
                bookProgress: 0.5
            )

            XCTAssertTrue(context.isSampleContent)
            XCTAssertNotEqual(context.chapterTitle, "当前章节")
            XCTAssertNil(context.mediaHTML)
            XCTAssertEqual(context.dialogueHighlight, highlight)
            XCTAssertTrue(context.allowsDoubleColumn)
            XCTAssertEqual(context.turnPageType, 2)
            XCTAssertEqual(context.referenceViewportSize, viewport)
            XCTAssertEqual(context.referenceSafeAreaInsets, safeArea)
        }
    }

    func testLiveContextClampsNegativeOffsetPageNumbersAndProgress() {
        let context = ReaderLivePreviewContextFactory.liveOrSample(
            chapterTitle: "第一章",
            contentTitle: nil,
            bodyText: "正文",
            mediaHTML: nil,
            textOffset: -5,
            viewportSize: viewport,
            safeAreaInsets: safeArea,
            theme: theme,
            dialogueHighlight: .init(),
            allowsDoubleColumn: false,
            turnPageType: 0,
            currentPageNumber: 0,
            totalPageCount: 0,
            bookProgress: -0.3
        )

        XCTAssertFalse(context.isSampleContent)
        XCTAssertNil(context.contentTitle)
        XCTAssertEqual(context.textOffset, 0)
        XCTAssertEqual(context.currentPageNumber, 1)
        XCTAssertEqual(context.totalPageCount, 1)
        XCTAssertEqual(context.bookProgress, 0)
    }

    func testSampleFactoryKeepsDialogueHighlightAndDisplayOptions() {
        let highlight = ReaderDialogueHighlightSettings(enabled: true, colorHex: "8059A9")
        let context = ReaderLivePreviewContextFactory.sample(
            viewportSize: viewport,
            safeAreaInsets: safeArea,
            theme: theme,
            dialogueHighlight: highlight,
            allowsDoubleColumn: true,
            turnPageType: 3
        )

        XCTAssertTrue(context.isSampleContent)
        XCTAssertEqual(context.dialogueHighlight, highlight)
        XCTAssertTrue(context.allowsDoubleColumn)
        XCTAssertEqual(context.turnPageType, 3)
        XCTAssertEqual(context.referenceViewportSize, viewport)
        XCTAssertEqual(context.referenceSafeAreaInsets, safeArea)
        XCTAssertEqual(context.theme.id, theme.id)
    }
}
