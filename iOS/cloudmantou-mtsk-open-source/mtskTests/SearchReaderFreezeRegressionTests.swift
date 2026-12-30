import XCTest
@testable import mtsk

/// 2026-12-29 真机（iOS 16.5.1）搜书后点开始阅读卡死回归：
/// 1. 搜索打开详情后 pause 同秒被 resume 并以全源重启、再被 cancel；
/// 2. 详情页在 iOS 16.x path 驱动根栈内用隐藏链接推阅读器，首帧冻结被 watchdog 终止。
final class SearchReaderFreezeRegressionTests: XCTestCase {
    func testLegacyDetailPushClearingItemDoesNotResumeOrCancelSearch() {
        var gate = SearchDetailPauseGate()

        // 首次进入搜索页：不恢复。
        XCTAssertFalse(gate.searchReappeared())
        XCTAssertTrue(gate.shouldCancelOnDisappear)

        // 打开详情：iOS 16 遗留通路随即清空 activeDetailItem 并让搜索页消失，
        // 两者都不得恢复或取消被暂停的搜索。
        gate.detailOpened()
        XCTAssertTrue(gate.isDetailPresented)
        XCTAssertFalse(gate.shouldResumeOnDetailItemCleared)
        XCTAssertFalse(gate.shouldCancelOnDisappear)

        // 从详情返回搜索页：恢复一次；重复出现不重复恢复。
        XCTAssertTrue(gate.searchReappeared())
        XCTAssertFalse(gate.isDetailPresented)
        XCTAssertFalse(gate.searchReappeared())
        XCTAssertTrue(gate.shouldResumeOnDetailItemCleared)
        XCTAssertTrue(gate.shouldCancelOnDisappear)
    }

    func testReaderUsesFullScreenCoverOnPathDrivenStack() {
        // iOS 16.x path 驱动根栈：不用栈内隐藏链接推阅读器。
        XCTAssertTrue(ReaderPresentationPolicy.usesFullScreenCover(
            presentsReadersFullScreen: false, pathDrivenStack: true))
        // 卡片式详情原有全屏通路保持。
        XCTAssertTrue(ReaderPresentationPolicy.usesFullScreenCover(
            presentsReadersFullScreen: true, pathDrivenStack: false))
        XCTAssertTrue(ReaderPresentationPolicy.usesFullScreenCover(
            presentsReadersFullScreen: true, pathDrivenStack: true))
        // 其余系统保持原导航推入。
        XCTAssertFalse(ReaderPresentationPolicy.usesFullScreenCover(
            presentsReadersFullScreen: false, pathDrivenStack: false))
    }
}
