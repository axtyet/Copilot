//
//  ComicReaderNavigationTests.swift
//  mtskTests
//
//  漫画导航时序：在途跳章返回前，同章拖动进度条必须由更晚的定位作废旧请求。
//

import Foundation
import UIKit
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

    func testComicReadAheadPlanCoversFullChapterAndRespectsEnergyGuards() {
        let normal = ComicReadAheadPlan.make(
            currentPageIndex: 0,
            pageCount: 50,
            prefetchingEnabled: true,
            allowsAutomaticPrefetch: true,
            allowsExpandedPrefetch: true
        )
        XCTAssertEqual(normal.displayPageIndices, [1, 2, 3])
        XCTAssertEqual(normal.diskPageIndices, Array(4..<50))
        XCTAssertEqual(normal.nextChapterDisplayCount, 3)

        // 低电量或严重发热：保留近景 1 页预热，暂停整章后台流式落盘。
        let lowPower = ComicReadAheadPlan.make(
            currentPageIndex: 0,
            pageCount: 50,
            prefetchingEnabled: true,
            allowsAutomaticPrefetch: true,
            allowsExpandedPrefetch: false
        )
        XCTAssertEqual(lowPower.displayPageIndices, [1])
        XCTAssertEqual(lowPower.diskPageIndices, [])
        XCTAssertEqual(lowPower.nextChapterDisplayCount, 1)

        // 临界发热或用户关闭预加载：完全不调度后台预读。
        XCTAssertEqual(
            ComicReadAheadPlan.make(
                currentPageIndex: 0,
                pageCount: 50,
                prefetchingEnabled: true,
                allowsAutomaticPrefetch: false,
                allowsExpandedPrefetch: false
            ),
            .empty
        )
        XCTAssertEqual(
            ComicReadAheadPlan.make(
                currentPageIndex: 0,
                pageCount: 50,
                prefetchingEnabled: false,
                allowsAutomaticPrefetch: true,
                allowsExpandedPrefetch: true
            ),
            .empty
        )
    }

    func testProgressiveReadAheadCachesChapterPagesToDiskAndSkipsDuplicateDownloads() async throws {
        let suiteName = "ComicProgressiveReadAheadTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(suiteName, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        let settings = ComicReaderSettings(defaults: defaults)
        settings.prefetchingEnabled = true
        let transport = RecordingComicTransport(pngData: makeTinyValidPNG())
        let pipeline = ComicImagePipeline(
            transport: transport,
            bytesDecoder: PassthroughComicBytesDecoder(),
            diskCache: ComicImageCache(rootDirectory: cacheDirectory),
            perSourceConcurrency: 3
        )
        let bundle = ComicImageSourceBundle(sourceHeaders: [:], legadoSource: nil, authScope: "test")
        let manifest = makeComicManifest(index: 0, pageCount: 8)
        let chapters = [ComicChapterDescriptor(index: 0, id: "c0", url: "https://example.com/c0", title: "第一章")]

        let viewModel = ComicReaderViewModel(
            chapters: chapters,
            startIndex: 0,
            provider: { _ in (manifest: manifest, source: bundle) },
            imagePipeline: pipeline,
            settings: settings,
            allowsAutomaticPrefetch: { true },
            allowsExpandedPrefetch: { true }
        )
        await viewModel.loadInitial()

        // 等待后台渐进落盘完成第 2~8 页（索引 1...7）。
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            var verified = 0
            for page in manifest.pages.dropFirst() {
                let req = ComicImageLoadRequest.make(
                    page: page, manifest: manifest, bundle: bundle, maxPixelDimension: 1024, priority: nil
                )
                if await pipeline.verifyDisk(req) { verified += 1 }
            }
            if verified == 7 { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        for page in manifest.pages.dropFirst() {
            let req = ComicImageLoadRequest.make(
                page: page, manifest: manifest, bundle: bundle, maxPixelDimension: 1024, priority: nil
            )
            let onDisk = await pipeline.verifyDisk(req)
            XCTAssertTrue(onDisk, "第 \(page.pageIndex + 1) 页应已自动落盘缓存")
            // 再次调用 prefetchToDisk 必须直接命中磁盘，不重复发网络请求。
            let hitDisk = try await pipeline.prefetchToDisk(req)
            XCTAssertTrue(hitDisk)
        }
        let fetchedCount = await transport.fetchCount()
        XCTAssertEqual(fetchedCount, 7, "每页只应下载一次")
    }

    func testForceRefreshCurrentChapterUsesRefreshProviderAndKeepsPage() async throws {
        let suiteName = "ComicForceRefreshTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(suiteName, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        let settings = ComicReaderSettings(defaults: defaults)
        settings.prefetchingEnabled = false
        let bundle = ComicImageSourceBundle(sourceHeaders: [:], legadoSource: nil, authScope: "test")
        let chapters = [ComicChapterDescriptor(index: 0, id: "c0", url: "https://example.com/c0", title: "第一章")]
        var refreshCalled = false

        let viewModel = ComicReaderViewModel(
            chapters: chapters,
            startIndex: 0,
            provider: { _ in (manifest: makeComicManifest(index: 0, pageCount: 5, revision: "rev-old"), source: bundle) },
            refreshProvider: { _ in
                refreshCalled = true
                return (manifest: makeComicManifest(index: 0, pageCount: 5, revision: "rev-new"), source: bundle)
            },
            imagePipeline: ComicImagePipeline(
                transport: UnusedComicTransport(),
                bytesDecoder: UnusedComicBytesDecoder(),
                diskCache: ComicImageCache(rootDirectory: cacheDirectory),
                perSourceConcurrency: 1
            ),
            settings: settings
        )
        await viewModel.loadInitial(startPage: 2)
        let signatureBefore = viewModel.windowContentSignature([0], tracksLoadState: true)
        let ok = await viewModel.forceRefreshCurrentChapter()
        XCTAssertTrue(ok)
        XCTAssertTrue(refreshCalled)
        XCTAssertEqual(viewModel.currentManifest?.revision, "rev-new")
        XCTAssertEqual(viewModel.currentPageIndex, 2)
        let signatureAfterFirst = viewModel.windowContentSignature([0], tracksLoadState: true)
        XCTAssertNotEqual(signatureBefore, signatureAfterFirst)

        // 即使正文 revision 与页数都未变，再次刷新仍必须递增刷新代次并触发桥接重建。
        let okSameRevision = await viewModel.forceRefreshCurrentChapter()
        XCTAssertTrue(okSameRevision)
        XCTAssertNotEqual(
            signatureAfterFirst,
            viewModel.windowContentSignature([0], tracksLoadState: true)
        )
    }

    func testCrossChapterVisiblePositionStartsReadAheadFromPageZeroOfNewChapter() async throws {
        let suiteName = "ComicCrossChapterReadAheadTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(suiteName, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        let settings = ComicReaderSettings(defaults: defaults)
        settings.prefetchingEnabled = true
        let transport = RecordingComicTransport(pngData: makeTinyValidPNG())
        let pipeline = ComicImagePipeline(
            transport: transport,
            bytesDecoder: PassthroughComicBytesDecoder(),
            diskCache: ComicImageCache(rootDirectory: cacheDirectory),
            perSourceConcurrency: 3
        )
        let bundle = ComicImageSourceBundle(sourceHeaders: [:], legadoSource: nil, authScope: "test")
        let manifest0 = makeComicManifest(index: 0, pageCount: 6)
        let manifest1 = makeComicManifest(index: 1, pageCount: 6)
        let chapters = [
            ComicChapterDescriptor(index: 0, id: "c0", url: "https://example.com/c0", title: "第一章"),
            ComicChapterDescriptor(index: 1, id: "c1", url: "https://example.com/c1", title: "第二章")
        ]

        let viewModel = ComicReaderViewModel(
            chapters: chapters,
            startIndex: 0,
            provider: { idx in (manifest: idx == 0 ? manifest0 : manifest1, source: bundle) },
            imagePipeline: pipeline,
            settings: settings,
            allowsAutomaticPrefetch: { true },
            allowsExpandedPrefetch: { true }
        )
        // 从第 1 章末页（页 5）跨入第 2 章首页（页 0）时，必须按第 2 章第 0 页启动后续 5 页渐进落盘。
        await viewModel.loadInitial(startPage: 5)
        await viewModel.loadScrollChapter(1)
        viewModel.reportVisiblePosition(chapterIndex: 1, pageIndex: 0, progressInPage: 0)

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            var verified = 0
            for page in manifest1.pages.dropFirst() {
                let req = ComicImageLoadRequest.make(
                    page: page, manifest: manifest1, bundle: bundle, maxPixelDimension: 1024, priority: nil
                )
                if await pipeline.verifyDisk(req) { verified += 1 }
            }
            if verified == 5 { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        for page in manifest1.pages.dropFirst() {
            let req = ComicImageLoadRequest.make(
                page: page, manifest: manifest1, bundle: bundle, maxPixelDimension: 1024, priority: nil
            )
            let onDisk = await pipeline.verifyDisk(req)
            XCTAssertTrue(onDisk, "跨入第二章首页后，第 \(page.pageIndex + 1) 页应自动缓存到磁盘")
        }
    }

    func testBatchCachePlannerSlicesFromCurrentInclusiveAndWholeBook() {
        // 含不连续章节号（模拟过滤分卷后的目录）。
        let indices = [1, 3, 5, 7, 9, 11, 13, 15, 17, 19, 21, 23]
        let chapters = indices.map { idx in
            ComicChapterDescriptor(index: idx, id: "c\(idx)", url: "https://example.com/c\(idx)", title: "第 \(idx) 话")
        }

        let next10 = ComicBatchCachePlanner.requests(
            preset: .next(10),
            currentChapterIndex: 5,
            chapters: chapters,
            sourceID: "src",
            bookURL: "https://example.com/book"
        )
        XCTAssertEqual(next10.map(\.chapter.index), [5, 7, 9, 11, 13, 15, 17, 19, 21, 23])
        XCTAssertEqual(next10.first?.nextChapterURL, "https://example.com/c7")
        XCTAssertNil(next10.last?.nextChapterURL)

        let next50 = ComicBatchCachePlanner.requests(
            preset: .next(50),
            currentChapterIndex: 19,
            chapters: chapters,
            sourceID: "src",
            bookURL: "https://example.com/book"
        )
        XCTAssertEqual(next50.map(\.chapter.index), [19, 21, 23])

        let wholeBook = ComicBatchCachePlanner.requests(
            preset: .wholeBook,
            currentChapterIndex: 19,
            chapters: chapters,
            sourceID: "src",
            bookURL: "https://example.com/book"
        )
        XCTAssertEqual(wholeBook.map(\.chapter.index), indices)
    }

    func testComicBatchCacheControllerRunsSequentiallySkipsCachedAndRetriesFailures() async throws {
        let suiteName = "ComicBatchCacheControllerTests.\(UUID().uuidString)"
        let cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(suiteName, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        let transport = RecordingComicTransport(
            pngData: makeTinyValidPNG(),
            failingURLs: ["https://example.com/1/1.jpg"]
        )
        let pipeline = ComicImagePipeline(
            transport: transport,
            bytesDecoder: PassthroughComicBytesDecoder(),
            diskCache: ComicImageCache(rootDirectory: cacheDirectory),
            perSourceConcurrency: 2,
            maxRetries: 0
        )
        let offlineManager = ComicOfflineManager(pipeline: pipeline, maxBytes: nil)
        let bundle = ComicImageSourceBundle(sourceHeaders: [:], legadoSource: nil, authScope: "test")
        let chapters = (0..<3).map { idx in
            ComicChapterDescriptor(index: idx, id: "c\(idx)", url: "https://example.com/c\(idx)", title: "第 \(idx + 1) 话")
        }
        let manifests = Dictionary(uniqueKeysWithValues: (0..<3).map { ($0, makeComicManifest(index: $0, pageCount: 2)) })
        let requests = ComicBatchCachePlanner.requests(
            preset: .wholeBook,
            currentChapterIndex: 0,
            chapters: chapters,
            sourceID: "source",
            bookURL: "https://example.com/book"
        )

        let controller = ComicBatchCacheController()
        controller.start(
            requests: requests,
            offlineManager: offlineManager,
            loadChapter: { idx in
                guard let manifest = manifests[idx] else { throw ComicImageError.chapterNotLoaded }
                return (manifest: manifest, source: bundle)
            }
        )

        let deadline = Date().addingTimeInterval(5)
        while controller.state.isRunning && Date() < deadline {
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        let firstReport = try XCTUnwrap(controller.state.report)
        XCTAssertEqual(firstReport.progress.total, 3)
        XCTAssertEqual(firstReport.progress.saved, 2)
        XCTAssertEqual(firstReport.progress.failed, 1)
        XCTAssertEqual(firstReport.failures.map(\.request.chapter.index), [1])

        // 解除失败页后再次点击「重试失败章节」，必须经 retryFailed 补齐失败页并成功。
        await transport.clearFailures()
        controller.start(
            requests: firstReport.retryRequests,
            offlineManager: offlineManager,
            loadChapter: { idx in
                guard let manifest = manifests[idx] else { throw ComicImageError.chapterNotLoaded }
                return (manifest: manifest, source: bundle)
            }
        )
        let retryDeadline = Date().addingTimeInterval(5)
        while controller.state.isRunning && Date() < retryDeadline {
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        let retryReport = try XCTUnwrap(controller.state.report)
        XCTAssertEqual(retryReport.progress.saved, 1)
        XCTAssertEqual(retryReport.progress.failed, 0)

        // 再次缓存全本：全部已完整落盘，应全部计入 alreadyCached。
        controller.start(
            requests: requests,
            offlineManager: offlineManager,
            loadChapter: { idx in
                guard let manifest = manifests[idx] else { throw ComicImageError.chapterNotLoaded }
                return (manifest: manifest, source: bundle)
            }
        )
        let secondDeadline = Date().addingTimeInterval(5)
        while controller.state.isRunning && Date() < secondDeadline {
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        let secondReport = try XCTUnwrap(controller.state.report)
        XCTAssertEqual(secondReport.progress.alreadyCached, 3)
        XCTAssertEqual(secondReport.progress.saved, 0)
        XCTAssertEqual(secondReport.progress.failed, 0)
    }

    func testComicBatchCacheControllerIgnoresLateDetailProgressAfterFinishAndCancel() async throws {
        let chapters = [
            ComicChapterDescriptor(index: 0, id: "c0", url: "https://example.com/c0", title: "第 1 话")
        ]
        let requests = ComicBatchCachePlanner.requests(
            preset: .wholeBook,
            currentChapterIndex: 0,
            chapters: chapters,
            sourceID: "source",
            bookURL: "https://example.com/book"
        )

        // 1) 正常完成后投递同代迟到页进度：不得把完成提示换回“正在缓存…”，也不得取消自动消失计时。
        let finishBox = LateDetailCallbackBox()
        let finishController = ComicBatchCacheController(resultDisplayDuration: 0.25)
        finishController.start(requests: requests) { _, onDetail in
            await finishBox.store(onDetail)
            return false
        }

        let finishDeadline = Date().addingTimeInterval(2)
        while (finishController.state.isRunning || finishController.state.report == nil) && Date() < finishDeadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let finishReport = try XCTUnwrap(finishController.state.report)
        XCTAssertFalse(finishController.state.isRunning)
        XCTAssertEqual(finishController.statusText, finishReport.message)
        XCTAssertNil(finishController.state.detailText)

        let lateFinishDetailCallback = await finishBox.callback()
        let lateFinishDetail = try XCTUnwrap(lateFinishDetailCallback)
        lateFinishDetail("第 1 话", 2, 5)
        await Task.yield()
        try? await Task.sleep(nanoseconds: 40_000_000)

        XCTAssertEqual(finishController.statusText, finishReport.message)
        XCTAssertNil(finishController.state.detailText)

        let finishDismissDeadline = Date().addingTimeInterval(1.5)
        while finishController.statusText != nil && Date() < finishDismissDeadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNil(finishController.statusText)

        // 2) 手动取消后投递同代迟到页进度：不得覆盖取消提示或打断自动消失计时。
        let cancelBox = LateDetailCallbackBox()
        let cancelController = ComicBatchCacheController(resultDisplayDuration: 0.25)
        cancelController.start(requests: requests) { _, onDetail in
            await cancelBox.store(onDetail)
            try await Task.sleep(nanoseconds: 10_000_000_000)
            return false
        }

        await cancelBox.waitUntilStored()
        cancelController.cancel()

        let cancelDeadline = Date().addingTimeInterval(2)
        while (cancelController.state.isRunning || cancelController.state.report == nil) && Date() < cancelDeadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let cancelReport = try XCTUnwrap(cancelController.state.report)
        XCTAssertTrue(cancelReport.wasCancelled)
        XCTAssertFalse(cancelController.state.isRunning)
        XCTAssertEqual(cancelController.statusText, cancelReport.message)
        XCTAssertNil(cancelController.state.detailText)

        let lateCancelDetailCallback = await cancelBox.callback()
        let lateCancelDetail = try XCTUnwrap(lateCancelDetailCallback)
        lateCancelDetail("第 1 话", 1, 5)
        await Task.yield()
        try? await Task.sleep(nanoseconds: 40_000_000)

        XCTAssertEqual(cancelController.statusText, cancelReport.message)
        XCTAssertNil(cancelController.state.detailText)

        let cancelDismissDeadline = Date().addingTimeInterval(1.5)
        while cancelController.statusText != nil && Date() < cancelDismissDeadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNil(cancelController.statusText)
    }

    func testComicVisibleChromeRightSwipeHintMatchesSharedExitState() {
        var feedback = ReaderSwipeGestureFeedbackState()
        let config = ReaderSwipeGestureConfiguration.visibleChrome(allowsRightSwipeExit: true)
        let partial = ReaderSwipeGesturePolicy.liveHintState(
            lockedDirection: .right,
            translation: CGPoint(x: 24, y: 0),
            configuration: config
        )
        feedback.updateHint(partial)
        XCTAssertEqual(feedback.hint?.displayText(in: ReaderSwipeActionContext()), "右滑『退出阅读』")

        let armed = ReaderSwipeGesturePolicy.liveHintState(
            lockedDirection: .right,
            translation: CGPoint(x: 80, y: 0),
            configuration: config
        )
        feedback.updateHint(armed)
        XCTAssertEqual(feedback.hint?.displayText(in: ReaderSwipeActionContext()), "松手『退出阅读』")

        feedback.updateHint(nil)
        XCTAssertNil(feedback.hint)
    }

    func testScrollEngineTrimmingHeadChaptersWithPendingLayoutDoesNotTrap() throws {
        let engine = ComicReaderScrollEngine()
        let frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let window = UIWindow(frame: frame)
        window.rootViewController = engine
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        engine.loadViewIfNeeded()
        engine.view.frame = frame
        engine.view.layoutIfNeeded()

        let manifests = (0..<6).map { makeComicManifest(index: $0, pageCount: 50) }
        let longRows: [ComicScrollRow] = manifests.flatMap { manifest in
            manifest.pages.map { .page(chapterIndex: manifest.chapterIndex, page: $0) }
        }
        engine.reload(rows: longRows, forNavigation: true)
        engine.scrollToRow(chapterIndex: 5, pageIndex: 23, animated: false)
        engine.tableView.layoutIfNeeded()

        // 模拟惯性滑入新行（如第 275 行）尚未完成 cell 创建且存在待处理布局脏标记，
        // 随后停滑裁剪顶部旧章使新总行数（200）小于当前视口旧行号（275），强制覆盖
        // performBatchUpdates 预更新 layoutBelowIfNeeded → cellForRowAt 路径。
        let anchorRowBeforeTrim = try XCTUnwrap(engine.tableView.indexPathsForVisibleRows?.map(\.row).min())
        engine.tableView.contentOffset.y += 600
        engine.tableView.setNeedsLayout()
        let trimmedRows: [ComicScrollRow] = manifests.dropFirst(2).flatMap { manifest in
            manifest.pages.map { .page(chapterIndex: manifest.chapterIndex, page: $0) }
        }
        engine.reload(rows: trimmedRows, forNavigation: false)

        XCTAssertEqual(engine.tableView.numberOfRows(inSection: 0), trimmedRows.count)
        let visibleRows = engine.tableView.indexPathsForVisibleRows?.map(\.row) ?? []
        let expectedRange = (anchorRowBeforeTrim - 100)...(anchorRowBeforeTrim - 98)
        XCTAssertFalse(
            Set(visibleRows).isDisjoint(with: expectedRange),
            "裁剪顶部旧章后视口应保持在原锚点附近（期望范围 \(expectedRange)，实际 \(visibleRows)）"
        )
    }
}

private actor LateDetailCallbackBox {
    private var stored: (@Sendable (String, Int, Int) -> Void)?
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func store(_ callback: @escaping @Sendable (String, Int, Int) -> Void) {
        stored = callback
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }

    func waitUntilStored() async {
        if stored != nil { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func callback() -> (@Sendable (String, Int, Int) -> Void)? {
        stored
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

private actor RecordingComicTransport: ComicImageTransport {
    private let pngData: Data
    private var failingURLs: Set<String>
    private var fetchedURLs: [String] = []

    init(pngData: Data, failingURLs: Set<String> = []) {
        self.pngData = pngData
        self.failingURLs = failingURLs
    }

    func clearFailures() {
        failingURLs.removeAll()
    }

    func fetchCount() -> Int {
        fetchedURLs.count
    }

    func fetch(_ request: RequestDescriptor) async throws -> LoadedResponse {
        fetchedURLs.append(request.url)
        if failingURLs.contains(request.url) {
            throw ComicImageError.network("mock failure")
        }
        return LoadedResponse(
            finalURL: request.url,
            statusCode: 200,
            headers: ["Content-Type": "image/png"],
            rawData: pngData,
            text: nil,
            runtimeEngine: .http
        )
    }
}

private struct PassthroughComicBytesDecoder: ComicImageBytesDecoding {
    func decode(
        data: Data,
        script: String?,
        source: LegadoBookSource?,
        src: String,
        book: [String: String],
        chapter: [String: String],
        baseURL: String
    ) async -> Data? { data }
}

private func makeTinyValidPNG() -> Data {
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2))
    return renderer.pngData { context in
        UIColor.gray.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
    }
}

private func makeComicManifest(index: Int, pageCount: Int, revision: String? = nil) -> ComicChapterManifest {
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
        revision: revision ?? "rev-\(index)",
        pages: pages
    )
}
