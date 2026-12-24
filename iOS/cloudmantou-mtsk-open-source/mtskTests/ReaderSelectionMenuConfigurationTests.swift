import SwiftUI
import UIKit
import XCTest
@testable import mtsk

final class ReaderSelectionMenuConfigurationTests: XCTestCase {
    func testDefaultConfigurationEnablesAllNineItemsInOriginalOrder() {
        let config = ReaderSelectionMenuConfiguration.default
        XCTAssertEqual(config.enabledItems, [
            .readFromHere,
            .copy,
            .underline,
            .share,
            .writeNote,
            .configureRole,
            .lookupDictionary,
            .filterContent,
            .searchInBook
        ])
        XCTAssertTrue(config.isDefault)
    }

    func testMinimumOneItemMustRemainEnabled() {
        var config = ReaderSelectionMenuConfiguration.default
        for item in ReaderSelectionMenuItem.allCases where item != .copy {
            XCTAssertTrue(config.setEnabled(false, for: item))
        }
        XCTAssertEqual(config.enabledItems, [.copy])
        XCTAssertFalse(config.canDisable(.copy))
        XCTAssertFalse(config.setEnabled(false, for: .copy))
        XCTAssertEqual(config.enabledItems, [.copy])
    }

    func testReorderAndPersistenceRoundTrip() {
        let suiteName = "ReaderSelectionMenuConfigurationTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Failed to create isolated UserDefaults suite")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var config = ReaderSelectionMenuConfiguration.default
        // 将「词典」(index 6) 移到首位，并关闭「分享」
        config.move(fromOffsets: IndexSet(integer: 6), toOffset: 0)
        XCTAssertTrue(config.setEnabled(false, for: .share))
        config.save(to: defaults)

        let loaded = ReaderSelectionMenuConfiguration.current(defaults: defaults)
        XCTAssertEqual(loaded, config)
        XCTAssertEqual(loaded.enabledItems.first, .lookupDictionary)
        XCTAssertFalse(loaded.isEnabled(.share))

        // 重置恢复默认
        var reset = loaded
        reset.resetToDefault()
        XCTAssertEqual(reset, .default)
    }

    func testDecodeNormalizesUnknownMissingAndAllDisabledEntries() {
        // 所有项都被置为 false，外加未知项与缺失项
        let json = """
        {
          "entries": [
            { "item": "unknown_future_item", "isEnabled": true },
            { "item": "copy", "isEnabled": false },
            { "item": "underline", "isEnabled": false }
          ]
        }
        """
        let decoded = ReaderSelectionMenuConfiguration.decoded(from: json)
        // 缺失项按默认补全为启用，未知项安全忽略，共 7 项
        XCTAssertEqual(decoded.entries.count, ReaderSelectionMenuItem.allCases.count)
        XCTAssertFalse(decoded.isEnabled(.copy))
        XCTAssertFalse(decoded.isEnabled(.underline))
        XCTAssertTrue(decoded.isEnabled(.readFromHere))

        // 显式全部 9 项均为 false 时，自动兜底保留第 1 项为启用
        let allFalseJSON = """
        {
          "entries": [
            { "item": "copy", "isEnabled": false },
            { "item": "readFromHere", "isEnabled": false },
            { "item": "underline", "isEnabled": false },
            { "item": "share", "isEnabled": false },
            { "item": "writeNote", "isEnabled": false },
            { "item": "configureRole", "isEnabled": false },
            { "item": "lookupDictionary", "isEnabled": false },
            { "item": "filterContent", "isEnabled": false },
            { "item": "searchInBook", "isEnabled": false }
          ]
        }
        """
        let allFalseDecoded = ReaderSelectionMenuConfiguration.decoded(from: allFalseJSON)
        XCTAssertEqual(allFalseDecoded.enabledItems, [.copy])
    }

    func testExistingAnnotationModeFiltersUnderlineAndPreservesOrder() {
        var config = ReaderSelectionMenuConfiguration.default
        config.move(fromOffsets: IndexSet(integer: 6), toOffset: 0) // lookupDictionary 移到最前
        config.setEnabled(false, for: .share)

        let annotation = ReaderTextAnnotationItem(
            id: "ann-1",
            chapterID: "ch-1",
            chapterIndex: 0,
            range: NSRange(location: 0, length: 5),
            style: .wave,
            color: .terracotta,
            hasNote: true
        )
        let resolved = config.resolvedItems(for: .existingAnnotation(annotation))
        XCTAssertEqual(resolved, [
            .lookupDictionary,
            .readFromHere,
            .copy,
            .writeNote,
            .configureRole,
            .filterContent,
            .searchInBook
        ])
        XCTAssertFalse(resolved.contains(.underline))
        XCTAssertEqual(ReaderSelectionMenuItem.writeNote.title(for: .existingAnnotation(annotation)), "改笔记")

        // 本地书过滤掉不支持的「搜索」，保留「净化」
        var localSupported = Set(ReaderSelectionMenuItem.allCases)
        localSupported.remove(.searchInBook)
        let localResolved = config.resolvedItems(for: .newSelection, supportedItems: localSupported)
        XCTAssertTrue(localResolved.contains(.filterContent))
        XCTAssertFalse(localResolved.contains(.searchInBook))
    }

    @MainActor
    func testSelectionMenuBarRendersSingleScrollableRowAndAdaptiveWidth() {
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let anchor = CGRect(x: 80, y: 260, width: 160, height: 24)
        let bar = ReaderSelectionMenuBar()

        // 1. 全部 9 项在 390pt 标准屏上一次性单行渲染（无翻页箭头），超出容器时允许横向滚动
        bar.present(
            mode: .newSelection,
            around: anchor,
            in: container,
            safeAreaInsets: .zero,
            configuration: .default
        )
        XCTAssertEqual(bar.renderedActionIdentifiers, [
            "reader.selection.listen",
            "reader.selection.copy",
            "reader.selection.underline",
            "reader.selection.share",
            "reader.selection.note",
            "reader.selection.role",
            "reader.selection.dict",
            "reader.selection.filter",
            "reader.selection.search"
        ])
        XCTAssertTrue(bar.isActionRowScrollable)
        XCTAssertTrue(bar.isStyleRowHidden)
        let fullWidth = bar.frame.width

        // 2. 只开启 2 项时，胶囊宽度应明显收缩自适应，且无需滚动
        var minimal = ReaderSelectionMenuConfiguration.default
        for item in ReaderSelectionMenuItem.allCases where item != .copy && item != .underline {
            minimal.setEnabled(false, for: item)
        }
        bar.present(
            mode: .newSelection,
            around: anchor,
            in: container,
            safeAreaInsets: .zero,
            configuration: minimal
        )
        XCTAssertEqual(bar.renderedActionIdentifiers, [
            "reader.selection.copy",
            "reader.selection.underline"
        ])
        XCTAssertFalse(bar.isActionRowScrollable)
        XCTAssertLessThan(bar.frame.width, fullWidth)

        // 3. 已有划线模式：即使只留「划线」，也固定保留「删划线」与样式条
        var onlyUnderline = ReaderSelectionMenuConfiguration.default
        for item in ReaderSelectionMenuItem.allCases where item != .underline {
            onlyUnderline.setEnabled(false, for: item)
        }
        let annotation = ReaderTextAnnotationItem(
            id: "ann-2",
            chapterID: "ch-1",
            chapterIndex: 0,
            range: NSRange(location: 2, length: 4),
            style: .underline,
            color: .cerulean,
            hasNote: false
        )
        bar.present(
            mode: .existingAnnotation(annotation),
            around: anchor,
            in: container,
            safeAreaInsets: .zero,
            configuration: onlyUnderline
        )
        XCTAssertEqual(bar.renderedActionIdentifiers, ["reader.selection.delete"])
        XCTAssertFalse(bar.isStyleRowHidden)
    }

    func testSelectionMenuSettingKeyRegisteredForBackup() {
        XCTAssertEqual(
            BackupConstants.settingKinds[ReaderSelectionMenuConfiguration.storageKey],
            .string
        )
    }

    func testLocalSelectionMenuFallsBackToCopyWithoutMutatingGlobalConfig() {
        var onlySearch = ReaderSelectionMenuConfiguration.default
        // 把「搜索」移到首位并仅启用「搜索」，验证兜底不破坏全局排序与开关
        onlySearch.move(fromOffsets: IndexSet(integer: 8), toOffset: 0)
        for item in ReaderSelectionMenuItem.allCases where item != .searchInBook {
            XCTAssertTrue(onlySearch.setEnabled(false, for: item))
        }
        let originalEntries = onlySearch.entries
        let originalEnabled = onlySearch.enabledItems
        XCTAssertEqual(originalEnabled, [.searchInBook])

        var localTextSupported = Set(ReaderSelectionMenuItem.allCases)
        localTextSupported.remove(.searchInBook)

        XCTAssertEqual(
            onlySearch.resolvedItems(for: .newSelection, supportedItems: localTextSupported),
            [.copy]
        )
        XCTAssertTrue(onlySearch.usesFallbackForNewSelection(supportedItems: localTextSupported))
        XCTAssertEqual(onlySearch.entries, originalEntries)
        XCTAssertEqual(onlySearch.enabledItems, originalEnabled)
        XCTAssertEqual(onlySearch.resolvedItems(for: .newSelection), [.searchInBook])
        XCTAssertFalse(onlySearch.usesFallbackForNewSelection())

        // 本地 PDF 同时剔除「搜索」与「净化」时，仅开启这两项也应临时提供「复制」
        var onlySearchAndFilter = ReaderSelectionMenuConfiguration.default
        for item in ReaderSelectionMenuItem.allCases where item != .searchInBook && item != .filterContent {
            XCTAssertTrue(onlySearchAndFilter.setEnabled(false, for: item))
        }
        let originalPDFEntries = onlySearchAndFilter.entries
        var localPDFSupported = localTextSupported
        localPDFSupported.remove(.filterContent)

        XCTAssertEqual(
            onlySearchAndFilter.resolvedItems(for: .newSelection, supportedItems: localPDFSupported),
            [.copy]
        )
        XCTAssertTrue(onlySearchAndFilter.usesFallbackForNewSelection(supportedItems: localPDFSupported))
        XCTAssertEqual(onlySearchAndFilter.entries, originalPDFEntries)
        XCTAssertEqual(onlySearchAndFilter.enabledItems, [.filterContent, .searchInBook])

        // 若受限环境连「复制」也不支持，则按默认顺序稳定回退到首个支持项；空支持集返回空数组
        let nonCopySupported: Set<ReaderSelectionMenuItem> = [.lookupDictionary, .share]
        XCTAssertEqual(
            onlySearch.resolvedItems(for: .newSelection, supportedItems: nonCopySupported),
            [.share]
        )
        XCTAssertTrue(onlySearch.usesFallbackForNewSelection(supportedItems: nonCopySupported))
        XCTAssertEqual(
            onlySearch.resolvedItems(for: .newSelection, supportedItems: []),
            []
        )
        XCTAssertFalse(onlySearch.usesFallbackForNewSelection(supportedItems: []))

        // 已有划线模式已有固定「删划线」与样式条，不应额外注入「复制」
        let annotation = ReaderTextAnnotationItem(
            id: "ann-local-fallback",
            chapterID: "ch-1",
            chapterIndex: 0,
            range: NSRange(location: 0, length: 4),
            style: .wave,
            color: .terracotta,
            hasNote: false
        )
        XCTAssertEqual(
            onlySearch.resolvedItems(for: .existingAnnotation(annotation), supportedItems: localTextSupported),
            []
        )
        XCTAssertEqual(
            onlySearchAndFilter.resolvedItems(for: .existingAnnotation(annotation), supportedItems: localPDFSupported),
            []
        )
    }

    @MainActor
    func testSelectionMenuBarLocalFallbackAndExistingAnnotationBehavior() {
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let anchor = CGRect(x: 80, y: 260, width: 160, height: 24)
        let bar = ReaderSelectionMenuBar()

        var onlySearch = ReaderSelectionMenuConfiguration.default
        for item in ReaderSelectionMenuItem.allCases where item != .searchInBook {
            onlySearch.setEnabled(false, for: item)
        }
        var localTextSupported = Set(ReaderSelectionMenuItem.allCases)
        localTextSupported.remove(.searchInBook)

        // 本地 TXT/EPUB 仅启用「搜索」：新选区菜单栏临时提供「复制」
        bar.present(
            mode: .newSelection,
            around: anchor,
            in: container,
            safeAreaInsets: .zero,
            configuration: onlySearch,
            supportedItems: localTextSupported
        )
        XCTAssertFalse(bar.isHidden)
        XCTAssertEqual(bar.renderedActionIdentifiers, ["reader.selection.copy"])
        XCTAssertTrue(bar.isStyleRowHidden)

        // 本地 PDF 仅启用「搜索」+「净化」：新选区菜单栏临时提供「复制」
        var onlySearchAndFilter = ReaderSelectionMenuConfiguration.default
        for item in ReaderSelectionMenuItem.allCases where item != .searchInBook && item != .filterContent {
            onlySearchAndFilter.setEnabled(false, for: item)
        }
        var localPDFSupported = localTextSupported
        localPDFSupported.remove(.filterContent)
        bar.present(
            mode: .newSelection,
            around: anchor,
            in: container,
            safeAreaInsets: .zero,
            configuration: onlySearchAndFilter,
            supportedItems: localPDFSupported
        )
        XCTAssertFalse(bar.isHidden)
        XCTAssertEqual(bar.renderedActionIdentifiers, ["reader.selection.copy"])
        XCTAssertTrue(bar.isStyleRowHidden)

        // 已有划线模式：即使所有启用项均在当前场景不可用，仍保留「删划线」与样式条
        let annotation = ReaderTextAnnotationItem(
            id: "ann-local-1",
            chapterID: "ch-1",
            chapterIndex: 0,
            range: NSRange(location: 1, length: 5),
            style: .underline,
            color: .sage,
            hasNote: false
        )
        bar.present(
            mode: .existingAnnotation(annotation),
            around: anchor,
            in: container,
            safeAreaInsets: .zero,
            configuration: onlySearch,
            supportedItems: localTextSupported
        )
        XCTAssertFalse(bar.isHidden)
        XCTAssertEqual(bar.renderedActionIdentifiers, ["reader.selection.delete"])
        XCTAssertFalse(bar.isStyleRowHidden)

        // 空支持集的新选区不会渲染零动作空胶囊
        bar.present(
            mode: .newSelection,
            around: anchor,
            in: container,
            safeAreaInsets: .zero,
            configuration: onlySearch,
            supportedItems: []
        )
        XCTAssertTrue(bar.isHidden)
        XCTAssertNil(bar.superview)
    }

    @MainActor
    func testLongPressSelectionKeyUnifiesWithEngineAndBackupWhitelist() {
        XCTAssertEqual(ReaderLongPressSelectionPreference.storageKey, "tr_useLongPress")
        XCTAssertEqual(
            ReaderLongPressSelectionPreference.storageKey,
            MTSKReadPageViewController.longPressSelectionDefaultsKey
        )
        XCTAssertEqual(
            ReaderLongPressSelectionPreference.toggleAccessibilityIdentifier,
            "reader.interaction.longPressSelectText"
        )
        XCTAssertEqual(
            BackupConstants.settingKinds[ReaderLongPressSelectionPreference.storageKey],
            .bool
        )
    }

    func testLongPressSelectionTrialKeyMigrationIsOneTimeAndIdempotent() throws {
        let suiteName = "ReaderLongPressSelectionPreferenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 1. 全新状态：默认开启，迁移无操作
        XCTAssertTrue(ReaderLongPressSelectionPreference.isEnabled(defaults: defaults))
        XCTAssertFalse(ReaderLongPressSelectionPreference.migrateLegacyTrialKeyIfNeeded(defaults: defaults))
        XCTAssertNil(defaults.object(forKey: ReaderLongPressSelectionPreference.storageKey))

        // 2. 已有旧正式键 false、未写试用键：保持 false 不被改写
        defaults.set(false, forKey: ReaderLongPressSelectionPreference.storageKey)
        XCTAssertFalse(ReaderLongPressSelectionPreference.migrateLegacyTrialKeyIfNeeded(defaults: defaults))
        XCTAssertFalse(ReaderLongPressSelectionPreference.isEnabled(defaults: defaults))

        // 3. 试用版写入 false 且正式键未设置：迁移至 tr_useLongPress 并删除试用键
        defaults.removePersistentDomain(forName: suiteName)
        defaults.set(false, forKey: ReaderLongPressSelectionPreference.legacyTrialStorageKey)
        XCTAssertTrue(ReaderLongPressSelectionPreference.migrateLegacyTrialKeyIfNeeded(defaults: defaults))
        XCTAssertFalse(ReaderLongPressSelectionPreference.isEnabled(defaults: defaults))
        XCTAssertEqual(defaults.object(forKey: ReaderLongPressSelectionPreference.storageKey) as? Bool, false)
        XCTAssertNil(defaults.object(forKey: ReaderLongPressSelectionPreference.legacyTrialStorageKey))
        // 再次调用为幂等无操作
        XCTAssertFalse(ReaderLongPressSelectionPreference.migrateLegacyTrialKeyIfNeeded(defaults: defaults))

        // 4. 正式键与试用键分叉（正式键 true，试用键 false）：以试用版最新开关为准并删除试用键
        defaults.set(true, forKey: ReaderLongPressSelectionPreference.storageKey)
        defaults.set(false, forKey: ReaderLongPressSelectionPreference.legacyTrialStorageKey)
        XCTAssertTrue(ReaderLongPressSelectionPreference.migrateLegacyTrialKeyIfNeeded(defaults: defaults))
        XCTAssertFalse(ReaderLongPressSelectionPreference.isEnabled(defaults: defaults))
        XCTAssertNil(defaults.object(forKey: ReaderLongPressSelectionPreference.legacyTrialStorageKey))

        // 5. 正式键 false，用户在试用版重新打开（试用键 true）：迁移回 true 并清理试用键
        defaults.set(false, forKey: ReaderLongPressSelectionPreference.storageKey)
        defaults.set(true, forKey: ReaderLongPressSelectionPreference.legacyTrialStorageKey)
        XCTAssertTrue(ReaderLongPressSelectionPreference.migrateLegacyTrialKeyIfNeeded(defaults: defaults))
        XCTAssertTrue(ReaderLongPressSelectionPreference.isEnabled(defaults: defaults))
        XCTAssertNil(defaults.object(forKey: ReaderLongPressSelectionPreference.legacyTrialStorageKey))

        // 6. 迁移完成后后续仅通过 tr_useLongPress 修改（或备份恢复），不会再被旧键干扰
        defaults.set(false, forKey: ReaderLongPressSelectionPreference.storageKey)
        XCTAssertFalse(ReaderLongPressSelectionPreference.migrateLegacyTrialKeyIfNeeded(defaults: defaults))
        XCTAssertFalse(ReaderLongPressSelectionPreference.isEnabled(defaults: defaults))
    }

    @MainActor
    func testSelectionMenuBarAlignsIconsAndLabelsUniformlyAcrossSymbols() throws {
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let anchor = CGRect(x: 80, y: 260, width: 160, height: 24)
        let bar = ReaderSelectionMenuBar()

        func assertUniformAlignment(expectedCount: Int) throws {
            bar.layoutIfNeeded()
            let iconFrames = bar.renderedActionIconFramesInBar
            let labelFrames = bar.renderedActionLabelFramesInBar
            XCTAssertEqual(iconFrames.count, expectedCount)
            XCTAssertEqual(labelFrames.count, expectedCount)

            let firstIcon = try XCTUnwrap(iconFrames.first)
            let firstLabel = try XCTUnwrap(labelFrames.first)
            XCTAssertEqual(firstIcon.height, ReaderSelectionMenuMetrics.iconSlotHeight, accuracy: 0.5)

            for (iconFrame, labelFrame) in zip(iconFrames, labelFrames) {
                XCTAssertEqual(iconFrame.height, ReaderSelectionMenuMetrics.iconSlotHeight, accuracy: 0.5)
                XCTAssertEqual(iconFrame.midY, firstIcon.midY, accuracy: 0.5)
                XCTAssertEqual(labelFrame.minY, firstLabel.minY, accuracy: 0.5)
                XCTAssertEqual(labelFrame.midY, firstLabel.midY, accuracy: 0.5)
                XCTAssertEqual(labelFrame.maxY, firstLabel.maxY, accuracy: 0.5)
                XCTAssertEqual(iconFrame.midX, labelFrame.midX, accuracy: 0.5)
            }
        }

        // 新选区：包含全部 9 个不同高度的 SF Symbol（如 underline / book vs square.and.arrow.up / doc.on.doc）
        bar.present(
            mode: .newSelection,
            around: anchor,
            in: container,
            safeAreaInsets: .zero,
            configuration: .default
        )
        try assertUniformAlignment(expectedCount: ReaderSelectionMenuItem.allCases.count)

        // 已有划线：包含固定追加的「删划线」（trash）
        let annotation = ReaderTextAnnotationItem(
            id: "ann-align-1",
            chapterID: "ch-1",
            chapterIndex: 0,
            range: NSRange(location: 0, length: 4),
            style: .wave,
            color: .terracotta,
            hasNote: false
        )
        bar.present(
            mode: .existingAnnotation(annotation),
            around: anchor,
            in: container,
            safeAreaInsets: .zero,
            configuration: .default
        )
        try assertUniformAlignment(expectedCount: ReaderSelectionMenuItem.allCases.count)

        // 验证 SwiftUI 实时预览组件可直接构造并复用共享尺寸常量
        _ = ReaderSelectionMenuPreviewBar(configuration: .default, showsExistingAnnotation: false)
    }
}
