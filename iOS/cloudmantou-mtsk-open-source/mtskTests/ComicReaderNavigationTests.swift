//
//  ComicReaderNavigationTests.swift
//  mtskTests
//
//  漫画导航时序：在途跳章返回前，同章拖动进度条必须由更晚的定位作废旧请求。
//

import Foundation
import XCTest
@testable import mtsk

/// 导航代次语义：同章跳页一旦被接受，就废止在途跳章请求并收尾加载状态；
/// 旧请求回来后不得再改当前章节、页码或落盘进度。
@MainActor
final class ComicReaderNavigationTests: XCTestCase {
    func testInChapterJumpSupersedesPendingChapterNavigation() async {
        let suiteName = "ComicReaderNavigationTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Unable to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(suiteName, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        // 预取会提前把 B 章拉进缓冲，测试就分不清「导航」与「预取」；关掉后由用例显式控制时序。
        let settings = ComicReaderSettings(defaults: defaults)
        settings.prefetchingEnabled = false

        let gate = DeferredChapterGate()
        let bStarted = expectation(description: "B 章加载已开始")
        bStarted.assertForOverFulfill = false

        let chapters = [
            ComicChapterDescriptor(index: 0, id: "c0", url: "https://example.com/c0", title: "第一章"),
            ComicChapterDescriptor(index: 1, id: "c1", url: "https://example.com/c1", title: "第二章")
        ]
        let bundle = ComicImageSourceBundle(sourceHeaders: [:], legadoSource: nil, authScope: "test")
        let provider: ComicReaderViewModel.ChapterProvider = { index in
            if index == 1 {
                bStarted.fulfill()
                await gate.waitForRelease()
            }
            return (manifest: makeComicManifest(index: index, pageCount: index == 1 ? 2 : 5), source: bundle)
        }

        var published: [ComicReaderLocator] = []
        let viewModel = ComicReaderViewModel(
            chapters: chapters,
            startIndex: 0,
            provider: provider,
            imagePipeline: ComicImagePipeline(
                transport: UnusedComicTransport(),
                bytesDecoder: UnusedComicBytesDecoder(),
                diskCache: ComicImageCache(rootDirectory: cacheDirectory),
                perSourceConcurrency: 1
            ),
            settings: settings,
            onProgressUpdate: { published.append($0) }
        )

        await viewModel.loadInitial()
        XCTAssertEqual(viewModel.currentChapterIndex, 0)
        XCTAssertEqual(viewModel.currentPageIndex, 0)

        // 点「下一章」：B 停在 provider 里，导航请求仍在途，底栏仍显示 A 章。
        let nextTask = Task { await viewModel.nextChapter() }
        await fulfillment(of: [bStarted], timeout: 5)
        XCTAssertTrue(viewModel.isLoadingChapter, "B 章加载期间应处于导航中")

        // 无位移的触摸不是新意图：位置没变就不该取消用户此前的跳章请求。
        await viewModel.moveToChapter(0, page: 0)
        XCTAssertTrue(viewModel.isLoadingChapter, "位置未变化时不应废止在途导航")

        // 在仍显示 A 的底栏拖到第 3 页：这是比跳章更晚的意图，应接受并废止旧导航。
        await viewModel.moveToChapter(0, page: 2)
        XCTAssertEqual(viewModel.currentChapterIndex, 0)
        XCTAssertEqual(viewModel.currentPageIndex, 2)
        XCTAssertFalse(viewModel.isLoadingChapter, "旧导航被废止后不应继续显示加载中")
        XCTAssertEqual(viewModel.programmaticNavigationTarget?.chapterIndex, 0)
        XCTAssertEqual(viewModel.programmaticNavigationTarget?.pageIndex, 2)

        // 放行 B：清单可以进缓冲，但不得把当前章与进度换成 B。
        await gate.release()
        let movedToNext = await nextTask.value

        XCTAssertFalse(movedToNext, "被废止的导航不得再报告成功")
        XCTAssertEqual(viewModel.currentChapterIndex, 0)
        XCTAssertEqual(viewModel.currentPageIndex, 2)
        XCTAssertEqual(published.last?.chapterIndex, 0)
        XCTAssertEqual(published.last?.pageIndex, 2)
        XCTAssertFalse(published.contains { $0.chapterIndex == 1 }, "旧请求不得再写入 B 章进度")
        XCTAssertEqual(viewModel.pageCount(chapterIndex: 1), 2, "B 章请求本身仍应完成并进入缓冲")
    }

    func testComicBackGesturePolicyCoversAllModesAndBlockers() {
        // 禁用：无论菜单显隐均禁止侧滑返回
        XCTAssertFalse(ReaderChromePolicy.allowsComicBackGesture(
            mode: .disabled, isChromeVisible: false, isBlockedByPanel: false, isExiting: false
        ))
        XCTAssertFalse(ReaderChromePolicy.allowsComicBackGesture(
            mode: .disabled, isChromeVisible: true, isBlockedByPanel: false, isExiting: false
        ))

        // 工具栏显示后返回：仅菜单可见且无面板遮挡时允许
        XCTAssertFalse(ReaderChromePolicy.allowsComicBackGesture(
            mode: .guarded, isChromeVisible: false, isBlockedByPanel: false, isExiting: false
        ))
        XCTAssertTrue(ReaderChromePolicy.allowsComicBackGesture(
            mode: .guarded, isChromeVisible: true, isBlockedByPanel: false, isExiting: false
        ))
        XCTAssertFalse(ReaderChromePolicy.allowsComicBackGesture(
            mode: .guarded, isChromeVisible: true, isBlockedByPanel: true, isExiting: false
        ))

        // 始终允许边缘返回：菜单收起或展开均允许，面板/全屏目录打开或退出中阻止
        XCTAssertTrue(ReaderChromePolicy.allowsComicBackGesture(
            mode: .always, isChromeVisible: false, isBlockedByPanel: false, isExiting: false
        ))
        XCTAssertTrue(ReaderChromePolicy.allowsComicBackGesture(
            mode: .always, isChromeVisible: true, isBlockedByPanel: false, isExiting: false
        ))
        XCTAssertFalse(ReaderChromePolicy.allowsComicBackGesture(
            mode: .always, isChromeVisible: false, isBlockedByPanel: true, isExiting: false
        ))
        XCTAssertFalse(ReaderChromePolicy.allowsComicBackGesture(
            mode: .always, isChromeVisible: true, isBlockedByPanel: true, isExiting: false
        ))
        XCTAssertFalse(ReaderChromePolicy.allowsComicBackGesture(
            mode: .always, isChromeVisible: true, isBlockedByPanel: false, isExiting: true
        ))
    }

    func testComicBackSwipeProgressMapsToSharedExitHintState() {
        var feedback = ReaderSwipeGestureFeedbackState()
        let dragging = NavigationBackSwipeProgress(progress: 0.45, isArmed: false)
        feedback.updateHint(ReaderSwipeGestureHintState(
            direction: .right, action: .exitReader, progress: dragging.progress, isArmed: dragging.isArmed
        ))
        XCTAssertEqual(feedback.hint?.displayText(in: ReaderSwipeActionContext()), "右滑『退出阅读』")

        let armed = NavigationBackSwipeProgress(progress: 1.0, isArmed: true)
        feedback.updateHint(ReaderSwipeGestureHintState(
            direction: .right, action: .exitReader, progress: armed.progress, isArmed: armed.isArmed
        ))
        XCTAssertEqual(feedback.hint?.displayText(in: ReaderSwipeActionContext()), "松手『退出阅读』")

        feedback.updateHint(nil)
        XCTAssertNil(feedback.hint)
    }
}

/// 可控的在途章节请求：用例决定它何时返回。
private actor DeferredChapterGate {
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var released = false

    func waitForRelease() async {
        if released { return }
        await withCheckedContinuation { releaseWaiters.append($0) }
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}

/// 导航与状态行用例不加载图片，管线只作为依赖存在。
struct UnusedComicTransport: ComicImageTransport {
    func fetch(_ request: RequestDescriptor) async throws -> LoadedResponse {
        throw ComicImageError.network("测试不加载图片")
    }
}

struct UnusedComicBytesDecoder: ComicImageBytesDecoding {
    func decode(
        data: Data,
        script: String?,
        source: LegadoBookSource?,
        src: String,
        book: [String: String],
        chapter: [String: String],
        baseURL: String
    ) async -> Data? { nil }
}

private func makeComicManifest(index: Int, pageCount: Int) -> ComicChapterManifest {
    let chapterID = "c\(index)"
    let pages = (0..<pageCount).map { pageIndex in
        ComicPage(
            pageID: ComicChapterManifest.pageID(chapterID: chapterID, pageIndex: pageIndex),
            pageIndex: pageIndex,
            resource: ComicImageResource(
                originalReference: "https://example.com/\(index)/\(pageIndex).jpg",
                resolvedURL: "https://example.com/\(index)/\(pageIndex).jpg",
                hasRequestOptions: false,
                isDataURL: false
            )
        )
    }
    return ComicChapterManifest(
        bookID: "book",
        sourceID: "source",
        chapterID: chapterID,
        chapterURL: "https://example.com/\(index)",
        chapterIndex: index,
        title: "第 \(index + 1) 章",
        revision: "rev-\(index)",
        pages: pages
    )
}
