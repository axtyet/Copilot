import Foundation
import Testing
@testable import mtsk

/// 香色源发现页旧页镜像：存储、差异比对，以及“先展示旧页、后台校验、有新内容或手动刷新才重载”。
@Suite("Discover page mirror")
struct DiscoverPageMirrorTests {
    // MARK: - 差异比对

    @Test func diffIsEmptyForIdenticalPages() {
        let old = [Self.makeItem("甲"), Self.makeItem("乙")]
        let diff = DiscoverPageMirrorDiff.compare(old: old, new: old)
        #expect(diff.isEmpty)
        #expect(!diff.hasNewContent)
    }

    @Test func diffReportsAddedAndRemovedItems() {
        let diff = DiscoverPageMirrorDiff.compare(
            old: [Self.makeItem("甲"), Self.makeItem("乙")],
            new: [Self.makeItem("甲"), Self.makeItem("丙")]
        )
        #expect(diff.addedIDs == [Self.makeItem("丙").id])
        #expect(diff.removedIDs == [Self.makeItem("乙").id])
        #expect(diff.hasNewContent)
        #expect(!diff.isEmpty)
    }

    @Test func diffReportsReorderingAndFieldChanges() {
        let reordered = DiscoverPageMirrorDiff.compare(
            old: [Self.makeItem("甲"), Self.makeItem("乙")],
            new: [Self.makeItem("乙"), Self.makeItem("甲")]
        )
        #expect(reordered.reorderedIDs == [Self.makeItem("乙").id, Self.makeItem("甲").id])
        #expect(!reordered.hasNewContent)
        #expect(!reordered.isEmpty)

        let changed = DiscoverPageMirrorDiff.compare(
            old: [Self.makeItem("甲", lastChapter: "第 1 章")],
            new: [Self.makeItem("甲", lastChapter: "第 2 章")]
        )
        #expect(changed.changedIDs == [Self.makeItem("甲").id])
        #expect(!changed.hasNewContent)
        #expect(!changed.isEmpty)
    }

    @Test func mirrorExpiresOnlyAfterTTL() {
        let savedAt = Date(timeIntervalSince1970: 2_000_000_000)
        let mirror = makeMirror(savedAt: savedAt)
        #expect(!mirror.isExpired(at: savedAt.addingTimeInterval(24 * 60 * 60 - 1), ttl: 24 * 60 * 60))
        #expect(mirror.isExpired(at: savedAt.addingTimeInterval(24 * 60 * 60), ttl: 24 * 60 * 60))
    }

    // MARK: - 磁盘存储

    @Test func storeRoundTripsAndDropsMirrorWhenFingerprintsChange() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("discover-mirror-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DiscoverPageMirrorStore(directory: directory)
        let mirror = makeMirror()
        await store.save(mirror)

        let hit = await store.mirror(
            identity: mirror.identity, sourceAlias: "s1",
            ruleFingerprint: mirror.ruleFingerprint, authFingerprint: mirror.authFingerprint
        )
        #expect(hit == mirror)

        // 规则或登录态指纹变了：旧镜像不可用，并且文件被清掉。
        let ruleChanged = await store.mirror(
            identity: mirror.identity, sourceAlias: "s1",
            ruleFingerprint: "other-rule", authFingerprint: mirror.authFingerprint
        )
        #expect(ruleChanged == nil)
        let afterDrop = await store.mirror(
            identity: mirror.identity, sourceAlias: "s1",
            ruleFingerprint: mirror.ruleFingerprint, authFingerprint: mirror.authFingerprint
        )
        #expect(afterDrop == nil)
    }

    @Test func removingSourceClearsOnlyThatSource() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("discover-mirror-remove-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DiscoverPageMirrorStore(directory: directory)
        let first = makeMirror(identity: "s1|推荐", sourceAlias: "s1")
        let second = makeMirror(identity: "s2|推荐", sourceAlias: "s2")
        await store.save(first)
        await store.save(second)

        await store.removeAll(sourceAlias: "s1")
        let firstAfter = await store.mirror(
            identity: first.identity, sourceAlias: "s1",
            ruleFingerprint: first.ruleFingerprint, authFingerprint: first.authFingerprint
        )
        let secondAfter = await store.mirror(
            identity: second.identity, sourceAlias: "s2",
            ruleFingerprint: second.ruleFingerprint, authFingerprint: second.authFingerprint
        )
        #expect(firstAfter == nil)
        #expect(secondAfter == second)
    }

    @Test func storePrunesOldestMirrorBeyondCountLimit() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("discover-mirror-prune-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DiscoverPageMirrorStore(directory: directory, maxMirrorCount: 1)
        await store.save(makeMirror(identity: "s1|推荐", sourceAlias: "s1"))
        await store.save(makeMirror(identity: "s1|榜单", sourceAlias: "s1"))
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
    }

    @Test func genericDiskSnapshotStoreValidatesFingerprintAndIsolatesPartitions() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("disk-snapshot-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DiskSnapshotStore<TestSnapshotPayload>(namespace: "unused", directory: directory)
        let savedAt = Date(timeIntervalSince1970: 1_000)
        await store.save(
            TestSnapshotPayload(text: "第一版"),
            forKey: "k1", partition: "p1", fingerprint: "fp1", savedAt: savedAt
        )

        let hit = await store.record(forKey: "k1", partition: "p1", fingerprint: "fp1")
        #expect(hit?.payload.text == "第一版")
        #expect(hit?.savedAt == savedAt)

        // 指纹不匹配：按失效处理并删掉文件。
        let stale = await store.record(forKey: "k1", partition: "p1", fingerprint: "fp2")
        #expect(stale == nil)
        let gone = await store.record(forKey: "k1", partition: "p1", fingerprint: "fp1")
        #expect(gone == nil)

        // 分区隔离：删除 p1 不影响 p2。
        await store.save(TestSnapshotPayload(text: "p1"), forKey: "a", partition: "p1", fingerprint: "f", savedAt: savedAt)
        await store.save(TestSnapshotPayload(text: "p2"), forKey: "a", partition: "p2", fingerprint: "f", savedAt: savedAt)
        await store.removeAll(partition: "p1")
        let removed = await store.record(forKey: "a", partition: "p1", fingerprint: "f")
        let kept = await store.record(forKey: "a", partition: "p2", fingerprint: "f")
        #expect(removed == nil)
        #expect(kept?.payload.text == "p2")
    }

    // MARK: - 发现页流程

    @Test @MainActor func expiredMirrorShowsFirstThenAppliesRevalidatedNewContent() async throws {
        let mirrorDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("discover-mirror-vm-\(UUID().uuidString)", isDirectory: true)
        let mirrorStore = DiscoverPageMirrorStore(directory: mirrorDirectory)
        let gate = MirrorRunnerGate()
        let runner = MirrorStubRunner(steps: [
            MirrorStubStep(outcome: .items([Self.makeItem("新书A"), Self.makeItem("新书B")]), gate: gate)
        ])
        let harness = try await makeHarness(alias: "xbs-mirror-a", runner: runner, mirrorStore: mirrorStore)
        defer { cleanUp(harness: harness, mirrorDirectory: mirrorDirectory) }

        let requestKey = try Self.requestKey(for: harness.source)
        let fingerprints = harness.viewModel.mirrorFingerprints(for: harness.source)
        await mirrorStore.save(DiscoverPageMirror(
            identity: requestKey.mirrorIdentity,
            sourceAlias: harness.source.alias,
            ruleFingerprint: fingerprints.rule,
            authFingerprint: fingerprints.auth,
            savedAt: Date(timeIntervalSinceNow: -25 * 60 * 60),
            items: [Self.makeItem("旧书A")],
            canLoadMore: true,
            fallbackTrace: []
        ))

        await harness.viewModel.load()
        #expect(harness.viewModel.items.map(\.bookName) == ["旧书A"])
        #expect(harness.viewModel.mirrorNotice == nil)

        await gate.release()
        await Self.waitUntil { harness.viewModel.items.map(\.bookName) == ["新书A", "新书B"] }
        #expect(harness.viewModel.items.map(\.bookName) == ["新书A", "新书B"])
        #expect(harness.viewModel.mirrorNotice == nil)

        let refreshed = await mirrorStore.mirror(
            identity: requestKey.mirrorIdentity,
            sourceAlias: harness.source.alias,
            ruleFingerprint: fingerprints.rule,
            authFingerprint: fingerprints.auth
        )
        #expect((refreshed?.items.map(\.bookName) ?? []) == ["新书A", "新书B"])
        #expect(refreshed?.isExpired(at: Date(), ttl: 24 * 60 * 60) == false)
        await harness.database.closeForAppReset()
    }

    @Test @MainActor func revalidationWithoutNewContentKeepsListAndRefreshesMirrorTime() async throws {
        let mirrorDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("discover-mirror-same-\(UUID().uuidString)", isDirectory: true)
        let mirrorStore = DiscoverPageMirrorStore(directory: mirrorDirectory)
        let gate = MirrorRunnerGate()
        let runner = MirrorStubRunner(steps: [
            MirrorStubStep(outcome: .items([Self.makeItem("旧书A")]), gate: gate)
        ])
        let harness = try await makeHarness(alias: "xbs-mirror-same", runner: runner, mirrorStore: mirrorStore)
        defer { cleanUp(harness: harness, mirrorDirectory: mirrorDirectory) }

        let requestKey = try Self.requestKey(for: harness.source)
        let fingerprints = harness.viewModel.mirrorFingerprints(for: harness.source)
        let oldSavedAt = Date(timeIntervalSinceNow: -25 * 60 * 60)
        await mirrorStore.save(DiscoverPageMirror(
            identity: requestKey.mirrorIdentity,
            sourceAlias: harness.source.alias,
            ruleFingerprint: fingerprints.rule,
            authFingerprint: fingerprints.auth,
            savedAt: oldSavedAt,
            items: [Self.makeItem("旧书A")],
            canLoadMore: false,
            fallbackTrace: []
        ))

        await harness.viewModel.load()
        #expect(harness.viewModel.items.map(\.bookName) == ["旧书A"])
        await gate.release()

        // 校验完成后镜像时间刷新（内容没变，界面不动）。
        let deadline = Date().addingTimeInterval(3)
        var latestSavedAt = oldSavedAt
        while Date() < deadline {
            let current = await mirrorStore.mirror(
                identity: requestKey.mirrorIdentity,
                sourceAlias: harness.source.alias,
                ruleFingerprint: fingerprints.rule,
                authFingerprint: fingerprints.auth
            )
            latestSavedAt = current?.savedAt ?? .distantPast
            if latestSavedAt > oldSavedAt { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(latestSavedAt > oldSavedAt)
        #expect(harness.viewModel.items.map(\.bookName) == ["旧书A"])
        #expect(harness.viewModel.mirrorNotice == nil)
        await harness.database.closeForAppReset()
    }

    @Test @MainActor func revalidationFailureKeepsMirrorAndShowsNotice() async throws {
        let mirrorDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("discover-mirror-fail-\(UUID().uuidString)", isDirectory: true)
        let mirrorStore = DiscoverPageMirrorStore(directory: mirrorDirectory)
        let gate = MirrorRunnerGate()
        let runner = MirrorStubRunner(steps: [
            MirrorStubStep(outcome: .failure("offline"), gate: gate)
        ])
        let harness = try await makeHarness(alias: "xbs-mirror-fail", runner: runner, mirrorStore: mirrorStore)
        defer { cleanUp(harness: harness, mirrorDirectory: mirrorDirectory) }

        let requestKey = try Self.requestKey(for: harness.source)
        let fingerprints = harness.viewModel.mirrorFingerprints(for: harness.source)
        await mirrorStore.save(DiscoverPageMirror(
            identity: requestKey.mirrorIdentity,
            sourceAlias: harness.source.alias,
            ruleFingerprint: fingerprints.rule,
            authFingerprint: fingerprints.auth,
            savedAt: Date(timeIntervalSinceNow: -25 * 60 * 60),
            items: [Self.makeItem("旧书A")],
            canLoadMore: true,
            fallbackTrace: []
        ))

        await harness.viewModel.load()
        #expect(harness.viewModel.items.map(\.bookName) == ["旧书A"])
        await gate.release()
        await Self.waitUntil { harness.viewModel.mirrorNotice != nil }
        #expect(harness.viewModel.items.map(\.bookName) == ["旧书A"])
        #expect(harness.viewModel.mirrorNotice != nil)
        await harness.database.closeForAppReset()
    }

    @Test @MainActor func manualRefreshClearsMirrorAndReloadsFresh() async throws {
        let mirrorDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("discover-mirror-refresh-\(UUID().uuidString)", isDirectory: true)
        let mirrorStore = DiscoverPageMirrorStore(directory: mirrorDirectory)
        let runner = MirrorStubRunner(steps: [
            MirrorStubStep(outcome: .items([Self.makeItem("刷新后")]), gate: nil)
        ])
        let harness = try await makeHarness(alias: "xbs-mirror-refresh", runner: runner, mirrorStore: mirrorStore)
        defer { cleanUp(harness: harness, mirrorDirectory: mirrorDirectory) }

        let requestKey = try Self.requestKey(for: harness.source)
        let fingerprints = harness.viewModel.mirrorFingerprints(for: harness.source)
        await mirrorStore.save(DiscoverPageMirror(
            identity: requestKey.mirrorIdentity,
            sourceAlias: harness.source.alias,
            ruleFingerprint: fingerprints.rule,
            authFingerprint: fingerprints.auth,
            savedAt: Date(timeIntervalSinceNow: -25 * 60 * 60),
            items: [Self.makeItem("旧书A")],
            canLoadMore: true,
            fallbackTrace: []
        ))

        await harness.viewModel.loadSourceCatalogIfNeeded()
        #expect(harness.viewModel.selectedSource?.alias == harness.source.alias)
        #expect(harness.viewModel.items.isEmpty)
        let callsBeforeRetry = await runner.calls()
        #expect(callsBeforeRetry == 0)

        // 下拉刷新按“重新加载”处理：不走旧页镜像，直接拉新结果并换上新镜像。
        await harness.viewModel.retryCurrentEntry()
        #expect(harness.viewModel.items.map(\.bookName) == ["刷新后"])
        let callsAfterRetry = await runner.calls()
        #expect(callsAfterRetry == 1)
        let mirror = await mirrorStore.mirror(
            identity: requestKey.mirrorIdentity,
            sourceAlias: harness.source.alias,
            ruleFingerprint: fingerprints.rule,
            authFingerprint: fingerprints.auth
        )
        #expect((mirror?.items.map(\.bookName) ?? []) == ["刷新后"])
        await harness.database.closeForAppReset()
    }

    // MARK: - 测试夹具

    private struct Harness {
        let viewModel: DiscoverViewModel
        let source: StoredSource
        let database: Database
        let defaults: UserDefaults
        let suiteName: String
        let filename: String
    }

    private static func makeItem(_ name: String, lastChapter: String? = nil) -> SearchBookItem {
        SearchBookItem(
            sourceID: "s1", sourceName: "香色镜像源", sourceType: "text", weight: 0,
            bookName: name, author: "作者", detailUrl: "https://xbs-mirror.example/book/\(name)",
            url: nil, cover: nil, desc: nil, category: nil, status: nil,
            lastChapterTitle: lastChapter, wordCount: nil
        )
    }

    private func makeMirror(
        identity: String = "s1|推荐",
        sourceAlias: String = "s1",
        savedAt: Date = Date(timeIntervalSince1970: 2_000_000_000)
    ) -> DiscoverPageMirror {
        DiscoverPageMirror(
            identity: identity,
            sourceAlias: sourceAlias,
            ruleFingerprint: "rule-a",
            authFingerprint: "auth-a",
            savedAt: savedAt,
            items: [Self.makeItem("甲")],
            canLoadMore: true,
            fallbackTrace: []
        )
    }

    private static func requestKey(for source: StoredSource) throws -> DiscoverBookWorldRequestKey {
        guard let entry = DiscoverFilterParser.entries(for: source.normalized).first else {
            throw ReaderError.storageFailure("测试书源没有发现入口")
        }
        return DiscoverBookWorldRequestKey(sourceAlias: source.alias, entry: entry, pageIndex: 1)
    }

    @MainActor
    private func makeHarness(
        alias: String,
        runner: MirrorStubRunner,
        mirrorStore: DiscoverPageMirrorStore
    ) async throws -> Harness {
        let filename = "discover-mirror-\(UUID().uuidString).sqlite"
        let database = Database(filename: filename)
        let repository = SQLiteSourceRepository(database: database)
        let draft = Self.makeNativeSource(alias: alias)
        _ = try await repository.upsert(draft)
        guard let source = try await repository.fetchSource(alias: alias) else {
            throw ReaderError.storageFailure("测试书源没有写入仓库")
        }
        let runtime = JSRuntime(
            environment: .current,
            cryptoBridge: CryptoBridge(),
            httpBridgeHandler: { _, _, _ in throw ReaderError.networkFailure("unused") }
        )
        let resolver = DiscoverEntryResolver(
            htmlXPathParser: HTMLXPathParser(),
            jsonPathParser: JSONPathParser(),
            javaScriptRuntime: runtime,
            urlNormalizer: URLNormalizer(),
            logger: nil
        )
        let suiteName = "discover-mirror-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw ReaderError.storageFailure("无法创建测试 UserDefaults")
        }
        let viewModel = DiscoverViewModel(
            sourceRepository: repository,
            fetchSourceBookWorldUseCase: FetchSourceBookWorldUseCase(sourceRepository: repository, runner: runner),
            discoverEntryResolver: resolver,
            userDefaults: defaults,
            mirrorStore: mirrorStore
        )
        return Harness(
            viewModel: viewModel,
            source: source,
            database: database,
            defaults: defaults,
            suiteName: suiteName,
            filename: filename
        )
    }

    private func cleanUp(harness: Harness, mirrorDirectory: URL) {
        harness.defaults.removePersistentDomain(forName: harness.suiteName)
        try? FileManager.default.removeItem(at: mirrorDirectory)
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("mtsk")
        if let directory {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(harness.filename + suffix))
            }
        }
    }

    private static func makeNativeSource(alias: String) -> StoredSource {
        let sourceURL = "https://\(alias).example"
        let rawAction = SourceAction(
            actionID: "bookWorld", parserID: "DOM", host: sourceURL, httpHeaders: nil, validConfig: nil,
            responseFormatType: "html", responseDecryptType: nil, jsParser: nil, requestInfo: "\(sourceURL)/list",
            list: nil, bookName: nil, title: nil, detailUrl: nil, url: nil, author: nil, cover: nil,
            desc: nil, cat: nil, status: nil, lastChapterTitle: nil, updateTime: nil, chapterListUrl: nil,
            content: nil, nextPageUrl: nil, moreKeys: nil
        )
        let rawSearchAction = SourceAction(
            actionID: "searchBook", parserID: "DOM", host: sourceURL, httpHeaders: nil, validConfig: nil,
            responseFormatType: "html", responseDecryptType: nil, jsParser: nil, requestInfo: "\(sourceURL)/search",
            list: nil, bookName: nil, title: nil, detailUrl: nil, url: nil, author: nil, cover: nil,
            desc: nil, cat: nil, status: nil, lastChapterTitle: nil, updateTime: nil, chapterListUrl: nil,
            content: nil, nextPageUrl: nil, moreKeys: nil
        )
        let normalizedAction = NormalizedSourceAction(
            actionID: "bookWorld", parserID: "DOM", host: sourceURL, httpHeaders: [:], validConfig: nil,
            responseFormatType: "html", responseDecryptType: nil, jsParser: nil, requestInfo: "\(sourceURL)/list",
            list: nil, bookName: nil, title: nil, detailUrl: nil, url: nil, author: nil, cover: nil,
            desc: nil, cat: nil, status: nil, lastChapterTitle: nil, updateTime: nil, chapterListUrl: nil,
            content: nil, nextPageUrl: nil, moreKeys: [:]
        )
        let normalizedSearchAction = NormalizedSourceAction(
            actionID: "searchBook", parserID: "DOM", host: sourceURL, httpHeaders: [:], validConfig: nil,
            responseFormatType: "html", responseDecryptType: nil, jsParser: nil, requestInfo: "\(sourceURL)/search",
            list: nil, bookName: nil, title: nil, detailUrl: nil, url: nil, author: nil, cover: nil,
            desc: nil, cat: nil, status: nil, lastChapterTitle: nil, updateTime: nil, chapterListUrl: nil,
            content: nil, nextPageUrl: nil, moreKeys: [:]
        )
        let bookSource = BookSource(
            sourceName: "香色镜像源", sourceUrl: sourceURL, sourceGroup: nil, sourceType: "text",
            enable: 1, weight: "1", miniAppVersion: nil, lastModifyTime: nil, httpHeaders: nil,
            searchBook: rawSearchAction, bookDetail: rawSearchAction, chapterList: rawSearchAction,
            chapterContent: rawSearchAction, bookWorld: ["推荐": rawAction], legadoSource: nil, loginUrl: nil
        )
        let normalized = NormalizedBookSource(
            alias: alias, sourceName: "香色镜像源", sourceUrl: sourceURL, sourceType: "text",
            isEnabled: true, weight: 1, miniAppVersion: nil, lastModifyTime: nil, httpHeaders: [:],
            searchBook: normalizedSearchAction, bookDetail: normalizedSearchAction,
            chapterList: normalizedSearchAction, chapterContent: normalizedSearchAction,
            bookWorld: ["推荐": normalizedAction], ruleEngine: "xiangse-adapter", legadoSource: nil
        )
        let rawJSON = (try? JSONEncoder().encode(bookSource))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return StoredSource(
            alias: alias, rawJSON: rawJSON,
            importedAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            source: bookSource, normalized: normalized
        )
    }

    @MainActor
    private static func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }
}

private actor MirrorRunnerGate {
    private var isReleased = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isReleased { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        isReleased = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }
}

private enum MirrorStubOutcome: Sendable {
    case items([SearchBookItem])
    case failure(String)
}

private struct MirrorStubStep: Sendable {
    let outcome: MirrorStubOutcome
    let gate: MirrorRunnerGate?
}

private struct TestSnapshotPayload: Codable, Equatable, Sendable {
    let text: String
}

private actor MirrorStubRunner: SourceActionRunning {
    private var steps: [MirrorStubStep]
    private var callCount = 0

    init(steps: [MirrorStubStep]) {
        self.steps = steps
    }

    func calls() -> Int {
        callCount
    }

    func runBookWorld(
        source: NormalizedBookSource,
        category: String,
        filterKey: String?,
        filterValue: String?,
        extraFilters: [String: String],
        actionOverride: NormalizedSourceAction?,
        pageIndex: Int
    ) async throws -> ([SearchBookItem], SourceRunReport) {
        callCount += 1
        let step = steps.isEmpty ? MirrorStubStep(outcome: .items([]), gate: nil) : steps.removeFirst()
        if let gate = step.gate {
            await gate.wait()
        }
        switch step.outcome {
        case .failure(let message):
            throw ReaderError.networkFailure(message)
        case .items(let items):
            let report = SourceRunReport(
                sourceID: source.alias,
                sourceName: source.sourceName,
                actionID: "bookWorld",
                success: true,
                runtimeEngine: "xbs",
                requestURL: source.sourceUrl,
                message: nil,
                elapsedMs: 1
            )
            return (items, report)
        }
    }

    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) {
        throw ReaderError.storageFailure("unused")
    }

    func runBookDetail(source: NormalizedBookSource, inputURL: String, book: [String: String]) async throws -> (BookDetailModel, SourceRunReport) {
        throw ReaderError.storageFailure("unused")
    }

    func runChapterList(source: NormalizedBookSource, inputURL: String, book: [String: String], runPreUpdateJs: Bool) async throws -> ([ChapterItem], SourceRunReport) {
        throw ReaderError.storageFailure("unused")
    }

    func runChapterContent(source: NormalizedBookSource, inputURL: String, maxPageCount: Int, nextChapterURL: String?, chapterTitle: String?, book: [String: String]) async throws -> (ChapterContentModel, SourceRunReport) {
        throw ReaderError.storageFailure("unused")
    }

    func runChapterReviews(source: NormalizedBookSource, chapterURL: String, title: String?, nextChapterURL: String?) async throws -> ([LegadoChapterReviewItem], SourceRunReport) {
        throw ReaderError.storageFailure("unused")
    }
}
