//
//  LocalBookmarkNavigationTests.swift
//  mtskTests
//
//  Regression tests for Item #3: local bookmark textOffset persistence,
//  distinguishing nil (no textOffset) vs 0 (chapter start), legacy page-only
//  bookmark restoration, same-chapter & cross-chapter jumps (cached & uncached),
//  TXT & reflow EPUB >= 6 pages, scroll mode, and font-size-change stability.
//

import Foundation
import UIKit
import WebKit
import XCTest
@testable import mtsk

private final class LocalBookmarkSpyHostDelegate: MTSKReaderEngineHostDelegate {
    struct PageEvent: Equatable {
        let chapterIndex: Int
        let pageIndex: Int
        let totalPages: Int
        let pageText: String
    }

    var pageEvents: [PageEvent] = []
    var completedTotalPages: [Int] = []

    func readerHost(
        _ host: MTSKReaderEngineHostViewController,
        didChangePage pageIndex: Int,
        inChapter chapterIndex: Int,
        chapterID: String,
        chapterURL: String,
        chapterTitle: String,
        sourceID: String,
        totalPages: Int,
        pageText: String
    ) {
        pageEvents.append(PageEvent(
            chapterIndex: chapterIndex,
            pageIndex: pageIndex,
            totalPages: totalPages,
            pageText: pageText
        ))
    }

    func readerHost(_ host: MTSKReaderEngineHostViewController, didChangePage pageIndex: Int, inChapter chapterIndex: Int, totalPages: Int, pageText: String) {
        pageEvents.append(PageEvent(
            chapterIndex: chapterIndex,
            pageIndex: pageIndex,
            totalPages: totalPages,
            pageText: pageText
        ))
    }

    func readerHost(_ host: MTSKReaderEngineHostViewController, didCompletePaginationWithTotalPages totalPages: Int) {
        completedTotalPages.append(totalPages)
    }

    func readerHostRequestPreviousChapter(_ host: MTSKReaderEngineHostViewController) {}
    func readerHostRequestNextChapter(_ host: MTSKReaderEngineHostViewController) {}
    func readerHostDidBeginUserNavigation(_ host: MTSKReaderEngineHostViewController) {}
    func readerHostDidTapCenter(_ host: MTSKReaderEngineHostViewController) {}
    func readerHost(_ host: MTSKReaderEngineHostViewController, didSelectText text: String) {}
    func readerHost(_ host: MTSKReaderEngineHostViewController, configureRole selection: ReaderRoleSelection) {}
    func readerHost(_ host: MTSKReaderEngineHostViewController, didPerformSelectionAction context: ReaderSelectionActionContext) {}
    func readerHostDidRequestSwipeUpExit(_ host: MTSKReaderEngineHostViewController) {}
    func readerHost(_ host: MTSKReaderEngineHostViewController, didTriggerSwipeGesture direction: ReaderSwipeDirection, action: ReaderSwipeGestureAction) {}
}

private struct UnlockedLocalBookmarkBackupClient: PremiumStoreClient {
    func loadProducts(ids: [String]) async throws -> [PremiumProductInfo] { [] }

    func currentEntitlements() async -> [PremiumTransactionSnapshot] {
        [PremiumTransactionSnapshot(productID: PremiumProduct.proLifetime.rawValue)]
    }

    func purchase(productID: String) async throws -> PremiumPurchaseOutcome { .cancelled }

    func sync() async throws {}

    func transactionUpdates() -> AsyncStream<PremiumTransactionDelivery> {
        AsyncStream { $0.finish() }
    }
}

@MainActor
private final class OriginalEPUBReadinessNoOpMessageHandler: NSObject, WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {}
}

@MainActor
private final class OriginalEPUBReadinessLoadDelegate: NSObject, WKNavigationDelegate {
    var continuation: CheckedContinuation<Void, Error>?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

@MainActor
final class LocalBookmarkNavigationTests: XCTestCase {

    private func makeLongChapterText(prefix: String, paragraphs: Int = 72) -> String {
        (1...paragraphs).map { index in
            let tag = String(format: "%@-P%02d", prefix, index)
            return "\(tag)：夜色沉沉，青石巷口灯火微明，行客驻足细读旧卷，字里行间皆是山海风物与远行故事，翻过一页又见新章，微风吹动窗棂上的竹影与墨香。"
        }.joined(separator: "\n\n")
    }

    private func makeHost(
        turnPageType: Int = 0,
        fontSize: CGFloat = 20,
        delegate: LocalBookmarkSpyHostDelegate
    ) -> MTSKReaderEngineHostViewController {
        let host = MTSKReaderEngineHostViewController()
        host.delegate = delegate
        host.requiresAttachedWindow = false
        host.isViewportReady = true
        host.turnPageType = turnPageType
        host.fontSize = fontSize
        host.lineSpacing = 10
        host.paragraphSpacing = 14
        host.horizontalPadding = 20
        host.topMargin = 40
        host.bottomMargin = 40
        host.pageTurnAnimationEnabled = false
        host.loadViewIfNeeded()
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 760)
        host.view.layoutIfNeeded()
        drainMainRunLoop()
        return host
    }

    private func drainMainRunLoop() {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }

    private func makeTempDatabaseFilename(_ label: String) -> (filename: String, cleanup: () -> Void) {
        let filename = "local-bookmark-\(label)-\(UUID().uuidString).sqlite"
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("mtsk", isDirectory: true)
        return (filename, {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(filename + suffix))
            }
        })
    }

    // MARK: - 1. Bridge & Target Resolution (nil vs 0)

    func testNavigationTargetAndBridgeDistinguishNilOffsetFromChapterStartZero() {
        let legacyBookmark = BookmarkEntry(
            bookID: "local-book::txt-1",
            bookTitle: "本地小说",
            chapterURL: "chapters/0.txt",
            chapterTitle: "第一章",
            pageIndex: 3,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 100),
            anchor: .empty
        )
        let chapterStartBookmark = BookmarkEntry(
            bookID: "local-book::txt-1",
            bookTitle: "本地小说",
            chapterURL: "chapters/0.txt",
            chapterTitle: "第一章",
            pageIndex: 0,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 100),
            anchor: BookmarkContentAnchor(utf16Offset: 0, quote: "", prefix: "", suffix: "")
        )
        let offsetBookmark = BookmarkEntry(
            bookID: "local-book::txt-1",
            bookTitle: "本地小说",
            chapterURL: "chapters/0.txt",
            chapterTitle: "第一章",
            pageIndex: 3,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 100),
            anchor: BookmarkContentAnchor(utf16Offset: 1640, quote: "", prefix: "", suffix: "")
        )

        // Legacy bookmark (unresolved anchor): must NOT coerce to 0!
        let legacyTarget = LocalBookmarkNavigationTarget.resolve(
            bookmark: legacyBookmark,
            chapterIndex: 0,
            usesOriginalEPUB: false
        )
        XCTAssertEqual(legacyTarget, LocalBookmarkNavigationTarget(chapterIndex: 0, pageIndex: 3, initialTextOffset: nil))
        XCTAssertFalse(legacyTarget.restoresTextOffset)
        XCTAssertEqual(
            MTSKUIKitReaderBridgeView.sameChapterNavigationAction(
                contentChanged: false,
                jumpToLastPage: false,
                initialPage: legacyTarget.pageIndex,
                initialTextOffset: legacyTarget.initialTextOffset
            ),
            .seekPageIndex(3)
        )

        // Explicit chapter-start bookmark (textOffset == 0): must seek to offset 0!
        let startTarget = LocalBookmarkNavigationTarget.resolve(
            bookmark: chapterStartBookmark,
            chapterIndex: 0,
            usesOriginalEPUB: false
        )
        XCTAssertEqual(startTarget, LocalBookmarkNavigationTarget(chapterIndex: 0, pageIndex: 0, initialTextOffset: 0))
        XCTAssertTrue(startTarget.restoresTextOffset)
        XCTAssertEqual(
            MTSKUIKitReaderBridgeView.sameChapterNavigationAction(
                contentChanged: false,
                jumpToLastPage: false,
                initialPage: 3,
                initialTextOffset: startTarget.initialTextOffset
            ),
            .seekTextOffset(0)
        )

        // Offset-backed bookmark (textOffset == 1640): prefers textOffset over pageIndex.
        let offsetTarget = LocalBookmarkNavigationTarget.resolve(
            bookmark: offsetBookmark,
            chapterIndex: 0,
            usesOriginalEPUB: false
        )
        XCTAssertEqual(offsetTarget, LocalBookmarkNavigationTarget(chapterIndex: 0, pageIndex: 3, initialTextOffset: 1640))
        XCTAssertTrue(offsetTarget.restoresTextOffset)
        XCTAssertEqual(
            MTSKUIKitReaderBridgeView.sameChapterNavigationAction(
                contentChanged: false,
                jumpToLastPage: false,
                initialPage: offsetTarget.pageIndex,
                initialTextOffset: offsetTarget.initialTextOffset
            ),
            .seekTextOffset(1640)
        )

        // Original WebKit EPUB ignores native UTF-16 offset.
        let originalEPUBTarget = LocalBookmarkNavigationTarget.resolve(
            bookmark: offsetBookmark,
            chapterIndex: 0,
            usesOriginalEPUB: true
        )
        XCTAssertNil(originalEPUBTarget.initialTextOffset)

        // Cross-chapter & jumpToLastPage are handled by updateContent, not same-chapter seek.
        XCTAssertEqual(
            MTSKUIKitReaderBridgeView.sameChapterNavigationAction(
                contentChanged: true,
                jumpToLastPage: false,
                initialPage: 3,
                initialTextOffset: 1640
            ),
            .none
        )
        XCTAssertEqual(
            MTSKUIKitReaderBridgeView.sameChapterNavigationAction(
                contentChanged: false,
                jumpToLastPage: true,
                initialPage: 3,
                initialTextOffset: nil
            ),
            .none
        )
    }

    // MARK: - 2. Local TXT >= 6 Pages: Bookmark Page 4, Same-Chapter, Cross-Chapter, Restart

    func testLocalTXTBookmarkPage4SameChapterCrossChapterAndRestart() async throws {
        let (dbFilename, cleanup) = makeTempDatabaseFilename("txt-roundtrip")
        defer { cleanup() }

        let bookID = "local-book::txt-long"
        let ch0Text = makeLongChapterText(prefix: "TXT-CH0")
        let ch1Text = makeLongChapterText(prefix: "TXT-CH1")

        let delegate = LocalBookmarkSpyHostDelegate()
        let host = makeHost(turnPageType: 0, fontSize: 20, delegate: delegate)

        host.updateContent(
            text: ch0Text,
            contentRevision: "txt-ch0-r1",
            chapterTitle: "第一章 烟雨青石",
            chapterIndex: 0,
            chapterID: "\(bookID)::ch0.txt",
            chapterURL: "ch0.txt",
            sourceID: "local",
            initialPageIndex: 0,
            initialTextOffset: 0,
            totalChapterCount: 2
        )
        drainMainRunLoop()
        XCTAssertGreaterThanOrEqual(host.totalPagesCount, 6, "TXT test chapter must span at least 6 pages")

        // Flip to page 4 (0-based index 3) and record its stable UTF-16 offset.
        host.gotoPage(at: 3, animated: false)
        drainMainRunLoop()
        XCTAssertEqual(host.currentPageIndex, 3)
        let page4Range = try XCTUnwrap(host.currentVisibleSourceUTF16Range)
        XCTAssertGreaterThan(page4Range.location, 0)
        let page4Offset = page4Range.location

        // Save bookmark to SQLite and reload from a fresh Database instance (simulates app restart).
        let writerRepo = SQLiteBookmarkRepository(database: Database(filename: dbFilename))
        let entry = ReaderBookmarkController.makeEntry(
            bookID: bookID,
            bookTitle: "本地长篇TXT",
            chapterURL: "ch0.txt",
            chapterTitle: "第一章 烟雨青石",
            pageIndex: 3,
            anchor: BookmarkAnchorResolver.capture(in: ch0Text, utf16Offset: page4Offset)
        )
        try await writerRepo.save(entry)

        let readerRepo = SQLiteBookmarkRepository(database: Database(filename: dbFilename))
        let fetched = try await readerRepo.fetch(bookID: bookID)
        let loaded = try XCTUnwrap(fetched.first)
        XCTAssertEqual(loaded.pageIndex, 3)
        XCTAssertTrue(loaded.anchor.isResolved)
        XCTAssertEqual(loaded.anchor.utf16Offset, page4Offset)
        XCTAssertFalse(loaded.anchor.quote.isEmpty)

        let target = LocalBookmarkNavigationTarget.resolve(
            bookmark: loaded,
            chapterIndex: 0,
            chapterText: ch0Text,
            usesOriginalEPUB: false
        )
        XCTAssertEqual(target.initialTextOffset, page4Offset)

        // Same-chapter jump: navigate back to page 0, then jump to bookmark on page 4.
        host.seekToPageIndex(0)
        drainMainRunLoop()
        XCTAssertEqual(host.currentPageIndex, 0)

        host.seekToTextOffset(try XCTUnwrap(target.initialTextOffset))
        drainMainRunLoop()
        XCTAssertEqual(host.currentPageIndex, 3)
        XCTAssertEqual(host.currentVisibleSourceUTF16Range?.location, page4Offset)

        // Cross-chapter jump (hits cachedTargetPages because ch0's pages were cached when moving to ch1).
        host.updateContent(
            text: ch1Text,
            contentRevision: "txt-ch1-r1",
            chapterTitle: "第二章 归舟",
            chapterIndex: 1,
            chapterID: "\(bookID)::ch1.txt",
            chapterURL: "ch1.txt",
            sourceID: "local",
            initialPageIndex: 0,
            initialTextOffset: 0,
            totalChapterCount: 2
        )
        drainMainRunLoop()
        XCTAssertEqual(host.currentChapterIndex, 1)
        XCTAssertEqual(host.currentPageIndex, 0)

        host.updateContent(
            text: ch0Text,
            contentRevision: "txt-ch0-r1",
            chapterTitle: "第一章 烟雨青石",
            chapterIndex: 0,
            chapterID: "\(bookID)::ch0.txt",
            chapterURL: "ch0.txt",
            sourceID: "local",
            initialPageIndex: target.pageIndex,
            initialTextOffset: target.initialTextOffset,
            totalChapterCount: 2
        )
        drainMainRunLoop()
        XCTAssertEqual(host.currentChapterIndex, 0)
        XCTAssertEqual(host.currentPageIndex, 3)
        XCTAssertEqual(host.currentVisibleSourceUTF16Range?.location, page4Offset)

        // Restart simulation: brand-new host restores directly to saved bookmark offset.
        let restartedDelegate = LocalBookmarkSpyHostDelegate()
        let restartedHost = makeHost(turnPageType: 0, fontSize: 20, delegate: restartedDelegate)
        restartedHost.updateContent(
            text: ch0Text,
            contentRevision: "txt-ch0-r1",
            chapterTitle: "第一章 烟雨青石",
            chapterIndex: 0,
            chapterID: "\(bookID)::ch0.txt",
            chapterURL: "ch0.txt",
            sourceID: "local",
            initialPageIndex: target.pageIndex,
            initialTextOffset: target.initialTextOffset,
            totalChapterCount: 2
        )
        drainMainRunLoop()
        XCTAssertEqual(restartedHost.currentPageIndex, 3)
        XCTAssertEqual(restartedHost.currentVisibleSourceUTF16Range?.location, page4Offset)
    }

    // MARK: - 3. Reflow EPUB >= 6 Pages: Bookmark Page 4, Same-Chapter & Cross-Chapter

    func testReflowEPUBBookmarkPage4SameChapterAndCrossChapter() throws {
        let bookID = "local-book::epub-reflow"
        let ch0Text = makeLongChapterText(prefix: "EPUB-CH0")
        let ch1Text = makeLongChapterText(prefix: "EPUB-CH1")
        let ch0HTML = "<p>重排 EPUB 章节</p>"

        let delegate = LocalBookmarkSpyHostDelegate()
        let host = makeHost(turnPageType: 0, fontSize: 20, delegate: delegate)

        host.updateContent(
            text: ch0Text,
            contentRevision: "epub-ch0-r1",
            mediaHTML: ch0HTML,
            chapterTitle: "第一回 轻舟入画",
            chapterIndex: 0,
            chapterID: "\(bookID)::OEBPS/ch0.xhtml",
            chapterURL: "OEBPS/ch0.xhtml",
            sourceID: "local",
            initialPageIndex: 0,
            initialTextOffset: 0,
            totalChapterCount: 2
        )
        drainMainRunLoop()
        XCTAssertGreaterThanOrEqual(host.totalPagesCount, 6, "Reflow EPUB chapter must span at least 6 pages")

        host.gotoPage(at: 3, animated: false)
        drainMainRunLoop()
        let page4Offset = try XCTUnwrap(host.currentVisibleSourceUTF16Range).location
        XCTAssertGreaterThan(page4Offset, 0)

        let bookmark = ReaderBookmarkController.makeEntry(
            bookID: bookID,
            bookTitle: "重排EPUB示例",
            chapterURL: "OEBPS/ch0.xhtml",
            chapterTitle: "第一回 轻舟入画",
            pageIndex: 3,
            anchor: BookmarkAnchorResolver.capture(in: ch0Text, utf16Offset: page4Offset)
        )
        let target = LocalBookmarkNavigationTarget.resolve(
            bookmark: bookmark,
            chapterIndex: 0,
            chapterText: ch0Text,
            usesOriginalEPUB: false
        )
        XCTAssertEqual(target.initialTextOffset, page4Offset)

        // Same-chapter jump from page 0 back to page 4.
        host.seekToTextOffset(0)
        drainMainRunLoop()
        XCTAssertEqual(host.currentPageIndex, 0)

        host.seekToTextOffset(try XCTUnwrap(target.initialTextOffset))
        drainMainRunLoop()
        XCTAssertEqual(host.currentPageIndex, 3)
        XCTAssertEqual(host.currentVisibleSourceUTF16Range?.location, page4Offset)

        // Cross-chapter jump (uncached revision) back to page 4.
        host.updateContent(
            text: ch1Text,
            contentRevision: "epub-ch1-r1",
            chapterTitle: "第二回 远山钟声",
            chapterIndex: 1,
            chapterID: "\(bookID)::OEBPS/ch1.xhtml",
            chapterURL: "OEBPS/ch1.xhtml",
            sourceID: "local",
            initialPageIndex: 0,
            initialTextOffset: 0,
            totalChapterCount: 2
        )
        drainMainRunLoop()
        XCTAssertEqual(host.currentChapterIndex, 1)

        host.updateContent(
            text: ch0Text,
            contentRevision: "epub-ch0-r2",
            mediaHTML: ch0HTML,
            chapterTitle: "第一回 轻舟入画",
            chapterIndex: 0,
            chapterID: "\(bookID)::OEBPS/ch0.xhtml",
            chapterURL: "OEBPS/ch0.xhtml",
            sourceID: "local",
            initialPageIndex: target.pageIndex,
            initialTextOffset: target.initialTextOffset,
            totalChapterCount: 2
        )
        drainMainRunLoop()
        XCTAssertEqual(host.currentChapterIndex, 0)
        XCTAssertEqual(host.currentPageIndex, 3)
        XCTAssertEqual(host.currentVisibleSourceUTF16Range?.location, page4Offset)
    }

    // MARK: - 4. Legacy Page-Only Bookmark Without textOffset (Never Overwritten by 0)

    func testLegacyPageOnlyBookmarkRestoresPage4WithoutBeingOverwrittenByZero() throws {
        let bookID = "local-book::legacy-txt"
        let ch0Text = makeLongChapterText(prefix: "LEGACY-CH0")
        let ch1Text = makeLongChapterText(prefix: "LEGACY-CH1")

        let legacyBookmark = BookmarkEntry(
            bookID: bookID,
            bookTitle: "旧书签测试",
            chapterURL: "ch0.txt",
            chapterTitle: "第一章",
            pageIndex: 3,
            createdAt: Date(timeIntervalSince1970: 500),
            updatedAt: Date(timeIntervalSince1970: 500),
            anchor: .empty
        )
        let target = LocalBookmarkNavigationTarget.resolve(bookmark: legacyBookmark, chapterIndex: 0, usesOriginalEPUB: false)
        XCTAssertNil(target.initialTextOffset)
        XCTAssertEqual(target.pageIndex, 3)

        let delegate = LocalBookmarkSpyHostDelegate()
        let host = makeHost(turnPageType: 0, fontSize: 20, delegate: delegate)
        host.updateContent(
            text: ch0Text,
            contentRevision: "legacy-ch0-r1",
            chapterTitle: "第一章",
            chapterIndex: 0,
            chapterID: "\(bookID)::ch0.txt",
            chapterURL: "ch0.txt",
            sourceID: "local",
            initialPageIndex: 0,
            initialTextOffset: 0,
            totalChapterCount: 2
        )
        drainMainRunLoop()
        XCTAssertGreaterThanOrEqual(host.totalPagesCount, 6)

        // Same-chapter jump with initialTextOffset == nil must jump to page 3, NOT execute seekToTextOffset(0)!
        let action = MTSKUIKitReaderBridgeView.sameChapterNavigationAction(
            contentChanged: false,
            jumpToLastPage: false,
            initialPage: target.pageIndex,
            initialTextOffset: target.initialTextOffset
        )
        XCTAssertEqual(action, .seekPageIndex(3))
        host.seekToPageIndex(target.pageIndex)
        drainMainRunLoop()
        XCTAssertEqual(host.currentPageIndex, 3)
        XCTAssertGreaterThan(host.currentVisibleSourceUTF16Range?.location ?? 0, 0)

        // Cross-chapter jump (cachedTargetPages hit) with initialTextOffset == nil must restore page 3!
        host.updateContent(
            text: ch1Text,
            contentRevision: "legacy-ch1-r1",
            chapterTitle: "第二章",
            chapterIndex: 1,
            chapterID: "\(bookID)::ch1.txt",
            chapterURL: "ch1.txt",
            sourceID: "local",
            initialPageIndex: 0,
            initialTextOffset: 0,
            totalChapterCount: 2
        )
        drainMainRunLoop()
        XCTAssertEqual(host.currentChapterIndex, 1)

        host.updateContent(
            text: ch0Text,
            contentRevision: "legacy-ch0-r1",
            chapterTitle: "第一章",
            chapterIndex: 0,
            chapterID: "\(bookID)::ch0.txt",
            chapterURL: "ch0.txt",
            sourceID: "local",
            initialPageIndex: target.pageIndex,
            initialTextOffset: target.initialTextOffset,
            totalChapterCount: 2
        )
        drainMainRunLoop()
        XCTAssertEqual(host.currentChapterIndex, 0)
        XCTAssertEqual(host.currentPageIndex, 3)
        XCTAssertGreaterThan(host.currentVisibleSourceUTF16Range?.location ?? 0, 0)

        // Cross-chapter jump (uncached fresh pagination) with initialTextOffset == nil must also restore page 3!
        host.updateContent(
            text: ch1Text,
            contentRevision: "legacy-ch1-r2",
            chapterTitle: "第二章",
            chapterIndex: 1,
            chapterID: "\(bookID)::ch1.txt",
            chapterURL: "ch1.txt",
            sourceID: "local",
            initialPageIndex: 0,
            initialTextOffset: 0,
            totalChapterCount: 2
        )
        drainMainRunLoop()

        host.updateContent(
            text: ch0Text,
            contentRevision: "legacy-ch0-r2",
            chapterTitle: "第一章",
            chapterIndex: 0,
            chapterID: "\(bookID)::ch0.txt",
            chapterURL: "ch0.txt",
            sourceID: "local",
            initialPageIndex: target.pageIndex,
            initialTextOffset: target.initialTextOffset,
            totalChapterCount: 2
        )
        drainMainRunLoop()
        XCTAssertEqual(host.currentPageIndex, 3)

        // Out-of-bounds legacy pageIndex clamps cleanly to last page instead of bailing out.
        host.seekToPageIndex(999)
        drainMainRunLoop()
        XCTAssertEqual(host.currentPageIndex, host.totalPagesCount - 1)
    }

    // MARK: - 5. Scroll Mode: Same-Chapter & Cross-Chapter (Both textOffset and Legacy Page-Only)

    func testScrollModeRestoresBookmarkByTextOffsetAndLegacyPageIndex() throws {
        let bookID = "local-book::scroll-txt"
        let ch0Text = makeLongChapterText(prefix: "SCROLL-CH0")
        let ch1Text = makeLongChapterText(prefix: "SCROLL-CH1")

        // First capture a realistic UTF-16 offset on page 4 in paged layout.
        let pagedDelegate = LocalBookmarkSpyHostDelegate()
        let pagedHost = makeHost(turnPageType: 0, fontSize: 20, delegate: pagedDelegate)
        pagedHost.updateContent(
            text: ch0Text,
            contentRevision: "scroll-ch0-r1",
            chapterTitle: "第一章 连续滚动",
            chapterIndex: 0,
            chapterID: "\(bookID)::ch0.txt",
            chapterURL: "ch0.txt",
            sourceID: "local",
            initialPageIndex: 0,
            initialTextOffset: 0,
            totalChapterCount: 2
        )
        drainMainRunLoop()
        XCTAssertGreaterThanOrEqual(pagedHost.totalPagesCount, 6)
        pagedHost.gotoPage(at: 3, animated: false)
        drainMainRunLoop()
        let page4Offset = try XCTUnwrap(pagedHost.currentVisibleSourceUTF16Range).location
        XCTAssertGreaterThan(page4Offset, 0)

        // Now test scroll mode (turnPageType == 3).
        let scrollDelegate = LocalBookmarkSpyHostDelegate()
        let scrollHost = makeHost(turnPageType: 3, fontSize: 20, delegate: scrollDelegate)
        scrollHost.updateContent(
            text: ch0Text,
            contentRevision: "scroll-ch0-r1",
            chapterTitle: "第一章 连续滚动",
            chapterIndex: 0,
            chapterID: "\(bookID)::ch0.txt",
            chapterURL: "ch0.txt",
            sourceID: "local",
            initialPageIndex: 0,
            initialTextOffset: 0,
            totalChapterCount: 2
        )
        drainMainRunLoop()
        XCTAssertGreaterThanOrEqual(scrollHost.totalPagesCount, 6, "Scroll mode chapter must have >= 6 slices")
        let slice0Text = scrollDelegate.pageEvents.last?.pageText ?? ""

        // 5a. Same-chapter legacy page-only bookmark (initialTextOffset == nil) in scroll mode.
        let eventsBeforeLegacySeek = scrollDelegate.pageEvents.count
        scrollHost.seekToPageIndex(3)
        drainMainRunLoop()
        XCTAssertEqual(scrollHost.currentPageIndex, 3)
        XCTAssertGreaterThan(scrollDelegate.pageEvents.count, eventsBeforeLegacySeek)
        XCTAssertEqual(scrollDelegate.pageEvents.last?.pageIndex, 3)
        XCTAssertNotEqual(scrollDelegate.pageEvents.last?.pageText, slice0Text)

        // 5b. Same-chapter offset-backed bookmark in scroll mode.
        scrollHost.seekToTextOffset(0)
        drainMainRunLoop()
        XCTAssertEqual(scrollHost.currentPageIndex, 0)

        scrollHost.seekToTextOffset(page4Offset)
        drainMainRunLoop()
        XCTAssertGreaterThan(scrollHost.currentPageIndex, 0)
        XCTAssertNotEqual(scrollDelegate.pageEvents.last?.pageText, slice0Text)

        // 5c. Cross-chapter legacy page-only bookmark in scroll mode.
        scrollHost.updateContent(
            text: ch1Text,
            contentRevision: "scroll-ch1-r1",
            chapterTitle: "第二章",
            chapterIndex: 1,
            chapterID: "\(bookID)::ch1.txt",
            chapterURL: "ch1.txt",
            sourceID: "local",
            initialPageIndex: 0,
            initialTextOffset: 0,
            totalChapterCount: 2
        )
        drainMainRunLoop()
        XCTAssertEqual(scrollHost.currentChapterIndex, 1)

        scrollHost.updateContent(
            text: ch0Text,
            contentRevision: "scroll-ch0-r1",
            chapterTitle: "第一章 连续滚动",
            chapterIndex: 0,
            chapterID: "\(bookID)::ch0.txt",
            chapterURL: "ch0.txt",
            sourceID: "local",
            initialPageIndex: 3,
            initialTextOffset: nil,
            totalChapterCount: 2
        )
        drainMainRunLoop()
        XCTAssertEqual(scrollHost.currentChapterIndex, 0)
        XCTAssertEqual(scrollHost.currentPageIndex, 3)
        XCTAssertEqual(scrollDelegate.pageEvents.last?.pageIndex, 3)

        // 5d. Cross-chapter offset-backed bookmark in scroll mode.
        scrollHost.updateContent(
            text: ch1Text,
            contentRevision: "scroll-ch1-r1",
            chapterTitle: "第二章",
            chapterIndex: 1,
            chapterID: "\(bookID)::ch1.txt",
            chapterURL: "ch1.txt",
            sourceID: "local",
            initialPageIndex: 0,
            initialTextOffset: 0,
            totalChapterCount: 2
        )
        drainMainRunLoop()

        scrollHost.updateContent(
            text: ch0Text,
            contentRevision: "scroll-ch0-r1",
            chapterTitle: "第一章 连续滚动",
            chapterIndex: 0,
            chapterID: "\(bookID)::ch0.txt",
            chapterURL: "ch0.txt",
            sourceID: "local",
            initialPageIndex: 3,
            initialTextOffset: page4Offset,
            totalChapterCount: 2
        )
        drainMainRunLoop()
        XCTAssertEqual(scrollHost.currentChapterIndex, 0)
        XCTAssertGreaterThan(scrollHost.currentPageIndex, 0)
    }

    // MARK: - 6. Font-Size-Change Stability via textOffset

    func testBookmarkPositionSurvivesFontSizeChangeViaTextOffset() throws {
        let bookID = "local-book::font-stability"
        let ch0Text = makeLongChapterText(prefix: "FONT-CH0")
        let ch1Text = makeLongChapterText(prefix: "FONT-CH1")

        let delegate = LocalBookmarkSpyHostDelegate()
        let host = makeHost(turnPageType: 0, fontSize: 17, delegate: delegate)
        host.updateContent(
            text: ch0Text,
            contentRevision: "font-ch0-r1",
            chapterTitle: "第一章 字号变化",
            chapterIndex: 0,
            chapterID: "\(bookID)::ch0.txt",
            chapterURL: "ch0.txt",
            sourceID: "local",
            initialPageIndex: 0,
            initialTextOffset: 0,
            totalChapterCount: 2
        )
        drainMainRunLoop()
        let smallFontPages = host.totalPagesCount
        XCTAssertGreaterThanOrEqual(smallFontPages, 6)

        // Bookmark page 4 (index 3) at fontSize 17.
        host.gotoPage(at: 3, animated: false)
        drainMainRunLoop()
        let originalPage4Range = try XCTUnwrap(host.currentVisibleSourceUTF16Range)
        let savedOffset = originalPage4Range.location
        XCTAssertGreaterThan(savedOffset, 0)

        let bookmark = ReaderBookmarkController.makeEntry(
            bookID: bookID,
            bookTitle: "字号变化测试",
            chapterURL: "ch0.txt",
            chapterTitle: "第一章 字号变化",
            pageIndex: 3,
            anchor: BookmarkAnchorResolver.capture(in: ch0Text, utf16Offset: savedOffset)
        )

        // Switch to a much larger font size (28pt) so page 3 no longer holds savedOffset.
        host.updateTypography(
            fontSize: 28,
            lineSpacing: 10,
            fontName: "",
            headIndentCharacters: 2,
            horizontalPadding: 20,
            topMargin: 40,
            bottomMargin: 40,
            textColor: .label,
            backgroundColor: .systemBackground
        )
        drainMainRunLoop()
        XCTAssertGreaterThan(host.totalPagesCount, smallFontPages)

        // Jump back to page 0, then restore bookmark via textOffset (same chapter).
        host.seekToPageIndex(0)
        drainMainRunLoop()
        XCTAssertEqual(host.currentPageIndex, 0)

        let target = LocalBookmarkNavigationTarget.resolve(
            bookmark: bookmark,
            chapterIndex: 0,
            chapterText: ch0Text,
            usesOriginalEPUB: false
        )
        host.seekToTextOffset(try XCTUnwrap(target.initialTextOffset))
        drainMainRunLoop()

        let sameChapterRange = try XCTUnwrap(host.currentVisibleSourceUTF16Range)
        XCTAssertTrue(
            NSLocationInRange(savedOffset, sameChapterRange),
            "After enlarging font size, same-chapter bookmark jump must land on the page containing savedOffset (\(savedOffset)), got \(sameChapterRange)"
        )
        XCTAssertGreaterThan(
            host.currentPageIndex,
            3,
            "With enlarged font size, savedOffset should move beyond legacy pageIndex 3"
        )
        let expectedLargeFontPage = host.currentPageIndex

        // Cross-chapter jump at enlarged font size must also land on expectedLargeFontPage via textOffset.
        host.updateContent(
            text: ch1Text,
            contentRevision: "font-ch1-r1",
            chapterTitle: "第二章",
            chapterIndex: 1,
            chapterID: "\(bookID)::ch1.txt",
            chapterURL: "ch1.txt",
            sourceID: "local",
            initialPageIndex: 0,
            initialTextOffset: 0,
            totalChapterCount: 2
        )
        drainMainRunLoop()

        host.updateContent(
            text: ch0Text,
            contentRevision: "font-ch0-r1",
            chapterTitle: "第一章 字号变化",
            chapterIndex: 0,
            chapterID: "\(bookID)::ch0.txt",
            chapterURL: "ch0.txt",
            sourceID: "local",
            initialPageIndex: target.pageIndex,
            initialTextOffset: target.initialTextOffset,
            totalChapterCount: 2
        )
        drainMainRunLoop()
        XCTAssertEqual(host.currentPageIndex, expectedLargeFontPage)
        let crossChapterRange = try XCTUnwrap(host.currentVisibleSourceUTF16Range)
        XCTAssertTrue(NSLocationInRange(savedOffset, crossChapterRange))
    }

    // MARK: - 7. SQLite & Backup Codable Backward Compatibility

    func testBookmarkSQLiteAndBackupPreserveNilZeroAndPositiveTextOffset() async throws {
        let (dbFilename, cleanup) = makeTempDatabaseFilename("sqlite-compat")
        defer { cleanup() }

        let database = Database(filename: dbFilename)
        let repo = SQLiteBookmarkRepository(database: database)
        let bookID = "local-book::compat"
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        let legacyEntry = BookmarkEntry(
            bookID: bookID,
            bookTitle: "兼容书",
            chapterURL: "ch-legacy.txt",
            chapterTitle: "旧书签章",
            pageIndex: 3,
            createdAt: baseDate,
            updatedAt: baseDate,
            anchor: .empty
        )
        let zeroOffsetEntry = BookmarkEntry(
            bookID: bookID,
            bookTitle: "兼容书",
            chapterURL: "ch-zero.txt",
            chapterTitle: "章首书签章",
            pageIndex: 0,
            createdAt: baseDate.addingTimeInterval(10),
            updatedAt: baseDate.addingTimeInterval(10),
            anchor: BookmarkContentAnchor(utf16Offset: 0, quote: "", prefix: "", suffix: "")
        )
        let offsetEntry = BookmarkEntry(
            bookID: bookID,
            bookTitle: "兼容书",
            chapterURL: "ch-offset.txt",
            chapterTitle: "正文书签章",
            pageIndex: 4,
            createdAt: baseDate.addingTimeInterval(20),
            updatedAt: baseDate.addingTimeInterval(20),
            anchor: BookmarkContentAnchor(utf16Offset: 2468, quote: "正文样本", prefix: "前文", suffix: "后文")
        )

        try await repo.save(legacyEntry)
        try await repo.save(zeroOffsetEntry)
        try await repo.save(offsetEntry)

        let fetched = try await repo.fetch(bookID: bookID)
        let byURL = Dictionary(uniqueKeysWithValues: fetched.map { ($0.chapterURL, $0) })
        XCTAssertEqual(byURL["ch-legacy.txt"]?.pageIndex, 3)
        XCTAssertEqual(byURL["ch-legacy.txt"]?.anchor, .empty)
        XCTAssertEqual(byURL["ch-zero.txt"]?.pageIndex, 0)
        XCTAssertEqual(byURL["ch-zero.txt"]?.anchor.utf16Offset, 0)
        XCTAssertEqual(byURL["ch-offset.txt"]?.pageIndex, 4)
        XCTAssertEqual(byURL["ch-offset.txt"]?.anchor.utf16Offset, 2468)
        XCTAssertEqual(byURL["ch-offset.txt"]?.anchor.quote, "正文样本")

        // Legacy JSON backup without `anchor` decodes cleanly as unresolved `.empty`.
        let legacyJSON = """
        {
          "bookmarks": [
            {
              "bookID": "\(bookID)",
              "bookTitle": "兼容书",
              "chapterURL": "ch-legacy.txt",
              "chapterTitle": "旧书签章",
              "pageIndex": 3,
              "createdAt": 700000000,
              "updatedAt": 700000000
            }
          ]
        }
        """
        let decodedLegacy = try JSONDecoder().decode(BackupBookData.self, from: Data(legacyJSON.utf8))
        let validatedLegacy = try decodedLegacy.validated(bookIDs: [bookID])
        XCTAssertEqual(validatedLegacy.bookmarks.count, 1)
        XCTAssertEqual(validatedLegacy.bookmarks[0].pageIndex, 3)
        XCTAssertEqual(validatedLegacy.bookmarks[0].anchor, .empty)

        // New JSON backup round-trips `anchor`.
        let encoded = try JSONEncoder().encode(BackupBookData(bookmarks: [offsetEntry]))
        let decodedNew = try JSONDecoder().decode(BackupBookData.self, from: encoded)
        let validatedNew = try decodedNew.validated(bookIDs: [bookID])
        XCTAssertEqual(validatedNew.bookmarks.first?.anchor.utf16Offset, 2468)
        XCTAssertEqual(validatedNew.bookmarks.first?.anchor.quote, "正文样本")

        // Corrupt anchor offset below BookmarkContentAnchor.unresolved (-1) is rejected by BackupBookData.validated.
        let corrupt = BackupBookData(bookmarks: [
            BookmarkEntry(
                bookID: bookID,
                bookTitle: "兼容书",
                chapterURL: "ch-bad.txt",
                chapterTitle: "异常",
                pageIndex: 0,
                createdAt: baseDate,
                updatedAt: baseDate,
                anchor: BookmarkContentAnchor(utf16Offset: -2, quote: "", prefix: "", suffix: "")
            )
        ])
        XCTAssertThrowsError(try corrupt.validated(bookIDs: [bookID]))
    }

    // MARK: - 8. Online ReaderPageRestoreResolver Cross-Chapter Bookmark Behavior

    func testOnlineReaderPageRestoreResolverHandlesCrossChapterBookmarks() {
        // Cross-chapter legacy bookmark: target chapter receives pending page even after chapter reset (currentPage == 0).
        XCTAssertEqual(
            ReaderPageRestoreResolver.initialPage(
                chapterID: "ch-target",
                pendingAdjacentChapterID: "ch-target",
                pendingAdjacentPage: 4,
                currentPageLocationChapterID: nil,
                currentPage: 0,
                totalPages: 1,
                savedOffset: 0
            ),
            4
        )

        // While old chapter is still on screen before async chapter load finishes, pending target page must NOT hijack old chapter.
        XCTAssertEqual(
            ReaderPageRestoreResolver.initialPage(
                chapterID: "ch-old",
                pendingAdjacentChapterID: "ch-target",
                pendingAdjacentPage: 4,
                currentPageLocationChapterID: "ch-old",
                currentPage: 1,
                totalPages: 6,
                savedOffset: 0
            ),
            1
        )

        // Cross-chapter offset bookmark: target chapter receives pending textOffset (including 0); old chapter stays unaffected.
        XCTAssertEqual(
            ReaderPageRestoreResolver.initialTextOffset(
                chapterID: "ch-target",
                pendingAdjacentChapterID: "ch-target",
                pendingAdjacentTextOffset: 1520,
                currentPageLocationChapterID: nil,
                currentTextOffset: 0,
                savedTextOffset: 0
            ),
            1520
        )
        XCTAssertEqual(
            ReaderPageRestoreResolver.initialTextOffset(
                chapterID: "ch-target",
                pendingAdjacentChapterID: "ch-target",
                pendingAdjacentTextOffset: 0,
                currentPageLocationChapterID: nil,
                currentTextOffset: 0,
                savedTextOffset: 900
            ),
            0
        )
        XCTAssertEqual(
            ReaderPageRestoreResolver.initialTextOffset(
                chapterID: "ch-old",
                pendingAdjacentChapterID: "ch-target",
                pendingAdjacentTextOffset: 1520,
                currentPageLocationChapterID: "ch-old",
                currentTextOffset: 420,
                savedTextOffset: 0
            ),
            420
        )
    }

    func testICloudFullBackupRoundTripRestoresLocalTXTBookmarkWithTextOffsetAndNavigation() async throws {
        let (srcDBFilename, srcDBCleanup) = makeTempDatabaseFilename("icloud-backup-src")
        let (dstDBFilename, dstDBCleanup) = makeTempDatabaseFilename("icloud-backup-dst")
        defer {
            srcDBCleanup()
            dstDBCleanup()
        }

        let srcSuite = "local-bookmark-backup-src-\(UUID().uuidString)"
        let dstSuite = "local-bookmark-backup-dst-\(UUID().uuidString)"
        let srcDefaults = try XCTUnwrap(UserDefaults(suiteName: srcSuite))
        let dstDefaults = try XCTUnwrap(UserDefaults(suiteName: dstSuite))
        defer {
            srcDefaults.removePersistentDomain(forName: srcSuite)
            dstDefaults.removePersistentDomain(forName: dstSuite)
        }

        let localBook = LocalBook(
            id: "icloud-local-txt-1",
            title: "iCloud本地长篇",
            author: "Tester",
            format: .txt,
            chapters: [],
            navigation: [],
            coverPath: nil,
            importedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let missingBook = LocalBook(
            id: "icloud-missing-epub-2",
            title: "未安装本地书",
            author: "Tester",
            format: .epub,
            chapters: [],
            navigation: [],
            coverPath: nil,
            importedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let localBookID = LocalBookReadAloudSource.bookID(for: localBook)
        let missingBookID = LocalBookReadAloudSource.bookID(for: missingBook)

        let ch0Text = makeLongChapterText(prefix: "ICLOUD-BK")
        let sourceDelegate = LocalBookmarkSpyHostDelegate()
        let sourceHost = makeHost(turnPageType: 0, fontSize: 20, delegate: sourceDelegate)
        sourceHost.updateContent(
            text: ch0Text,
            contentRevision: "icloud-txt-ch0-r1",
            chapterTitle: "第一章 云端书签",
            chapterIndex: 0,
            chapterID: "\(localBookID)::ch0.txt",
            chapterURL: "ch0.txt",
            sourceID: "local",
            initialPageIndex: 0,
            initialTextOffset: 0,
            totalChapterCount: 1
        )
        drainMainRunLoop()
        XCTAssertGreaterThanOrEqual(sourceHost.totalPagesCount, 6)

        sourceHost.gotoPage(at: 3, animated: false)
        drainMainRunLoop()
        XCTAssertEqual(sourceHost.currentPageIndex, 3)
        let page4Offset = try XCTUnwrap(sourceHost.currentVisibleSourceUTF16Range).location
        XCTAssertGreaterThan(page4Offset, 0)

        let srcContainer = DependencyContainer(databaseFilename: srcDBFilename)
        let localBookmark = ReaderBookmarkController.makeEntry(
            bookID: localBookID,
            bookTitle: localBook.title,
            chapterURL: "ch0.txt",
            chapterTitle: "第一章 云端书签",
            pageIndex: 3,
            anchor: BookmarkAnchorResolver.capture(in: ch0Text, utf16Offset: page4Offset)
        )
        let missingBookmark = ReaderBookmarkController.makeEntry(
            bookID: missingBookID,
            bookTitle: missingBook.title,
            chapterURL: "ch1.xhtml",
            chapterTitle: "缺失章节",
            pageIndex: 2,
            anchor: BookmarkContentAnchor(utf16Offset: 900, quote: "缺失段落", prefix: "", suffix: "")
        )
        try await srcContainer.bookmarkRepository.save(localBookmark)
        try await srcContainer.bookmarkRepository.save(missingBookmark)

        let entitlementStore = EntitlementStore(
            client: UnlockedLocalBookmarkBackupClient(),
            buildPolicy: .storeKit
        )
        await entitlementStore.refreshEntitlements()
        let srcPremiumGate = PremiumGate(entitlements: entitlementStore, defaults: srcDefaults)

        let srcViewModel = MeViewModel(
            sourceRepository: srcContainer.sourceRepository,
            cacheRepository: srcContainer.cacheRepository,
            progressRepository: srcContainer.progressRepository,
            coverStore: srcContainer.coverStore,
            fetchSearchHistoryUseCase: FetchSearchHistoryUseCase(defaults: srcDefaults),
            saveSearchHistoryUseCase: SaveSearchHistoryUseCase(defaults: srcDefaults),
            fetchBookDetailUseCase: srcContainer.fetchBookDetailUseCase,
            fetchChapterListUseCase: srcContainer.fetchChapterListUseCase,
            fetchChapterContentUseCase: srcContainer.fetchChapterContentUseCase,
            userDefaults: srcDefaults,
            bookDataStore: srcContainer.backupBookDataStore,
            premiumGate: srcPremiumGate
        )

        let artifact = try await srcViewModel.exportBackupData(
            localBooks: [localBook, missingBook],
            forICloud: true
        )
        XCTAssertFalse(artifact.isEmptyForAutomaticICloudBackup)

        let inspected = try MeViewModel.inspectBackup(from: artifact.data)
        XCTAssertEqual(inspected.summary.localBookBookmarkCount, 2)
        XCTAssertEqual(inspected.package.localBookBookmarks?.count, 2)

        // Restore via iCloud path into an empty database where only `localBook` is installed.
        let dstContainer = DependencyContainer(databaseFilename: dstDBFilename)
        let dstViewModel = MeViewModel(
            sourceRepository: dstContainer.sourceRepository,
            cacheRepository: dstContainer.cacheRepository,
            progressRepository: dstContainer.progressRepository,
            coverStore: dstContainer.coverStore,
            fetchSearchHistoryUseCase: FetchSearchHistoryUseCase(defaults: dstDefaults),
            saveSearchHistoryUseCase: SaveSearchHistoryUseCase(defaults: dstDefaults),
            fetchBookDetailUseCase: dstContainer.fetchBookDetailUseCase,
            fetchChapterListUseCase: dstContainer.fetchChapterListUseCase,
            fetchChapterContentUseCase: dstContainer.fetchChapterContentUseCase,
            userDefaults: dstDefaults,
            bookDataStore: dstContainer.backupBookDataStore
        )

        try await dstViewModel.restoreICloudBackup(from: artifact.data, localBooks: [localBook])

        let restoredBookmarks = try await dstContainer.bookmarkRepository.fetch(bookID: localBookID)
        XCTAssertEqual(restoredBookmarks.count, 1)
        let restored = try XCTUnwrap(restoredBookmarks.first)
        XCTAssertEqual(restored.chapterURL, "ch0.txt")
        XCTAssertEqual(restored.pageIndex, 3)
        XCTAssertEqual(restored.anchor.utf16Offset, page4Offset)
        XCTAssertFalse(restored.anchor.quote.isEmpty)

        let skippedMissing = try await dstContainer.bookmarkRepository.fetch(bookID: missingBookID)
        XCTAssertTrue(skippedMissing.isEmpty)

        // Jump using the restored bookmark and verify we land back on page 4 containing `page4Offset`.
        let target = LocalBookmarkNavigationTarget.resolve(
            bookmark: restored,
            chapterIndex: 0,
            chapterText: ch0Text,
            usesOriginalEPUB: false
        )
        XCTAssertEqual(target, LocalBookmarkNavigationTarget(chapterIndex: 0, pageIndex: 3, initialTextOffset: page4Offset))

        let targetDelegate = LocalBookmarkSpyHostDelegate()
        let targetHost = makeHost(turnPageType: 0, fontSize: 20, delegate: targetDelegate)
        targetHost.updateContent(
            text: ch0Text,
            contentRevision: "icloud-txt-ch0-r2",
            chapterTitle: "第一章 云端书签",
            chapterIndex: 0,
            chapterID: "\(localBookID)::ch0.txt",
            chapterURL: "ch0.txt",
            sourceID: "local",
            initialPageIndex: target.pageIndex,
            initialTextOffset: target.initialTextOffset,
            totalChapterCount: 1
        )
        drainMainRunLoop()

        XCTAssertEqual(targetHost.currentPageIndex, 3)
        let restoredVisibleRange = try XCTUnwrap(targetHost.currentVisibleSourceUTF16Range)
        XCTAssertTrue(NSLocationInRange(page4Offset, restoredVisibleRange))
    }

    func testEPUBReadinessPolicyDistinguishesTextMixedAndImageOnlyChaptersAndRejectsTimeouts() {
        let docURL = URL(fileURLWithPath: "/tmp/page1.xhtml")

        let textReady = LocalEPUBReadySignal(
            navigationRevision: 1,
            documentURL: docURL,
            fragment: nil,
            contentKind: .textOnly,
            hasVisibleImage: false,
            targetImagesReady: true,
            timedOut: false
        )
        XCTAssertEqual(LocalEPUBReadinessPolicy.evaluate(textReady), .ready)

        let imageReady = LocalEPUBReadySignal(
            navigationRevision: 1,
            documentURL: docURL,
            fragment: nil,
            contentKind: .imageOnly,
            hasVisibleImage: true,
            targetImagesReady: true,
            timedOut: false
        )
        XCTAssertEqual(LocalEPUBReadinessPolicy.evaluate(imageReady), .ready)

        let imageBroken = LocalEPUBReadySignal(
            navigationRevision: 1,
            documentURL: docURL,
            fragment: nil,
            contentKind: .imageOnly,
            hasVisibleImage: false,
            targetImagesReady: false,
            timedOut: false,
            failedImageCount: 1,
            failureReason: "图片加载失败或已损坏，请重试或返回目录"
        )
        XCTAssertEqual(LocalEPUBReadinessPolicy.evaluate(imageBroken), .failed("图片加载失败或已损坏，请重试或返回目录"))

        let mixedPending = LocalEPUBReadySignal(
            navigationRevision: 1,
            documentURL: docURL,
            fragment: nil,
            contentKind: .mixed,
            hasVisibleImage: false,
            targetImagesReady: false,
            timedOut: false
        )
        if case .failed = LocalEPUBReadinessPolicy.evaluate(mixedPending) {
            // Expected
        } else {
            XCTFail("Expected mixed chapter with unsettled images to fail readiness check")
        }

        // 对照 1：首屏无可读文字且目标图全部失败，即便误标为 mixed/targetImagesReady 也必须进入失败重试态。
        let blankViewportBrokenImage = LocalEPUBReadySignal(
            navigationRevision: 1,
            documentURL: docURL,
            fragment: nil,
            contentKind: .mixed,
            hasVisibleImage: false,
            targetImagesReady: true,
            timedOut: false,
            failedImageCount: 1,
            failureReason: "图片加载失败或已损坏，请重试或返回目录",
            hasViewportText: false
        )
        XCTAssertEqual(
            LocalEPUBReadinessPolicy.evaluate(blankViewportBrokenImage),
            .failed("图片加载失败或已损坏，请重试或返回目录")
        )

        // 对照 2：首屏正文可读时，允许损坏的装饰/配图降级放行。
        let readableViewportBrokenImage = LocalEPUBReadySignal(
            navigationRevision: 1,
            documentURL: docURL,
            fragment: nil,
            contentKind: .mixed,
            hasVisibleImage: false,
            targetImagesReady: true,
            timedOut: false,
            failedImageCount: 1,
            hasViewportText: true
        )
        XCTAssertEqual(LocalEPUBReadinessPolicy.evaluate(readableViewportBrokenImage), .ready)

        let timedOutText = LocalEPUBReadySignal(
            navigationRevision: 1,
            documentURL: docURL,
            fragment: nil,
            contentKind: .textOnly,
            hasVisibleImage: false,
            targetImagesReady: true,
            timedOut: true,
            failureReason: "页面图片加载超时，请重试或返回目录"
        )
        XCTAssertEqual(LocalEPUBReadinessPolicy.evaluate(timedOutText), .failed("页面图片加载超时，请重试或返回目录"))
    }

    func testLocalCatalogJumpDecisionSeparatesCatalogDismissalFromRetryWaitingSession() {
        XCTAssertTrue(LocalCatalogJumpDecision.shouldEstablishWaitingSession(shouldDismissCatalog: true, isExplicitRetry: false))
        XCTAssertTrue(LocalCatalogJumpDecision.shouldEstablishWaitingSession(shouldDismissCatalog: false, isExplicitRetry: true))
        XCTAssertFalse(LocalCatalogJumpDecision.shouldEstablishWaitingSession(shouldDismissCatalog: false, isExplicitRetry: false))
    }

    func testLocalCatalogJumpDecisionRejectsStaleReflowPageSelections() {
        // 无进行中跳转时始终接受。
        XCTAssertTrue(LocalCatalogJumpDecision.shouldAcceptReflowPageSelection(
            expectedChapterIndex: nil,
            usesOriginalEPUB: false,
            selectionChapterIndex: 10
        ))
        // 进行中重排跳转只接受目标章索引。
        XCTAssertTrue(LocalCatalogJumpDecision.shouldAcceptReflowPageSelection(
            expectedChapterIndex: 500,
            usesOriginalEPUB: false,
            selectionChapterIndex: 500
        ))
        XCTAssertFalse(LocalCatalogJumpDecision.shouldAcceptReflowPageSelection(
            expectedChapterIndex: 500,
            usesOriginalEPUB: false,
            selectionChapterIndex: 10
        ))
        // 原版 EPUB 跳转不走重排拦截。
        XCTAssertTrue(LocalCatalogJumpDecision.shouldAcceptReflowPageSelection(
            expectedChapterIndex: 500,
            usesOriginalEPUB: true,
            selectionChapterIndex: 10
        ))
    }

    func testOriginalEPUBViewportReadinessFailsWhenFirstScreenHasFullViewportBrokenImageAndBodyTextBelow() async throws {
        let html = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head><meta charset="utf-8"/><title>Broken Cover</title></head>
        <body style="margin:0;padding:0;">
          <img src="missing-cover.png" alt="封面" style="display:block;width:100vw;height:120vh;"/>
          <p style="font-size:18px;line-height:1.8;padding:16px;">下方超过一屏才出现的正文段落，不应让空白首屏被判为已就绪。</p>
        </body>
        </html>
        """
        let signal = try await evaluateOriginalEPUBReadiness(xhtml: html, fileName: "broken-cover.xhtml")
        XCTAssertFalse(signal.hasViewportText)
        XCTAssertEqual(signal.contentKind, .imageOnly)
        XCTAssertFalse(signal.hasVisibleImage)
        XCTAssertEqual(signal.failedImageCount, 1)
        XCTAssertFalse(signal.targetImagesReady)
        XCTAssertEqual(
            LocalEPUBReadinessPolicy.evaluate(signal),
            .failed("图片加载失败或已损坏，请重试或返回目录")
        )
    }

    func testOriginalEPUBViewportReadinessDegradesBrokenDecorativeImageWhenFirstScreenTextIsReadable() async throws {
        let html = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head><meta charset="utf-8"/><title>Readable Mixed</title></head>
        <body style="margin:0;padding:16px;">
          <p style="font-size:18px;line-height:1.8;">首屏直接可见的正文内容，即使插图损坏也应允许降级继续阅读。</p>
          <img src="missing-deco.png" alt="装饰图" style="display:block;width:120px;height:80px;"/>
        </body>
        </html>
        """
        let signal = try await evaluateOriginalEPUBReadiness(xhtml: html, fileName: "readable-mixed.xhtml")
        XCTAssertTrue(signal.hasViewportText)
        XCTAssertEqual(signal.contentKind, .mixed)
        XCTAssertFalse(signal.hasVisibleImage)
        XCTAssertEqual(signal.failedImageCount, 1)
        XCTAssertTrue(signal.targetImagesReady)
        XCTAssertEqual(LocalEPUBReadinessPolicy.evaluate(signal), .ready)
    }

    private func evaluateOriginalEPUBReadiness(xhtml: String, fileName: String) async throws -> LocalEPUBReadySignal {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("epub-viewport-readiness-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent(fileName)
        try Data(xhtml.utf8).write(to: fileURL)

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let messageHandler = OriginalEPUBReadinessNoOpMessageHandler()
        config.userContentController.add(messageHandler, contentWorld: .defaultClient, name: "localProgress")
        config.userContentController.add(messageHandler, contentWorld: .defaultClient, name: "localTap")
        config.userContentController.addUserScript(WKUserScript(
            source: LocalEPUBReadinessBridge.observationScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: .defaultClient
        ))

        let frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = frame
        } else {
            window = UIWindow(frame: frame)
        }
        let rootVC = UIViewController()
        let webView = WKWebView(frame: frame, configuration: config)
        webView.autoresizingMask = []
        let delegate = OriginalEPUBReadinessLoadDelegate()
        webView.navigationDelegate = delegate
        rootVC.view.frame = frame
        rootVC.view.addSubview(webView)
        window.rootViewController = rootVC
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        webView.frame = frame
        webView.layoutIfNeeded()

        defer {
            webView.navigationDelegate = nil
            webView.stopLoading()
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "localProgress", contentWorld: .defaultClient)
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "localTap", contentWorld: .defaultClient)
            window.isHidden = true
            window.rootViewController = nil
            try? FileManager.default.removeItem(at: dir)
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            delegate.continuation = continuation
            webView.loadFileURL(fileURL, allowingReadAccessTo: dir)
        }

        let arguments: [String: Any] = [
            "revision": 1,
            "fragment": "",
            "css": "",
            "progression": 0.0,
            "preservePosition": false,
            "isolatesFootnote": false,
            "adaptsWideTables": false,
            "fixedLayout": false,
            "tableScrollLabel": "可横向滚动的表格"
        ]
        let rawResult = try await webView.callAsyncJavaScript(
            LocalEPUBReadinessBridge.applyPositionScript,
            arguments: arguments,
            in: nil,
            contentWorld: .defaultClient
        )
        let payload = try XCTUnwrap(rawResult as? [String: Any])
        return LocalEPUBReadinessBridge.makeReadySignal(
            from: payload,
            navigationRevision: 1,
            documentURL: fileURL,
            fragment: nil
        )
    }
}
