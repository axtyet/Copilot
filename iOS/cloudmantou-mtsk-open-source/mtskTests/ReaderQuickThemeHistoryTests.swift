import Foundation
import XCTest
@testable import mtsk

@MainActor
final class ReaderQuickThemeHistoryTests: XCTestCase {
    func testShortcutOrderUsesDefaultOrderWhenNothingRecorded() throws {
        let suite = "ReaderQuickThemeHistory.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(ReaderQuickThemeHistory.orderedShortcutIndexes(from: defaults), [3, 0, 1, 9, 8])
        let choices = ReaderQuickThemeChoice.shortcuts(
            current: ReaderThemeOption.option(forStorageIndex: 12),
            defaults: defaults
        )
        XCTAssertEqual(choices.map(\.title), ["羊皮纸", "白色", "护眼绿", "舒适", "浅灰纹理", "更多"])
        XCTAssertTrue(choices.last?.opensThemePanel == true)
    }

    func testShortcutOrderMovesMostRecentlyUsedFirst() throws {
        let suite = "ReaderQuickThemeHistory.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        ReaderQuickThemeHistory.recordUse(ofStorageIndex: 9, in: defaults)
        XCTAssertEqual(ReaderQuickThemeHistory.orderedShortcutIndexes(from: defaults), [9, 3, 0, 1, 8])

        ReaderQuickThemeHistory.recordUse(ofStorageIndex: 0, in: defaults)
        XCTAssertEqual(ReaderQuickThemeHistory.orderedShortcutIndexes(from: defaults), [0, 9, 3, 1, 8])

        // 重复使用同一张只移到最前，不产生重复项。
        ReaderQuickThemeHistory.recordUse(ofStorageIndex: 0, in: defaults)
        XCTAssertEqual(ReaderQuickThemeHistory.orderedShortcutIndexes(from: defaults), [0, 9, 3, 1, 8])

        let choices = ReaderQuickThemeChoice.shortcuts(
            current: ReaderThemeOption.option(forStorageIndex: 11),
            defaults: defaults
        )
        XCTAssertEqual(choices.map(\.theme.storageIndex), [0, 9, 3, 1, 8, 11])
        XCTAssertEqual(choices.last?.title, "更多")
        XCTAssertEqual(choices.last?.opensThemePanel, true)
    }

    func testRecentThemesJoinShortcutListAndCapAtEight() throws {
        let suite = "ReaderQuickThemeHistory.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // 用过的非默认主题排在最前，未用过的默认五张按默认顺序补在后面，最多 8 项。
        ReaderQuickThemeHistory.recordUse(ofStorageIndex: 12, in: defaults)
        XCTAssertEqual(ReaderQuickThemeHistory.orderedShortcutIndexes(from: defaults), [12, 3, 0, 1, 9, 8])

        ReaderQuickThemeHistory.recordUse(ofStorageIndex: 22, in: defaults)
        XCTAssertEqual(ReaderQuickThemeHistory.orderedShortcutIndexes(from: defaults), [22, 12, 3, 0, 1, 9, 8])

        ReaderQuickThemeHistory.recordUse(ofStorageIndex: 5, in: defaults)
        XCTAssertEqual(ReaderQuickThemeHistory.orderedShortcutIndexes(from: defaults), [5, 22, 12, 3, 0, 1, 9, 8])

        // 第 9 个主题挤掉最久未用/最靠后的默认项，总数仍为 8。
        ReaderQuickThemeHistory.recordUse(ofStorageIndex: 6, in: defaults)
        XCTAssertEqual(ReaderQuickThemeHistory.orderedShortcutIndexes(from: defaults), [6, 5, 22, 12, 3, 0, 1, 9])

        // 重新使用默认主题 1：移到最前，其余最近使用保留，补位默认项顺延。
        ReaderQuickThemeHistory.recordUse(ofStorageIndex: 1, in: defaults)
        XCTAssertEqual(ReaderQuickThemeHistory.orderedShortcutIndexes(from: defaults), [1, 6, 5, 22, 12, 3, 0, 9])
    }

    func testUnavailableThemesAreFilteredFromShortcutList() throws {
        let suite = "ReaderQuickThemeHistory.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // 自定义主题（负索引）与已删除主题不在可用列表里时会被跳过，并用默认壁纸补齐。
        ReaderQuickThemeHistory.recordUse(ofStorageIndex: -3, in: defaults)
        ReaderQuickThemeHistory.recordUse(ofStorageIndex: 22, in: defaults)
        ReaderQuickThemeHistory.recordUse(ofStorageIndex: 12, in: defaults)
        let available: Set<Int> = [0, 1, 3, 4, 5, 8, 9, 12]
        XCTAssertEqual(
            ReaderQuickThemeHistory.orderedShortcutIndexes(from: defaults, availableIndexes: available),
            [12, 3, 0, 1, 9, 8]
        )

        // 可用列表包含自定义主题时，按最近使用顺序保留（12 比 -3 更近使用），其余用默认壁纸补齐。
        XCTAssertEqual(
            ReaderQuickThemeHistory.orderedShortcutIndexes(from: defaults, availableIndexes: available.union([-3])),
            [12, -3, 3, 0, 1, 9, 8]
        )
    }

    func testStoredHistoryIsCapped() throws {
        let suite = "ReaderQuickThemeHistory.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        for index in 0..<40 {
            ReaderQuickThemeHistory.recordUse(ofStorageIndex: index, in: defaults)
        }
        let stored = defaults.array(forKey: ReaderQuickThemeHistory.defaultsKey)?.compactMap { ($0 as? NSNumber)?.intValue }
        XCTAssertEqual(stored?.count, 32)
        XCTAssertEqual(stored?.first, 39)
    }
}
