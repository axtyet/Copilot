import Combine
import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import mtsk

final class SourceImportFileTypesTests: XCTestCase {
    func testBookshelfImportPickerAcceptsBooksAndSources() {
        let types = SourceImportFileTypes.bookOrSourceContentTypes
        let identifiers = Set(types.map(\.identifier))

        // 书架右上角「导入书籍或书源」曾只放 LocalBook.importTypes，香色 .xbs 被置灰选不了。
        XCTAssertTrue(identifiers.contains("xsreader.config.xbs"), "缺少香色 xbs 类型")
        XCTAssertTrue(identifiers.contains(UTType.javaScript.identifier), "缺少 Legado 单文件 JS 书源类型")
        // 微信 / QQ / 网盘转存的文件可能拿不到声明类型，需要 .data 兜底，选中后由导入流程按扩展名校验。
        XCTAssertTrue(identifiers.contains(UTType.data.identifier), "缺少 .data 兜底类型")

        // 原有的本地书格式不能丢。
        for type in LocalBook.importTypes {
            XCTAssertTrue(identifiers.contains(type.identifier), "缺少本地书类型 \(type.identifier)")
        }
        XCTAssertEqual(identifiers.count, types.count, "类型列表不应重复")

        // 书源管理选择器也要保留 xbs。
        XCTAssertTrue(SourceImportFileTypes.contentTypes.contains { $0.identifier == "xsreader.config.xbs" })
    }

    func testBookshelfPickerTypesAreRoutedByExternalOpen() {
        // 选取器能选到的文件类型，打开后都必须能被外部文件分流接住，而不是只弹「不支持」。
        let accepted = [
            "book.pdf", "book.epub", "note.txt", "sources.json", "source.js", "香色书源.xbs"
        ]
        for name in accepted {
            let url = URL(fileURLWithPath: "/tmp/\(name)")
            XCTAssertTrue(ExternalFileImportKind.canAcceptFileURL(url), name)
            XCTAssertNotNil(ExternalFileImportKind(fileURL: url), name)
        }
        XCTAssertEqual(ExternalFileImportKind(fileURL: URL(fileURLWithPath: "/tmp/source.js")), .source)
        XCTAssertEqual(ExternalFileImportKind(fileURL: URL(fileURLWithPath: "/tmp/香色书源.xbs")), .source)
    }

    func testQueueBatchesSelectedXBSFilesAndDoesNotOverDequeue() async {
        // 书架多选两个 xbs：必须并成一批并一次出队；曾在清空队列后再 removeFirst 对空数组闪退。
        let first = URL(fileURLWithPath: "/tmp/甲.xbs")
        let second = URL(fileURLWithPath: "/tmp/乙.xbs")
        var queue = ExternalFileImportQueue()
        queue.append(url: first, didAccess: true)
        queue.append(url: second, didAccess: true)

        var classifiedURLs: [URL] = []
        let step = await queue.planNext { entry in
            classifiedURLs.append(entry.url)
            return .source
        }
        guard let step, case .sourceBatch(let batch) = step else {
            return XCTFail("两个 xbs 应并成一个书源批次")
        }
        XCTAssertEqual(batch.map(\.url), [first, second])
        XCTAssertEqual(classifiedURLs, [first, second], "每个文件只应分类一次")

        queue.commit(step)
        XCTAssertTrue(queue.isEmpty, "批次内文件应全部出队")
        let next = await queue.planNext { _ in .source }
        XCTAssertNil(next, "空队列不应再规划出步骤")
    }

    func testQueueKeepsNonSourceFilesAfterSourceBatchInOrder() async {
        let xbs1 = URL(fileURLWithPath: "/tmp/a.xbs")
        let pdf = URL(fileURLWithPath: "/tmp/book.pdf")
        let xbs2 = URL(fileURLWithPath: "/tmp/b.xbs")
        var queue = ExternalFileImportQueue()
        queue.append(url: xbs1, didAccess: false)
        queue.append(url: pdf, didAccess: false)
        queue.append(url: xbs2, didAccess: false)

        let batchStep = await queue.planNext { entry in
            entry.url.pathExtension == "xbs" ? ExternalFileImportKind.source : ExternalFileImportKind.publication
        }
        guard let batchStep, case .sourceBatch(let batch) = batchStep else {
            return XCTFail("应识别出书源批次")
        }
        XCTAssertEqual(batch.map(\.url), [xbs1, xbs2])
        queue.commit(batchStep)
        XCTAssertEqual(queue.entries.map(\.url), [pdf], "非书源文件应按原顺序留在队列里")

        let singleStep = await queue.planNext { _ in .publication }
        guard let singleStep, case .single(let file, let kind) = singleStep else {
            return XCTFail("剩余 PDF 应作为单个文件处理")
        }
        XCTAssertEqual(file.url, pdf)
        XCTAssertEqual(kind, .publication)
        queue.commit(singleStep)
        XCTAssertTrue(queue.isEmpty)
    }

    func testQueueRemovesUnsupportedFileAndContinues() async {
        let unsupported = URL(fileURLWithPath: "/tmp/data.unknown")
        let backup = URL(fileURLWithPath: "/tmp/backup.mtskbackup")
        var queue = ExternalFileImportQueue()
        queue.append(url: unsupported, didAccess: true)
        queue.append(url: backup, didAccess: true)

        let firstStep = await queue.planNext { entry in
            entry.url == backup ? .backup : nil
        }
        guard let firstStep, case .unsupported(let file) = firstStep else {
            return XCTFail("分类结果为空的文件应返回 unsupported")
        }
        XCTAssertEqual(file.url, unsupported)
        queue.commit(firstStep)
        XCTAssertEqual(queue.entries.map(\.url), [backup])

        let secondStep = await queue.planNext { _ in .backup }
        guard let secondStep, case .single(let backupFile, let kind) = secondStep else {
            return XCTFail("后续文件应继续被处理")
        }
        XCTAssertEqual(backupFile.url, backup)
        XCTAssertEqual(kind, .backup)
        queue.commit(secondStep)
        XCTAssertTrue(queue.isEmpty)
    }

    func testQueuePreservesFileAppendedDuringClassification() async {
        let xbs = URL(fileURLWithPath: "/tmp/a.xbs")
        let late = URL(fileURLWithPath: "/tmp/late.pdf")
        var queue = ExternalFileImportQueue()
        queue.append(url: xbs, didAccess: false)

        let snapshot = queue
        let step = await snapshot.planNext { entry in
            if entry.url == xbs {
                queue.append(url: late, didAccess: true)
            }
            return .source
        }
        guard let step else { return XCTFail("应规划出书源步骤") }
        queue.commit(step)
        XCTAssertEqual(queue.entries.map(\.url), [late], "分类期间新打开的文件不能被提交结果覆盖")
    }

    func testLateSourceFileSurvivesPreviewAndResumesAfterConfirmOrCancel() async {
        // 回归：A 正在书源预览时后追加 B，不能提前出队；A 确认完成或取消后仍应预览 B。
        let first = URL(fileURLWithPath: "/tmp/甲.xbs")
        let late = URL(fileURLWithPath: "/tmp/乙.xbs")
        for (ending, channelImporting, shouldResumeDuringEnding) in [
            ("确认写入中", true, false),
            ("取消或确认完成", false, true)
        ] {
            var queue = ExternalFileImportQueue()
            queue.append(url: first, didAccess: true)
            let snapshot = queue
            let firstStep = await snapshot.planNext { _ in ExternalFileImportKind.source }
            guard let firstStep, case .sourceBatch(let firstBatch) = firstStep else {
                return XCTFail("首份书源应进入预览批次")
            }
            XCTAssertEqual(firstBatch.map(\.url), [first])
            queue.commit(firstStep)

            // A 的预览已打开；预览期间 B 才打开并入队，不在 A 的批次快照里。
            let previewOpened = true
            XCTAssertTrue(ExternalSourceImportPreviewGate.shouldPauseQueue(afterPreviewOpened: previewOpened))
            queue.append(url: late, didAccess: true)
            XCTAssertEqual(queue.entries.map(\.url), [late], "A 预览期间 B 留在队列，不能提前出队")
            XCTAssertFalse(ExternalSourceImportPreviewGate.canDequeueNext(
                hasPendingFiles: !queue.isEmpty,
                hasPreview: previewOpened,
                isImporting: false,
                isExternalPreviewPending: true
            ), "书源预览未结束时不得继续出队、提交 B")
            XCTAssertFalse(ExternalSourceImportPreviewGate.shouldAttemptResume(
                hasPendingFiles: !queue.isEmpty,
                hasPreview: previewOpened,
                isImporting: false
            ))

            // A 进入收尾：确认写入期间 isImporting 仍为 true，取消或确认完成后才能续接。
            XCTAssertEqual(
                ExternalSourceImportPreviewGate.shouldAttemptResume(
                    hasPendingFiles: !queue.isEmpty,
                    hasPreview: false,
                    isImporting: channelImporting
                ),
                shouldResumeDuringEnding,
                ending
            )
            XCTAssertTrue(ExternalSourceImportPreviewGate.canDequeueNext(
                hasPendingFiles: !queue.isEmpty,
                hasPreview: false,
                isImporting: false,
                isExternalPreviewPending: false
            ))
            let resumedStep = await queue.planNext { entry in
                entry.url == late ? ExternalFileImportKind.source : nil
            }
            guard let resumedStep, case .sourceBatch(let resumedBatch) = resumedStep else {
                return XCTFail("A 确认 / 取消后 B 仍应能进入下一次预览")
            }
            XCTAssertEqual(resumedBatch.map(\.url), [late])
            queue.commit(resumedStep)
            XCTAssertTrue(queue.isEmpty)
        }
    }

    @MainActor
    func testConfirmPreviewPublishResumesQueueAndPreviewsLateSourceOnce() async throws {
        try await runPublishedPreviewResumeScenario(ending: .confirm)
    }

    @MainActor
    func testCancelPreviewPublishResumesQueueAndPreviewsLateSourceOnce() async throws {
        try await runPublishedPreviewResumeScenario(ending: .cancel)
    }

    @MainActor
    private func runPublishedPreviewResumeScenario(
        ending: PublishedPreviewEnding,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mtsk-import-resume-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceA = directory.appendingPathComponent("甲.json")
        let sourceB = directory.appendingPathComponent("乙.json")
        try writePreviewSource(to: sourceA, name: "测试源A", sourceURL: "https://import-resume-a.example")
        try writePreviewSource(to: sourceB, name: "测试源B", sourceURL: "https://import-resume-b.example")

        let databaseFilename = "source-import-resume-\(UUID().uuidString).sqlite"
        let appSupportDirectory = try XCTUnwrap(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ).appendingPathComponent("mtsk")
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: appSupportDirectory.appendingPathComponent(databaseFilename + suffix))
            }
        }

        let container = DependencyContainer(databaseFilename: databaseFilename)
        let viewModel = SourceLibraryViewModel(
            importSourcesUseCase: container.importSourcesUseCase,
            sourceRepository: container.sourceRepository,
            logger: container.logger,
            fetchSourceBookWorldUseCase: container.fetchSourceBookWorldUseCase,
            replaySourceWorkflowUseCase: container.replaySourceWorkflowUseCase,
            discoverEntryResolver: container.discoverEntryResolver,
            sourceCheckService: container.sourceCheckService,
            checkCoordinator: container.sourceCheckCoordinator
        )
        let harness = ExternalImportResumeHarness(viewModel: viewModel)

        let openedA = await viewModel.previewFileImports(at: [sourceA])
        XCTAssertEqual(openedA, true, "A 应打开书源预览", file: file, line: line)
        viewModel.isExternalImportPreviewPending = true
        viewModel.isExternalImportPreviewPending = false
        let previewA = try XCTUnwrap(viewModel.importPreview, file: file, line: line)
        XCTAssertEqual(previewA.items.map(\.sourceName), ["测试源A"], file: file, line: line)

        // A 预览期间 B 才入队；随后确认或取消 A，续接必须由真实 @Published 发布驱动。
        harness.enqueue(sourceB)
        switch ending {
        case .confirm:
            let selection = Set(previewA.items.map(\.selectionAlias))
            await viewModel.confirmImportPreview(selectedAliases: selection)
            XCTAssertNil(viewModel.importPreview, "确认 A 完成后应清空预览", file: file, line: line)
        case .cancel:
            viewModel.cancelImportPreview()
            XCTAssertNil(viewModel.importPreview, "取消 A 后应清空预览", file: file, line: line)
        }
        XCTAssertNotNil(harness.lastScheduledResume, "\(ending) 结束后应安排主线程续接任务", file: file, line: line)
        await harness.waitForScheduledResume()
        XCTAssertEqual(harness.openedPreviews.count, 1, "\(ending) A 后 B 必须且只能预览一次", file: file, line: line)
        XCTAssertEqual(harness.openedPreviews.first?.items.map(\.sourceName) ?? [], ["测试源B"], file: file, line: line)
        XCTAssertTrue(harness.queue.isEmpty, file: file, line: line)

        // 清掉 B 预览，确认没有重复续接或重复预览。
        viewModel.cancelImportPreview()
        await Task.yield()
        XCTAssertEqual(harness.openedPreviews.count, 1, "清理 B 预览不应再触发一次预览", file: file, line: line)
    }

    private func writePreviewSource(to url: URL, name: String, sourceURL: String) throws {
        let json = """
        [
          {
            "bookSourceName": "\(name)",
            "bookSourceUrl": "\(sourceURL)",
            "enabled": true,
            "enabledExplore": true,
            "exploreUrl": "推荐::\(sourceURL)/list?page={{page}}",
            "ruleExplore": {
              "bookList": ".item",
              "name": ".title@text",
              "bookUrl": ".title@href"
            }
          }
        ]
        """
        try Data(json.utf8).write(to: url)
    }
}

private enum PublishedPreviewEnding: String {
    case confirm, cancel
}

/// 用真实 `SourceLibraryViewModel` 的 @Published 发布驱动外部队列续接，复现 RootView 的订阅时序。
@MainActor
private final class ExternalImportResumeHarness {
    let viewModel: SourceLibraryViewModel
    var queue = ExternalFileImportQueue()
    private(set) var openedPreviews: [SourceImportPreview] = []
    private(set) var lastScheduledResume: Task<Void, Never>?
    private var resumeTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    init(viewModel: SourceLibraryViewModel) {
        self.viewModel = viewModel
        viewModel.$importPreview
            .combineLatest(viewModel.$isImporting)
            .sink { [weak self] preview, importing in
                guard let self else { return }
                guard ExternalSourceImportPreviewGate.shouldAttemptResume(
                    hasPendingFiles: !self.queue.isEmpty,
                    hasPreview: preview != nil,
                    isImporting: importing
                ) else { return }
                self.scheduleResume()
            }
            .store(in: &cancellables)
        viewModel.$isExternalImportPreviewPending
            .sink { [weak self] pending in
                guard let self, !pending, !self.queue.isEmpty else { return }
                self.scheduleResume()
            }
            .store(in: &cancellables)
    }

    func enqueue(_ url: URL) {
        queue.append(url: url, didAccess: false)
    }

    private func scheduleResume() {
        guard resumeTask == nil else { return }
        let task = ExternalSourceImportPreviewGate.scheduleResume { [weak self] in
            await self?.processQueuedSourceIfIdle()
        }
        resumeTask = task
        lastScheduledResume = task
    }

    /// 续接任务进入时重新读取 ViewModel 属性并检查全部门槛；只处理队首书源批次。
    private func processQueuedSourceIfIdle() async {
        resumeTask = nil
        guard ExternalSourceImportPreviewGate.canDequeueNext(
            hasPendingFiles: !queue.isEmpty,
            hasPreview: viewModel.importPreview != nil,
            isImporting: viewModel.isImporting,
            isExternalPreviewPending: viewModel.isExternalImportPreviewPending
        ) else { return }
        let snapshot = queue
        guard let step = await snapshot.planNext(classify: { entry in
            await Task.detached(priority: .userInitiated) {
                ExternalFileImportKind(fileURL: entry.url)
            }.value
        }), case .sourceBatch(let batch) = step else { return }
        queue.commit(step)
        let opened = await viewModel.previewFileImports(at: batch.map(\.url))
        if opened == true {
            viewModel.isExternalImportPreviewPending = true
            if let preview = viewModel.importPreview {
                openedPreviews.append(preview)
            }
        }
    }

    func waitForScheduledResume() async {
        guard let task = lastScheduledResume else { return }
        await task.value
    }
}
