import XCTest
@testable import mtsk

final class ReaderBottomMenuConfigurationTests: XCTestCase {
    func testDefaultConfigurationShowsExistingBottomItemsAndKeepsCandidatesHidden() {
        let config = ReaderBottomMenuConfiguration.default
        XCTAssertEqual(config.enabledItems, [.catalog, .cache, .settings, .sourceSwitch])
        XCTAssertEqual(config.hiddenItems, [.pageTurn, .more, .refresh, .autoRead, .search, .dialogueHighlight])
        XCTAssertTrue(config.isDefault)
    }

    func testEnableAndDisableMovesItemsBetweenSections() {
        var config = ReaderBottomMenuConfiguration.default
        XCTAssertTrue(config.setEnabled(false, for: .cache))
        XCTAssertEqual(config.enabledItems, [.catalog, .settings, .sourceSwitch])
        XCTAssertEqual(config.hiddenItems, [.pageTurn, .more, .refresh, .autoRead, .search, .dialogueHighlight, .cache])

        // 加入候选功能：追加到菜单末尾
        XCTAssertTrue(config.setEnabled(true, for: .more))
        XCTAssertEqual(config.enabledItems, [.catalog, .settings, .sourceSwitch, .more])
        XCTAssertEqual(config.hiddenItems, [.pageTurn, .refresh, .autoRead, .search, .dialogueHighlight, .cache])

        // 重复设置同一状态不产生变化
        XCTAssertFalse(config.setEnabled(true, for: .more))
        XCTAssertFalse(config.setEnabled(false, for: .pageTurn))
    }

    func testAtLeastOneBottomItemMustRemainEnabled() {
        var config = ReaderBottomMenuConfiguration.default
        XCTAssertTrue(config.setEnabled(false, for: .cache))
        XCTAssertTrue(config.setEnabled(false, for: .settings))
        XCTAssertTrue(config.setEnabled(false, for: .sourceSwitch))
        XCTAssertEqual(config.enabledItems, [.catalog])
        XCTAssertFalse(config.canDisable(.catalog))
        XCTAssertFalse(config.setEnabled(false, for: .catalog))
        XCTAssertEqual(config.enabledItems, [.catalog])
        // 候选功能仍可继续加入
        XCTAssertTrue(config.canDisable(.more))
        XCTAssertTrue(config.setEnabled(true, for: .more))
        XCTAssertEqual(config.enabledItems, [.catalog, .more])
    }

    func testPersistenceRoundTripAndReset() {
        let suiteName = "ReaderBottomMenuConfigurationTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Failed to create isolated UserDefaults suite")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var config = ReaderBottomMenuConfiguration.default
        config.setEnabled(false, for: .sourceSwitch)
        config.setEnabled(true, for: .pageTurn)
        config.save(to: defaults)

        let loaded = ReaderBottomMenuConfiguration.current(defaults: defaults)
        XCTAssertEqual(loaded, config)
        XCTAssertEqual(loaded.enabledItems, [.catalog, .cache, .settings, .pageTurn])
        XCTAssertEqual(loaded.hiddenItems, [.more, .refresh, .autoRead, .search, .dialogueHighlight, .sourceSwitch])

        var reset = loaded
        reset.resetToDefault()
        XCTAssertEqual(reset, .default)
        XCTAssertTrue(reset.isDefault)
    }

    func testDecodeNormalizesUnknownMissingDuplicateAndMixedOrder() {
        // 未知项、重复项、候选功能排在已显示项之前，且缺少部分条目
        let json = """
        {"entries": [
            {"item": "more", "isEnabled": true},
            {"item": "unknownTab", "isEnabled": true},
            {"item": "settings", "isEnabled": true},
            {"item": "more", "isEnabled": false},
            {"item": "cache", "isEnabled": false}
        ]}
        """
        let decoded = ReaderBottomMenuConfiguration.decoded(from: json)
        // 已显示项按已有顺序排在前面，缺失条目按默认可见性追加；隐藏项排在最后
        XCTAssertEqual(decoded.enabledItems, [.more, .settings, .catalog, .sourceSwitch])
        XCTAssertEqual(decoded.hiddenItems, [.cache, .pageTurn, .refresh, .autoRead, .search, .dialogueHighlight])

        // 非法 JSON 回退默认配置
        XCTAssertEqual(ReaderBottomMenuConfiguration.decoded(from: "not-json"), .default)
        XCTAssertEqual(ReaderBottomMenuConfiguration.decoded(from: nil), .default)
    }

    func testBottomBarItemMappingUsesSharedAssetsAndInkSymbols() {
        for item in ReaderBottomMenuItem.allCases {
            let barItem = ReaderBottomBar.Item.onlineReader(item, isSelected: false, action: {})
            XCTAssertEqual(barItem.id, item.rawValue)
            XCTAssertEqual(barItem.title, item.title)
            XCTAssertEqual(barItem.systemImage, item.systemImage)
            if let systemImage = item.systemImage {
                // 无经典位图资源的新候选功能：纸墨与经典皮肤都使用 SF Symbol
                XCTAssertEqual(barItem.inkSymbol, systemImage, "新候选功能 \(item.rawValue) 的纸墨图标应直接使用 systemImage")
                XCTAssertEqual(barItem.assetName, "")
            } else {
                XCTAssertEqual(barItem.assetName, item.assetName)
                XCTAssertEqual(barItem.selectedAssetName, item.selectedAssetName)
                XCTAssertNotNil(InkReader.symbol(forAsset: barItem.assetName), "纸墨皮肤缺少 \(item.rawValue) 的图标映射")
            }
        }
        XCTAssertEqual(ReaderBottomBar.Item.onlineReader(.settings, isSelected: false, action: {}).text, "A")
        XCTAssertNil(ReaderBottomBar.Item.onlineReader(.more, isSelected: false, action: {}).text)
        XCTAssertEqual(ReaderBottomMenuItem.refresh.systemImage, "arrow.clockwise")
        XCTAssertEqual(ReaderBottomMenuItem.autoRead.systemImage, "play.circle")
        XCTAssertEqual(ReaderBottomMenuItem.search.systemImage, "text.magnifyingglass")
        XCTAssertEqual(ReaderBottomMenuItem.dialogueHighlight.systemImage, "text.quote")
        XCTAssertFalse(ReaderBottomMenuItem.refresh.isDefaultEnabled)
        XCTAssertFalse(ReaderBottomMenuItem.autoRead.isDefaultEnabled)
        XCTAssertFalse(ReaderBottomMenuItem.search.isDefaultEnabled)
        XCTAssertFalse(ReaderBottomMenuItem.dialogueHighlight.isDefaultEnabled)
    }

    func testMoveBeforeReordersWithinSectionAndAcrossSections() {
        var config = ReaderBottomMenuConfiguration.default
        // 区内排序：把「换源」拖到「缓存」之前
        XCTAssertTrue(config.move(.sourceSwitch, before: .cache))
        XCTAssertEqual(config.enabledItems, [.catalog, .sourceSwitch, .cache, .settings])
        XCTAssertEqual(config.hiddenItems, [.pageTurn, .more, .refresh, .autoRead, .search, .dialogueHighlight])

        // 跨区拖动：把已显示的「缓存」拖到候选的「翻页」之前 → 隐藏
        XCTAssertTrue(config.move(.cache, before: .pageTurn))
        XCTAssertEqual(config.enabledItems, [.catalog, .sourceSwitch, .settings])
        XCTAssertEqual(config.hiddenItems, [.cache, .pageTurn, .more, .refresh, .autoRead, .search, .dialogueHighlight])

        // 跨区拖回：把候选的「更多」拖到已显示的「设置」之前 → 显示
        XCTAssertTrue(config.move(.more, before: .settings))
        XCTAssertEqual(config.enabledItems, [.catalog, .sourceSwitch, .more, .settings])
        XCTAssertEqual(config.hiddenItems, [.cache, .pageTurn, .refresh, .autoRead, .search, .dialogueHighlight])

        // 拖到自身不发生变化
        let unchanged = config
        XCTAssertFalse(config.move(.settings, before: .settings))
        XCTAssertEqual(config, unchanged)
    }

    func testMoveToEndSwitchesVisibilityAndAppends() {
        var config = ReaderBottomMenuConfiguration.default
        // 同区拖到末尾
        XCTAssertTrue(config.moveToEnd(.catalog, enabled: true))
        XCTAssertEqual(config.enabledItems, [.cache, .settings, .sourceSwitch, .catalog])

        // 候选功能拖到菜单末尾 → 显示
        XCTAssertTrue(config.moveToEnd(.more, enabled: true))
        XCTAssertEqual(config.enabledItems, [.cache, .settings, .sourceSwitch, .catalog, .more])

        // 已显示项拖到候选区末尾 → 隐藏
        XCTAssertTrue(config.moveToEnd(.cache, enabled: false))
        XCTAssertEqual(config.enabledItems, [.settings, .sourceSwitch, .catalog, .more])
        XCTAssertEqual(config.hiddenItems, [.pageTurn, .refresh, .autoRead, .search, .dialogueHighlight, .cache])
    }

    func testDragCannotHideLastEnabledBottomItem() {
        var config = ReaderBottomMenuConfiguration.default
        XCTAssertTrue(config.setEnabled(false, for: .cache))
        XCTAssertTrue(config.setEnabled(false, for: .settings))
        XCTAssertTrue(config.setEnabled(false, for: .sourceSwitch))
        XCTAssertEqual(config.enabledItems, [.catalog])
        let before = config

        // 最后一个已显示项不能拖入候选区（方块或空白处）
        XCTAssertFalse(config.move(.catalog, before: .more))
        XCTAssertFalse(config.moveToEnd(.catalog, enabled: false))
        XCTAssertEqual(config, before)

        // 候选功能仍可拖到已显示项之前或之后加入
        XCTAssertTrue(config.move(.pageTurn, before: .catalog))
        XCTAssertEqual(config.enabledItems, [.pageTurn, .catalog])
    }
}
