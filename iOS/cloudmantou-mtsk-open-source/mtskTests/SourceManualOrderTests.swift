import Foundation
import XCTest
@testable import mtsk

/// 书源手动排序：状态清单逐项断言。
/// 正常展示 / 排序模式门槛 / 跨区拖动钳制 / 落库失败回滚前提 /
/// 覆盖导入保留 / 导出写回 / 旧数据全 0 / 同网址多源 / 换源层级。
final class SourceManualOrderTests: XCTestCase {

    // MARK: - 纯逻辑

    func testRenumberedOrdersUsesStepAndDropsDuplicates() {
        let orders = SourceManualOrderPolicy.renumberedOrders(
            flattenedAliases: ["b", "a", "b", "", "c"]
        )
        XCTAssertEqual(orders.map(\.alias), ["b", "a", "c"])
        XCTAssertEqual(orders.map(\.order), [10, 20, 30])
    }

    func testMovedSectionIDsClampsCrossSectionDrag() {
        let sections = [["top1", "top2"], ["n1", "n2", "n3"]]
        // 跨区拖到 TOP：钳制回小说区首位，不改置顶归属。
        XCTAssertEqual(
            SourceManualOrderPolicy.movedSectionIDs(sections, fromSection: 1, fromRow: 2, toSection: 0, toRow: 0),
            [["top1", "top2"], ["n3", "n1", "n2"]]
        )
        // 区内正常移动。
        XCTAssertEqual(
            SourceManualOrderPolicy.movedSectionIDs(sections, fromSection: 0, fromRow: 0, toSection: 0, toRow: 1),
            [["top2", "top1"], ["n1", "n2", "n3"]]
        )
        // 源位置无效：原样返回，调用方不落库。
        XCTAssertEqual(
            SourceManualOrderPolicy.movedSectionIDs(sections, fromSection: 9, fromRow: 0, toSection: 0, toRow: 0),
            sections
        )
    }

    func testCanEnterSortModeFailClosed() {
        func can(
            filtered: Bool = false, editing: Bool = false,
            checking: Bool = false, importing: Bool = false, count: Int = 5
        ) -> Bool {
            SourceManualOrderPolicy.canEnterSortMode(
                isFiltered: filtered, isBatchEditing: editing,
                isCheckingSources: checking, isImporting: importing, sourceCount: count
            )
        }
        XCTAssertTrue(can())
        XCTAssertFalse(can(filtered: true), "筛选/搜索子集不许排序")
        XCTAssertFalse(can(editing: true), "批量编辑中不许排序")
        XCTAssertFalse(can(checking: true), "检测中完成回调会整表刷新")
        XCTAssertFalse(can(importing: true), "导入中不许排序")
        XCTAssertFalse(can(count: 1), "单个书源无需排序")
    }

    func testDisplayComparatorManualOrderThenLegacyFallback() {
        // 手动顺序压过权重。
        XCTAssertTrue(SourceManualOrderPolicy.isOrderedBefore(
            (customOrder: 10, weight: 0, name: "B"),
            (customOrder: 20, weight: 99, name: "A")
        ))
        // 旧数据全 0：权重降序、名称升序，与上线前显示一致。
        XCTAssertTrue(SourceManualOrderPolicy.isOrderedBefore(
            (customOrder: 0, weight: 5, name: "B"),
            (customOrder: 0, weight: 1, name: "A")
        ))
        XCTAssertTrue(SourceManualOrderPolicy.isOrderedBefore(
            (customOrder: 0, weight: 5, name: "A"),
            (customOrder: 0, weight: 5, name: "B")
        ))
    }

    func testSectionModelsFollowManualOrderIncludingPinned() {
        let sources = [
            makeSummary(alias: "n1", weight: 99, customOrder: 30),
            makeSummary(alias: "n2", weight: 0, customOrder: 10),
            makeSummary(alias: "top1", weight: 0, customOrder: 20),
            makeSummary(alias: "top2", weight: 99, customOrder: 5)
        ]
        let sections = SiteManagerSourceCollection(sources)
            .sectionModels(pinnedTopIDs: ["top1", "top2"])
        XCTAssertEqual(sections[0].sources.map(\.alias), ["top2", "top1"], "TOP 区内部按手动顺序")
        XCTAssertEqual(sections[1].sources.map(\.alias), ["n2", "n1"], "小说区按手动顺序，不看权重")
    }

    // MARK: - 仓储落库

    func testUpdateCustomOrdersPersistsAndRejectsMissingAlias() async throws {
        let (database, cleanup) = try makeTempDatabase(prefix: "manual-order")
        defer { cleanup() }
        let repository = SQLiteSourceRepository(database: database)
        for alias in ["a", "b", "c"] {
            _ = try await repository.upsert(makeStoredSource(alias: alias, rawJSON: "{}"))
        }
        try await repository.updateCustomOrders([("c", 10), ("a", 20), ("b", 30)])
        let summaries = try await repository.fetchSummaries()
        XCTAssertEqual(summaries.map(\.alias), ["c", "a", "b"])
        XCTAssertEqual(summaries.map(\.customOrder), [10, 20, 30])

        // 任一 alias 不存在：整体失败，旧顺序不变。
        do {
            try await repository.updateCustomOrders([("a", 99), ("missing", 100)])
            XCTFail("missing alias must throw")
        } catch { }
        let after = try await repository.fetchSummaries()
        XCTAssertEqual(after.map(\.alias), ["c", "a", "b"])
        await database.closeForAppReset()
    }

    func testUpsertPreservesManualOrderAndAppendsNewSources() async throws {
        let (database, cleanup) = try makeTempDatabase(prefix: "manual-order-upsert")
        defer { cleanup() }
        let repository = SQLiteSourceRepository(database: database)
        _ = try await repository.upsert(makeStoredSource(alias: "a", rawJSON: legadoRawJSON(alias: "a")))
        _ = try await repository.upsert(makeStoredSource(alias: "b", rawJSON: legadoRawJSON(alias: "b")))
        // 未建立手动顺序时新源保持 0（旧显示不变）。
        var summaries = try await repository.fetchSummaries()
        XCTAssertEqual(summaries.map(\.customOrder), [0, 0])

        try await repository.updateCustomOrders([("b", 10), ("a", 20)])
        // 覆盖导入带不同 customOrder：保留已有手动顺序，不被文件冲掉。
        _ = try await repository.upsert(makeStoredSource(
            alias: "a", rawJSON: legadoRawJSON(alias: "a", customOrder: 1)
        ))
        summaries = try await repository.fetchSummaries()
        XCTAssertEqual(summaries.map(\.alias), ["b", "a"])
        XCTAssertEqual(summaries.map(\.customOrder), [10, 20])

        // 已建立手动顺序后新导入无 customOrder 的源追加末尾。
        _ = try await repository.upsert(makeStoredSource(alias: "c", rawJSON: legadoRawJSON(alias: "c")))
        summaries = try await repository.fetchSummaries()
        XCTAssertEqual(summaries.map(\.alias), ["b", "a", "c"])
        XCTAssertEqual(summaries.last?.customOrder, 30)

        // 新源显式带 customOrder（阅读导出再导入）：沿用文件值。
        _ = try await repository.upsert(makeStoredSource(
            alias: "d", rawJSON: legadoRawJSON(alias: "d", customOrder: 15)
        ))
        summaries = try await repository.fetchSummaries()
        XCTAssertEqual(summaries.map(\.alias), ["b", "d", "a", "c"])
        await database.closeForAppReset()
    }

    // MARK: - 导出写回

    func testExportWritesBackCustomOrder() throws {
        let source = makeStoredSource(
            alias: "a",
            rawJSON: #"{"bookSourceName":"A","bookSourceUrl":"https://a.example","customOrder":1}"#
        )
        let object = try XCTUnwrap(
            SourceExportBuilder.exportObject(for: source, customOrder: 42) as? [String: Any]
        )
        XCTAssertEqual(object["customOrder"] as? Int, 42)
        XCTAssertEqual(object["bookSourceName"] as? String, "A", "其余原始字段保留")

        // 未传手动顺序时原始 JSON 原样。
        let untouched = try XCTUnwrap(
            SourceExportBuilder.exportObject(for: source) as? [String: Any]
        )
        XCTAssertEqual(untouched["customOrder"] as? Int, 1)

        // 信封结构写进内层，与导入读取位置对齐。
        let enveloped = makeStoredSource(
            alias: "b",
            rawJSON: #"{"B":{"sourceName":"B","sourceUrl":"https://b.example"}}"#
        )
        let envelopeObject = try XCTUnwrap(
            SourceExportBuilder.exportObject(for: enveloped, customOrder: 7) as? [String: Any]
        )
        let nested = try XCTUnwrap(envelopeObject["B"] as? [String: Any])
        XCTAssertEqual(nested["customOrder"] as? Int, 7)
    }

    // MARK: - 备份恢复

    /// 旧备份无手动排序标记：同分区 A（权重 100）、B（权重 1）custom_order 全 0，
    /// 备份数组是 fetchAll 的 weight ASC（B→A）。恢复到空库不得固化反序，
    /// custom_order 保持 0，管理页仍按 weight DESC 展示 A→B。
    @MainActor
    func testLegacyBackupRestoreToEmptyLibraryKeepsLegacyDisplayOrder() async throws {
        let summaries = try await restoreSourcesToEmptyLibrary(
            sources: [
                makeStoredSource(alias: "b", rawJSON: "{}", weight: 1),
                makeStoredSource(alias: "a", rawJSON: "{}", weight: 100)
            ],
            manualOrder: nil
        )
        XCTAssertEqual(summaries.map(\.customOrder), [0, 0], "无标记不重编号固化")
        let sections = SiteManagerSourceCollection(summaries).sectionModels(pinnedTopIDs: [])
        XCTAssertEqual(sections[1].sources.map(\.alias), ["a", "b"], "仍按 weight DESC 展示")
    }

    /// 真正手动排序过的备份带标记：恢复到空库后保持手动序（压过权重）。
    @MainActor
    func testManualOrderBackupRestoreToEmptyLibraryKeepsManualOrder() async throws {
        let summaries = try await restoreSourcesToEmptyLibrary(
            sources: [
                makeStoredSource(alias: "a", rawJSON: "{}", weight: 100),
                makeStoredSource(alias: "b", rawJSON: "{}", weight: 1)
            ],
            manualOrder: ["b", "a"]
        )
        let sections = SiteManagerSourceCollection(summaries).sectionModels(pinnedTopIDs: [])
        XCTAssertEqual(sections[1].sources.map(\.alias), ["b", "a"], "保持手动顺序")
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: summaries.map { ($0.alias, $0.customOrder) }),
            ["b": 10, "a": 20]
        )
    }

    @MainActor
    private func restoreSourcesToEmptyLibrary(
        sources: [StoredSource],
        manualOrder: [String]?
    ) async throws -> [SourceSummary] {
        let suiteName = "SourceManualOrderTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let dbFilename = "manual-order-backup-\(UUID().uuidString).sqlite"
        let directory = try XCTUnwrap(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ).appendingPathComponent("mtsk")
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(
                    at: directory.appendingPathComponent(dbFilename + suffix)
                )
            }
        }
        let container = DependencyContainer(databaseFilename: dbFilename)
        var payload = LocalBackupArchivePayload()
        payload.sources = sources
        payload.sourceManualOrder = manualOrder
        var normalized = NormalizedLocalBackupData(payload: payload)
        normalized.sourcesValidated = true
        let prepared = PreparedLocalBackupRestore(
            fileName: "test.mtskarchive",
            exportedAt: Date(timeIntervalSince1970: 1_730_000_000),
            sourceFormat: .archive,
            descriptors: LocalBackupRestorePlanBuilder.buildDescriptors(for: normalized),
            normalized: normalized
        )
        let writer = LocalBackupModuleWriter(
            sourceRepository: container.sourceRepository,
            progressRepository: container.progressRepository,
            bookDataStore: container.backupBookDataStore,
            saveSearchHistoryUseCase: SaveSearchHistoryUseCase(defaults: defaults),
            localLibrary: nil,
            userDefaults: defaults,
            appearanceLibrary: nil
        )
        _ = await writer.restore(prepared: prepared, selectedItems: [.sources])
        return try await container.sourceRepository.fetchSummaries()
    }

    // MARK: - 换源层级

    func testAlternativeSourceOrderTierBelowScoresAboveWeight() {
        func candidate(
            _ id: String, bookScore: Int = 0, sourceScore: Int = 0,
            customOrder: Int?, weight: Int
        ) -> AlternativeSource {
            AlternativeSource(
                sourceID: id, sourceName: id, detailUrl: "https://\(id).example",
                weight: weight, customOrder: customOrder,
                bookScore: bookScore, sourceScore: sourceScore
            )
        }
        let sorted = sortedAlternativeSources([
            candidate("heavy", customOrder: 30, weight: 99),
            candidate("manualFirst", customOrder: 10, weight: 0),
            candidate("rated", bookScore: 1, customOrder: 99, weight: 0),
            candidate("legacy", customOrder: nil, weight: 50)
        ])
        XCTAssertEqual(
            sorted.map(\.sourceID),
            ["rated", "manualFirst", "heavy", "legacy"],
            "书评分最高；同分时手动顺序压过权重；旧快照 nil 该级垫底"
        )
    }

    func testAlternativeSourceDecodesLegacySnapshotWithoutCustomOrder() throws {
        let json = #"""
        {"sourceID":"a","sourceName":"A","detailUrl":"https://a.example","weight":1,
         "matchScore":2,"bookName":"书","bookScore":0,"sourceScore":0}
        """#
        let decoded = try JSONDecoder().decode(AlternativeSource.self, from: Data(json.utf8))
        XCTAssertNil(decoded.customOrder)
    }

    // MARK: - Helpers

    /// 真实导入的 raw_json 是合法 Legado 书源（至少含 bookSourceName/bookSourceUrl）。
    /// 覆盖导入时仓储要先解码旧行才能保留其 `custom_order`/`enable`，`{}` 这类占位
    /// JSON 解不出来，旧行会被当成新源。
    private func legadoRawJSON(alias: String, customOrder: Int? = nil) -> String {
        let order = customOrder.map { #","customOrder":\#($0)"# } ?? ""
        return #"{"bookSourceName":"\#(alias)","bookSourceUrl":"https://\#(alias).example"\#(order)}"#
    }

    private func makeSummary(alias: String, weight: Int = 0, customOrder: Int = 0) -> SourceSummary {
        var summary = SourceSummary(makeStoredSource(alias: alias, rawJSON: "{}", weight: weight))
        summary.customOrder = customOrder
        return summary
    }

    private func makeStoredSource(alias: String, rawJSON: String, weight: Int = 0) -> StoredSource {
        let url = "https://\(alias).example"
        let action = SourceAction(
            actionID: "searchBook", parserID: "Legado", host: url, httpHeaders: nil,
            validConfig: nil, responseFormatType: "json", responseDecryptType: nil, jsParser: nil,
            requestInfo: "\(url)/search", list: nil, bookName: nil, title: nil, detailUrl: nil,
            url: nil, author: nil, cover: nil, desc: nil, cat: nil, status: nil,
            lastChapterTitle: nil, updateTime: nil, chapterListUrl: nil, content: nil,
            nextPageUrl: nil, moreKeys: nil
        )
        let normalizedAction = NormalizedSourceAction(
            actionID: "searchBook", parserID: "Legado", host: url, httpHeaders: [:],
            validConfig: nil, responseFormatType: "json", responseDecryptType: nil, jsParser: nil,
            requestInfo: "\(url)/search", list: nil, bookName: nil, title: nil, detailUrl: nil,
            url: nil, author: nil, cover: nil, desc: nil, cat: nil, status: nil,
            lastChapterTitle: nil, updateTime: nil, chapterListUrl: nil, content: nil,
            nextPageUrl: nil, moreKeys: [:]
        )
        let bookSource = BookSource(
            sourceName: alias, sourceUrl: url, sourceGroup: nil, sourceType: "text",
            enable: 1, weight: String(weight), miniAppVersion: nil, lastModifyTime: nil,
            httpHeaders: nil, searchBook: action, bookDetail: action, chapterList: action,
            chapterContent: action, bookWorld: nil, legadoSource: nil, loginUrl: nil
        )
        let normalized = NormalizedBookSource(
            alias: alias, sourceName: alias, sourceUrl: url, sourceType: "text",
            isEnabled: true, weight: weight, miniAppVersion: nil, lastModifyTime: nil,
            httpHeaders: [:], searchBook: normalizedAction, bookDetail: normalizedAction,
            chapterList: normalizedAction, chapterContent: normalizedAction,
            bookWorld: [:], ruleEngine: "legado", legadoSource: nil
        )
        let now = Date(timeIntervalSince1970: 1_730_000_000)
        return StoredSource(
            alias: alias, rawJSON: rawJSON, importedAt: now, updatedAt: now,
            source: bookSource, normalized: normalized
        )
    }

    private func makeTempDatabase(prefix: String) throws -> (Database, () -> Void) {
        let filename = "\(prefix)-\(UUID().uuidString).sqlite"
        let directory = try XCTUnwrap(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ).appendingPathComponent("mtsk")
        let cleanup = {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(
                    at: directory.appendingPathComponent(filename + suffix)
                )
            }
        }
        return (Database(filename: filename), cleanup)
    }
}
