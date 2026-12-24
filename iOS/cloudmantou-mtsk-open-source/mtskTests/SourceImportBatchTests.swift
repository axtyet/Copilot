import Foundation
import XCTest
@testable import mtsk

final class SourceImportBatchTests: XCTestCase {
    private func makeItem(
        id: String = "1|站点|https://example.com",
        alias: String = "站点",
        status: SourceImportPreview.Item.Status = .new,
        inputAlias: String? = nil
    ) -> SourceImportPreview.Item {
        SourceImportPreview.Item(
            id: id,
            alias: alias,
            sourceName: "示例书源",
            sourceUrl: "https://example.com",
            status: status,
            inputAlias: inputAlias
        )
    }

    func testMergedPreviewScopesIDsAndSelectionPerFile() {
        let first = SourceImportPreview(
            items: [makeItem(id: "1|站点|https://example.com", alias: "站点", status: .new, inputAlias: "站点")],
            skipped: [.init(alias: "坏源A", reason: "not valid JSON")]
        )
        let second = SourceImportPreview(
            items: [makeItem(id: "1|站点|https://example.com", alias: "站点", status: .update, inputAlias: "站点")],
            skipped: [.init(alias: "坏源B", reason: "not valid JSON")]
        )

        let merged = SourceImportPreview.merged([
            (preview: first, fileName: "甲.xbs"),
            (preview: second, fileName: "乙.xbs")
        ])

        XCTAssertEqual(merged.items.count, 2)
        XCTAssertEqual(Set(merged.items.map(\.id)).count, 2, "不同文件里同序号的条目合并后 id 不能重复")
        XCTAssertEqual(merged.items.compactMap(\.payloadIndex), [0, 1])
        XCTAssertEqual(merged.items.compactMap(\.sourceFileName), ["甲.xbs", "乙.xbs"])
        XCTAssertNotEqual(merged.items[0].selectionAlias, merged.items[1].selectionAlias, "同名 alias 的选中键必须按文件区分")
        XCTAssertEqual(merged.skipped.count, 2)
        XCTAssertEqual(merged.newCount, 1)
        XCTAssertEqual(merged.updateCount, 1)

        let selected = Set(merged.items.map(\.selectionAlias))
        let grouped = SourceImportPreview.splitBatchSelection(selected)
        XCTAssertEqual(grouped[0], Set(["站点"]))
        XCTAssertEqual(grouped[1], Set(["站点"]))
    }

    func testSplitBatchSelectionMapsOnlySelectedFiles() {
        let first = SourceImportPreview(items: [makeItem(id: "1|甲|u", alias: "甲", inputAlias: "甲")])
        let second = SourceImportPreview(items: [makeItem(id: "1|乙|u", alias: "乙", inputAlias: "乙")])
        let merged = SourceImportPreview.merged([
            (preview: first, fileName: "a.json"),
            (preview: second, fileName: "b.json")
        ])

        let grouped = SourceImportPreview.splitBatchSelection([merged.items[1].selectionAlias])
        XCTAssertNil(grouped[0])
        XCTAssertEqual(grouped[1], Set(["乙"]))
    }

    func testSplitBatchSelectionKeepsUnscopedSingleFileKeysOnFirstPayload() {
        let grouped = SourceImportPreview.splitBatchSelection(["书源A", "书源B"])
        XCTAssertEqual(grouped[0], Set(["书源A", "书源B"]))
        XCTAssertEqual(grouped.count, 1)
    }

    func testMergedPreviewWithoutInputAliasFallsBackToAlias() throws {
        let preview = SourceImportPreview(items: [makeItem(alias: "回退名")])
        let merged = SourceImportPreview.merged([(preview: preview, fileName: nil)])
        let item = try XCTUnwrap(merged.items.first)
        XCTAssertEqual(item.selectionAlias, "0\u{1F}回退名")
        XCTAssertEqual(SourceImportPreview.splitBatchSelection([item.selectionAlias])[0], Set(["回退名"]))
    }

    func testMergedRulesPreviewConcatenatesRulesAndCounts() {
        let first = ReaderFilterRuleCodec.ImportPreview(
            rules: [ReaderFilterRule(name: "甲", pattern: "a", replacement: "")],
            unsupportedScriptCount: 1,
            invalidCount: 0
        )
        let second = ReaderFilterRuleCodec.ImportPreview(
            rules: [ReaderFilterRule(name: "乙", pattern: "b", replacement: "")],
            unsupportedScriptCount: 0,
            invalidCount: 2
        )

        let merged = ReaderFilterRuleCodec.ImportPreview.merged([first, second])
        XCTAssertEqual(merged.rules.map(\.name), ["甲", "乙"])
        XCTAssertEqual(merged.unsupportedScriptCount, 1)
        XCTAssertEqual(merged.invalidCount, 2)
        XCTAssertEqual(merged.skippedCount, 3)
    }

    func testImportReportMergingSumsCountsAndConcatenatesReports() {
        let lhs = SourceImportReport(
            importedCount: 2,
            updatedCount: 1,
            failedCount: 0,
            reports: [SourceValidationReport(sourceAlias: "a", passed: true, errors: [], warnings: [])]
        )
        let rhs = SourceImportReport(
            importedCount: 3,
            updatedCount: 0,
            failedCount: 1,
            reports: [SourceValidationReport(sourceAlias: "b", passed: false, errors: ["x"], warnings: [])]
        )

        let merged = lhs.merging(rhs)
        XCTAssertEqual(merged.importedCount, 5)
        XCTAssertEqual(merged.updatedCount, 1)
        XCTAssertEqual(merged.failedCount, 1)
        XCTAssertEqual(merged.reports.map(\.sourceAlias), ["a", "b"])
    }

    func testXBSImportCanonicalizesComicAndVideoSourceType() throws {
        // 香色导出的漫画/视频源可能把 sourceType 写成数字或 image/manga/picture 别名；
        // 不归一的话 BookSource 解码会失败，或入库时被 SourceNormalizer 降级成文本源。
        let cases: [(Any, String)] = [
            (2, "comic"), (4, "video"),
            ("image", "comic"), ("manga", "comic"), ("picture", "comic"),
            ("Comic", "comic"), ("2", "comic"), ("4", "video"), ("video", "video")
        ]
        let normalizer = SourceNormalizer()
        for (rawType, expected) in cases {
            let object: [String: Any] = [
                "sourceName": "香色 \(expected) 源",
                "sourceUrl": "https://example.com/\(expected)",
                "sourceType": rawType,
                "chapterContent": ["content": "content"]
            ]
            let importObject = XBSImportCompatibility.decodableCopy(of: object)
            XCTAssertEqual(importObject["sourceType"] as? String, expected, "sourceType=\(rawType)")

            let source = try LegadoSourceAdapter.decodeBookSource(from: importObject)
            XCTAssertEqual(source.sourceType, expected, "sourceType=\(rawType)")
            let normalized = normalizer.normalize(alias: "站点", source: source)
            XCTAssertEqual(normalized.sourceType, expected, "入库 sourceType 不应降级：\(rawType)")
        }
    }

    func testLegadoComicAndVideoSourcesKeepContentKind() throws {
        let normalizer = SourceNormalizer()
        for (bookSourceType, expected) in [(2, "comic"), (4, "video")] {
            let object: [String: Any] = [
                "bookSourceName": "阅读 \(expected) 源",
                "bookSourceUrl": "https://example.com/\(expected)",
                "bookSourceType": bookSourceType
            ]
            let source = try LegadoSourceAdapter.decodeBookSource(from: object)
            XCTAssertEqual(source.sourceType, expected)
            let normalized = normalizer.normalize(alias: "站点", source: source)
            XCTAssertEqual(normalized.sourceType, expected)
        }
    }
}
