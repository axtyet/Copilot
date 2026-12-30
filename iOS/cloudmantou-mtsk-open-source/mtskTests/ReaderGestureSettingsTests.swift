import Foundation
import XCTest
@testable import mtsk

final class ReaderGestureSettingsTests: XCTestCase {
    func testComicPreferencesDoNotChangeTextReaderActions() throws {
        let name = "gesture-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        ReaderPopGestureMode.migrateComicPopGestureIfNeeded(defaults: defaults)
        defaults.set(2, forKey: ReaderPopGestureMode.comicPopGestureKey)
        XCTAssertEqual(ReaderSwipeGestureConfiguration.current(defaults: defaults).right, .none)

        defaults.removePersistentDomain(forName: name)
        defaults.set(2, forKey: "r_popGestureType")
        defaults.set("openCatalog", forKey: ReaderSwipeDirection.right.storageKey)
        ReaderPopGestureMode.migrateComicPopGestureIfNeeded(defaults: defaults)
        XCTAssertEqual(defaults.integer(forKey: ReaderPopGestureMode.comicPopGestureKey), 2)
        XCTAssertEqual(ReaderSwipeGestureConfiguration.current(defaults: defaults).right, .openCatalog)
    }

    @MainActor
    func testLegacyComicSettingDoesNotAssignRightSwipeOnUpgradeOrRestore() throws {
        let name = "legacy-gestures-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(2, forKey: "r_popGestureType")
        ReaderPopGestureMode.migrateComicPopGestureIfNeeded(defaults: defaults)
        XCTAssertEqual(ReaderSwipeGestureConfiguration.current(defaults: defaults).right, .none)
        defaults.removePersistentDomain(forName: name)
        try MeViewModel.applyBackupSettings(
            [BackupSettingRecord(key: "r_popGestureType", kind: .int, value: "2")], userDefaults: defaults
        )
        XCTAssertEqual(defaults.integer(forKey: ReaderPopGestureMode.comicPopGestureKey), 2)
        XCTAssertEqual(ReaderSwipeGestureConfiguration.current(defaults: defaults).right, .none)
    }

    func testToolbarSwipesRespectConfiguredDirectionAndAction() {
        let right = CGPoint(x: 100, y: 0)
        let down = CGPoint(x: 0, y: 100)
        for translation in [right, down] {
            XCTAssertNil(ReaderSwipeGesturePolicy.resolvedAction(
                translation: translation, velocity: .zero, configuration: .init()
            ))
        }
        let actions = ReaderSwipeGestureConfiguration(down: .exitReader, right: .openCatalog)
        XCTAssertEqual(ReaderSwipeGesturePolicy.resolvedAction(
            translation: right, velocity: .zero, configuration: actions
        )?.1, .openCatalog)
        XCTAssertEqual(ReaderSwipeGesturePolicy.resolvedAction(
            translation: down, velocity: .zero, configuration: actions
        )?.1, .exitReader)
    }

    func testVisibleChromeDefaultsRightSwipeToExitAndDisablesAllCustomSwipes() {
        let defaultChrome = ReaderSwipeGestureConfiguration().resolvedForVisibleChrome()
        XCTAssertEqual(defaultChrome.right, .exitReader)
        XCTAssertEqual(defaultChrome.up, .none)
        XCTAssertEqual(defaultChrome.down, .none)
        XCTAssertEqual(defaultChrome.left, .none)

        let rightResult = ReaderSwipeGesturePolicy.resolvedAction(
            translation: CGPoint(x: 100, y: 0),
            velocity: .zero,
            configuration: defaultChrome
        )
        XCTAssertEqual(rightResult?.0, .right)
        XCTAssertEqual(rightResult?.1, .exitReader)

        for translation in [CGPoint(x: -100, y: 0), CGPoint(x: 0, y: -100), CGPoint(x: 0, y: 100)] {
            XCTAssertNil(ReaderSwipeGesturePolicy.resolvedAction(
                translation: translation, velocity: .zero, configuration: defaultChrome
            ))
        }

        // 工具栏展开时即使配置了四向自定义动作（含自定义右滑），仍一律禁用自定义动作并保持右滑退出阅读。
        let customAll = ReaderSwipeGestureConfiguration(
            up: .toggleReadAloud,
            down: .toggleBookmark,
            left: .toggleNightMode,
            right: .openCatalog
        )
        let chromeWithCustom = customAll.resolvedForVisibleChrome()
        XCTAssertEqual(chromeWithCustom.right, .exitReader)
        XCTAssertEqual(chromeWithCustom.up, .none)
        XCTAssertEqual(chromeWithCustom.down, .none)
        XCTAssertEqual(chromeWithCustom.left, .none)

        let customRightToNoneChrome = ReaderSwipeGestureConfiguration(
            up: .openCatalog,
            down: .exitReader,
            left: .toggleMenu,
            right: .none
        ).resolvedForVisibleChrome()
        XCTAssertEqual(customRightToNoneChrome.right, .exitReader)
        XCTAssertEqual(customRightToNoneChrome.up, .none)
        XCTAssertEqual(customRightToNoneChrome.down, .none)
        XCTAssertEqual(customRightToNoneChrome.left, .none)

        // 工具栏收起态正文配置仍严格遵守用户对右滑（退出阅读/其他动作/无操作）的绑定。
        let collapsedCatalog = customAll.filtering(supportedActions: Set(ReaderSwipeGestureAction.allCases))
        XCTAssertEqual(collapsedCatalog.right, .openCatalog)
        let collapsedExit = ReaderSwipeGestureConfiguration(right: .exitReader)
            .filtering(supportedActions: Set(ReaderSwipeGestureAction.allCases))
        XCTAssertEqual(collapsedExit.right, .exitReader)
        let collapsedNone = ReaderSwipeGestureConfiguration(right: .none)
            .filtering(supportedActions: Set(ReaderSwipeGestureAction.allCases))
        XCTAssertEqual(collapsedNone.right, .none)

        let withoutExitSupport = ReaderSwipeGestureConfiguration.visibleChrome(allowsRightSwipeExit: false)
        XCTAssertEqual(withoutExitSupport.right, .none)
        XCTAssertFalse(withoutExitSupport.hasAnyAction)
    }

    @MainActor
    func testBackupRestoresReaderGestures() throws {
        let name = "settings-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        for direction in ReaderSwipeDirection.allCases {
            defaults.set("toggleMenu", forKey: direction.storageKey)
        }
        defaults.set(2, forKey: ReaderPopGestureMode.comicPopGestureKey)
        let records = try MeViewModel.collectBackupSettings(userDefaults: defaults)
        let encoded = try JSONEncoder().encode(records)
        defaults.removePersistentDomain(forName: name)
        let decoded = try JSONDecoder().decode([BackupSettingRecord].self, from: encoded)
        try MeViewModel.applyBackupSettings(BackupPackage.validatedSettings(decoded), userDefaults: defaults)
        for direction in ReaderSwipeDirection.allCases {
            XCTAssertEqual(defaults.string(forKey: direction.storageKey), "toggleMenu")
        }
        XCTAssertEqual(defaults.integer(forKey: ReaderPopGestureMode.comicPopGestureKey), 2)
    }

    func testPagingConflictNoticeOnlyReportsConflictingSupportedDirections() {
        let config = ReaderSwipeGestureConfiguration(
            up: .exitReader,
            down: .toggleBookmark,
            left: .openCatalog,
            right: .openSourceSwitch
        )

        // Horizontal paging (turnPageType = 0): left & right conflict; up & down do not.
        XCTAssertEqual(
            ReaderSwipeGesturePolicy.pagingConflictNotice(configuration: config, turnPageType: 0),
            "左滑将打开目录、右滑将换源，点击仍可翻页。"
        )

        // Local reader filters out .openSourceSwitch -> only left conflicts while online config stays untouched.
        let localSupported: Set<ReaderSwipeGestureAction> = [
            .exitReader, .toggleBookmark, .openCatalog, .toggleNightMode, .toggleReadAloud, .toggleMenu
        ]
        XCTAssertEqual(
            ReaderSwipeGesturePolicy.pagingConflictNotice(
                configuration: config,
                supportedActions: localSupported,
                turnPageType: 0
            ),
            "左滑将打开目录，点击仍可翻页。"
        )

        // Vertical / scroll paging (turnPageType = 3): up & down conflict; left & right do not.
        XCTAssertEqual(
            ReaderSwipeGesturePolicy.pagingConflictNotice(configuration: config, turnPageType: 3),
            "上滑将退出阅读、下滑将切换书签，点击仍可翻页。"
        )

        // Non-conflicting directions produce no notice.
        let verticalOnly = ReaderSwipeGestureConfiguration(up: .exitReader, down: .toggleBookmark)
        XCTAssertNil(ReaderSwipeGesturePolicy.pagingConflictNotice(configuration: verticalOnly, turnPageType: 0))

        // Short titles match compact 4-tile UI labels.
        XCTAssertEqual(ReaderSwipeGestureAction.none.shortTitle, "默认")
        XCTAssertEqual(ReaderSwipeGestureAction.toggleBookmark.shortTitle, "切换书签")
    }

    @MainActor
    func testBackupRoundTripPreservesCustomTapZones() throws {
        let sourceName = "tapzones-source-\(UUID().uuidString)"
        let targetName = "tapzones-target-\(UUID().uuidString)"
        let sourceDefaults = try XCTUnwrap(UserDefaults(suiteName: sourceName))
        let targetDefaults = try XCTUnwrap(UserDefaults(suiteName: targetName))
        defer {
            sourceDefaults.removePersistentDomain(forName: sourceName)
            targetDefaults.removePersistentDomain(forName: targetName)
        }

        // Custom 3x3 layout:
        // Row 0: next (3), menu (1), previous (2)
        // Row 1: none (0), menu (1), next (3)
        // Row 2: previous (2), none (0), next (3)
        let customRaw = "3,1,2,0,1,3,2,0,3"
        XCTAssertTrue(ReaderTapZoneConfiguration.isValidRawValue(customRaw))
        sourceDefaults.set(customRaw, forKey: ReaderTapZoneConfiguration.key)

        let records = try MeViewModel.collectBackupSettings(userDefaults: sourceDefaults)
        XCTAssertTrue(
            records.contains(where: {
                $0.key == ReaderTapZoneConfiguration.key && $0.kind == .string && $0.value == customRaw
            })
        )

        let encoded = try JSONEncoder().encode(records)
        let decoded = try JSONDecoder().decode([BackupSettingRecord].self, from: encoded)
        let validated = try BackupPackage.validatedSettings(decoded)
        try MeViewModel.applyBackupSettings(validated, userDefaults: targetDefaults)

        let restoredRaw = targetDefaults.string(forKey: ReaderTapZoneConfiguration.key)
        XCTAssertEqual(restoredRaw, customRaw)

        let restored = ReaderTapZoneConfiguration(rawValue: restoredRaw ?? ReaderTapZoneConfiguration.standard)
        let viewport = CGSize(width: 300, height: 600)
        // Row 0
        XCTAssertEqual(restored.action(at: CGPoint(x: 50, y: 100), size: viewport), .next)
        XCTAssertEqual(restored.action(at: CGPoint(x: 150, y: 100), size: viewport), .menu)
        XCTAssertEqual(restored.action(at: CGPoint(x: 250, y: 100), size: viewport), .previous)
        // Row 1 (center menu & right paging)
        XCTAssertEqual(restored.action(at: CGPoint(x: 50, y: 300), size: viewport), .none)
        XCTAssertEqual(restored.action(at: CGPoint(x: 150, y: 300), size: viewport), .menu)
        XCTAssertEqual(restored.action(at: CGPoint(x: 250, y: 300), size: viewport), .next)
        // Row 2
        XCTAssertEqual(restored.action(at: CGPoint(x: 50, y: 500), size: viewport), .previous)
        XCTAssertEqual(restored.action(at: CGPoint(x: 150, y: 500), size: viewport), .none)
        XCTAssertEqual(restored.action(at: CGPoint(x: 250, y: 500), size: viewport), .next)
    }

    func testBackupValidationRejectsCorruptTapZoneSettings() throws {
        XCTAssertTrue(ReaderTapZoneConfiguration.isValidRawValue(ReaderTapZoneConfiguration.standard))
        let validRecords = try BackupPackage.validatedSettings([
            BackupSettingRecord(
                key: ReaderTapZoneConfiguration.key,
                kind: .string,
                value: "2,2,3,2,1,3,3,3,3"
            )
        ])
        XCTAssertEqual(validRecords.count, 1)

        let corruptValues = [
            "",
            "2,2,3,2,3,3,3,3,3",     // missing .menu
            "2,2,3,2,1,3,3,3",       // only 8 cells
            "2,2,3,2,1,3,3,3,3,3",   // 10 cells
            "2,2,3,2,1,3,3,3,4",     // out-of-range action
            "2,2,3,2,1,3,3,3,-1",    // negative action
            "2,2,3,2,1,3,3,,3",      // empty slot
            "2, 2,3,2,1,3,3,3,3",    // whitespace
            "+1,2,3,2,2,3,3,3,3",    // non-canonical sign
            "01,2,3,2,2,3,3,3,3",    // non-canonical leading zero
            "invalid-tap-zones"
        ]

        for corrupt in corruptValues {
            XCTAssertFalse(
                ReaderTapZoneConfiguration.isValidRawValue(corrupt),
                "Expected corrupt tap zone value '\(corrupt)' to be rejected"
            )
            XCTAssertThrowsError(
                try BackupPackage.validatedSettings([
                    BackupSettingRecord(
                        key: ReaderTapZoneConfiguration.key,
                        kind: .string,
                        value: corrupt
                    )
                ]),
                "BackupPackage.validatedSettings must reject corrupt tap zone value '\(corrupt)'"
            )
        }

        // Wrong kind (.int instead of .string) must also be rejected.
        XCTAssertThrowsError(
            try BackupPackage.validatedSettings([
                BackupSettingRecord(
                    key: ReaderTapZoneConfiguration.key,
                    kind: .int,
                    value: "1"
                )
            ])
        )
    }

    @MainActor
    func testBackupExportAndRestoreReconcilesLongPressTrialKey() throws {
        let sourceName = "longpress-source-\(UUID().uuidString)"
        let targetName = "longpress-target-\(UUID().uuidString)"
        let sourceDefaults = try XCTUnwrap(UserDefaults(suiteName: sourceName))
        let targetDefaults = try XCTUnwrap(UserDefaults(suiteName: targetName))
        defer {
            sourceDefaults.removePersistentDomain(forName: sourceName)
            targetDefaults.removePersistentDomain(forName: targetName)
        }

        // Source has only unmigrated trial key set to false; export must migrate and back up tr_useLongPress = false.
        sourceDefaults.set(false, forKey: ReaderLongPressSelectionPreference.legacyTrialStorageKey)
        let exported = try MeViewModel.collectBackupSettings(userDefaults: sourceDefaults)
        XCTAssertTrue(
            exported.contains(where: {
                $0.key == ReaderLongPressSelectionPreference.storageKey && $0.kind == .bool && $0.value == "false"
            })
        )
        XCTAssertNil(sourceDefaults.object(forKey: ReaderLongPressSelectionPreference.legacyTrialStorageKey))

        // Target has stale trial key = true; restore must clear it so future migration cannot overwrite restored false.
        targetDefaults.set(true, forKey: ReaderLongPressSelectionPreference.legacyTrialStorageKey)
        targetDefaults.set(true, forKey: ReaderLongPressSelectionPreference.storageKey)
        let validated = try BackupPackage.validatedSettings(exported)
        try MeViewModel.applyBackupSettings(validated, userDefaults: targetDefaults)

        XCTAssertEqual(targetDefaults.object(forKey: ReaderLongPressSelectionPreference.storageKey) as? Bool, false)
        XCTAssertNil(targetDefaults.object(forKey: ReaderLongPressSelectionPreference.legacyTrialStorageKey))
        XCTAssertFalse(ReaderLongPressSelectionPreference.migrateLegacyTrialKeyIfNeeded(defaults: targetDefaults))
        XCTAssertFalse(ReaderLongPressSelectionPreference.isEnabled(defaults: targetDefaults))
    }

    func testSameActionMappedAcrossAllDirectionsResolvesAndChecksSupport() {
        let translations: [(ReaderSwipeDirection, CGPoint)] = [
            (.up, CGPoint(x: 0, y: -100)),
            (.down, CGPoint(x: 0, y: 100)),
            (.left, CGPoint(x: -100, y: 0)),
            (.right, CGPoint(x: 100, y: 0))
        ]
        for (direction, translation) in translations {
            let config: ReaderSwipeGestureConfiguration
            switch direction {
            case .up: config = ReaderSwipeGestureConfiguration(up: .toggleBookmark)
            case .down: config = ReaderSwipeGestureConfiguration(down: .toggleBookmark)
            case .left: config = ReaderSwipeGestureConfiguration(left: .toggleBookmark)
            case .right: config = ReaderSwipeGestureConfiguration(right: .toggleBookmark)
            }
            let resolved = ReaderSwipeGesturePolicy.resolvedAction(
                translation: translation,
                velocity: .zero,
                configuration: config
            )
            XCTAssertEqual(resolved?.0, direction)
            XCTAssertEqual(resolved?.1, .toggleBookmark)

            var allowedFeedback = ReaderSwipeGestureFeedbackState()
            XCTAssertEqual(
                allowedFeedback.resolveExecution(
                    action: .toggleBookmark,
                    isAllowed: true,
                    supportedActions: ReaderSwipeGestureConfiguration.localSupportedActions(supportsBookmarks: true)
                ),
                ReaderSwipeExecutionDecision(action: .toggleBookmark, shouldEmitHaptic: true)
            )

            var unsupportedFeedback = ReaderSwipeGestureFeedbackState()
            XCTAssertNil(
                unsupportedFeedback.resolveExecution(
                    action: .toggleBookmark,
                    isAllowed: true,
                    supportedActions: ReaderSwipeGestureConfiguration.localSupportedActions(supportsBookmarks: false)
                )
            )

            var blockedFeedback = ReaderSwipeGestureFeedbackState()
            XCTAssertNil(
                blockedFeedback.resolveExecution(
                    action: .toggleBookmark,
                    isAllowed: false,
                    supportedActions: ReaderSwipeGestureConfiguration.onlineSupportedActions
                )
            )
        }

        var noneFeedback = ReaderSwipeGestureFeedbackState()
        XCTAssertNil(
            noneFeedback.resolveExecution(
                action: .none,
                isAllowed: true,
                supportedActions: ReaderSwipeGestureConfiguration.onlineSupportedActions
            )
        )

        var chromeAllowed = ReaderSwipeGestureFeedbackState()
        XCTAssertEqual(
            chromeAllowed.resolveChromeRightSwipeExit(isAllowed: true),
            ReaderSwipeExecutionDecision(action: .exitReader, shouldEmitHaptic: true)
        )

        var chromeBlocked = ReaderSwipeGestureFeedbackState()
        XCTAssertNil(chromeBlocked.resolveChromeRightSwipeExit(isAllowed: false))
    }

    func testLocalFilteringDoesNotOverwritePersistedOnlineSourceSwitchPreference() throws {
        let name = "local-filter-preserve-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        defaults.set(ReaderSwipeGestureAction.openSourceSwitch.rawValue, forKey: ReaderSwipeDirection.left.storageKey)
        defaults.set(ReaderSwipeGestureAction.toggleBookmark.rawValue, forKey: ReaderSwipeDirection.down.storageKey)

        let stored = ReaderSwipeGestureConfiguration.current(defaults: defaults)
        let localText = stored.filtering(
            supportedActions: ReaderSwipeGestureConfiguration.localSupportedActions(supportsBookmarks: true)
        )
        XCTAssertEqual(localText.left, .none)
        XCTAssertEqual(localText.down, .toggleBookmark)

        let localPDF = stored.filtering(
            supportedActions: ReaderSwipeGestureConfiguration.localSupportedActions(supportsBookmarks: false)
        )
        XCTAssertEqual(localPDF.left, .none)
        XCTAssertEqual(localPDF.down, .none)

        // 返回在线阅读时原始持久化偏好必须保持不变。
        XCTAssertEqual(
            defaults.string(forKey: ReaderSwipeDirection.left.storageKey),
            ReaderSwipeGestureAction.openSourceSwitch.rawValue
        )
        XCTAssertEqual(
            defaults.string(forKey: ReaderSwipeDirection.down.storageKey),
            ReaderSwipeGestureAction.toggleBookmark.rawValue
        )
        let onlineReloaded = ReaderSwipeGestureConfiguration.current(defaults: defaults)
            .filtering(supportedActions: ReaderSwipeGestureConfiguration.onlineSupportedActions)
        XCTAssertEqual(onlineReloaded.left, .openSourceSwitch)
        XCTAssertEqual(onlineReloaded.down, .toggleBookmark)
    }

    @MainActor
    func testComicSwipeGesturesAreIsolatedFromTextReaderAndSurviveBackupRoundTrip() throws {
        let name = "comic-swipe-isolation-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        // 小说默认上拉退出、下拉书签不得影响漫画默认行为（避免竖向滚动漫画误退出）。
        defaults.set(ReaderSwipeGestureAction.exitReader.rawValue, forKey: ReaderSwipeDirection.up.storageKey)
        defaults.set(ReaderSwipeGestureAction.toggleBookmark.rawValue, forKey: ReaderSwipeDirection.down.storageKey)
        XCTAssertEqual(ReaderSwipeGestureConfiguration.current(defaults: defaults, scope: .comic), .init())

        // 漫画独立写入四向配置并验证备份往返。
        defaults.set(ReaderSwipeGestureAction.openCatalog.rawValue, forKey: ReaderSwipeDirection.left.storageKey(for: .comic))
        defaults.set(ReaderSwipeGestureAction.exitReader.rawValue, forKey: ReaderSwipeDirection.right.storageKey(for: .comic))
        let comicConfig = ReaderSwipeGestureConfiguration.current(defaults: defaults, scope: .comic)
        XCTAssertEqual(comicConfig.left, .openCatalog)
        XCTAssertEqual(comicConfig.right, .exitReader)
        XCTAssertEqual(comicConfig.up, .none)
        XCTAssertEqual(ReaderSwipeGestureConfiguration.current(defaults: defaults, scope: .reader).up, .exitReader)

        let records = try MeViewModel.collectBackupSettings(userDefaults: defaults)
        let encoded = try JSONEncoder().encode(records)
        defaults.removePersistentDomain(forName: name)
        let decoded = try JSONDecoder().decode([BackupSettingRecord].self, from: encoded)
        try MeViewModel.applyBackupSettings(BackupPackage.validatedSettings(decoded), userDefaults: defaults)

        let restored = ReaderSwipeGestureConfiguration.current(defaults: defaults, scope: .comic)
        XCTAssertEqual(restored.left, .openCatalog)
        XCTAssertEqual(restored.right, .exitReader)
        XCTAssertEqual(restored.up, .none)
    }

    func testComicConflictNoticeMatchesScrollAndPagedAxes() {
        let config = ReaderSwipeGestureConfiguration(
            up: .exitReader,
            down: .toggleBookmark, // 漫画不支持，必须被忽略
            left: .openCatalog,
            right: .openSourceSwitch
        )

        XCTAssertEqual(
            ReaderSwipeGesturePolicy.comicPagingConflictNotice(
                configuration: config,
                supportedActions: ReaderSwipeGestureConfiguration.comicOnlineSupportedActions,
                isScrollMode: true
            ),
            "上滑将退出阅读，会覆盖对应方向的滚动。"
        )

        XCTAssertEqual(
            ReaderSwipeGesturePolicy.comicPagingConflictNotice(
                configuration: config,
                supportedActions: ReaderSwipeGestureConfiguration.comicOnlineSupportedActions,
                isScrollMode: false
            ),
            "左滑将打开目录、右滑将换源，会覆盖对应方向的滑动翻页。"
        )

        XCTAssertEqual(
            ReaderSwipeGesturePolicy.comicPagingConflictNotice(
                configuration: config,
                supportedActions: ReaderSwipeGestureConfiguration.comicLocalSupportedActions,
                isScrollMode: false
            ),
            "左滑将打开目录，会覆盖对应方向的滑动翻页。"
        )

        // 竖向滚动只绑左右方向时不产生冲突提示。
        let scrollFriendly = ReaderSwipeGestureConfiguration(left: .openCatalog, right: .exitReader)
        XCTAssertNil(
            ReaderSwipeGesturePolicy.comicPagingConflictNotice(
                configuration: scrollFriendly,
                supportedActions: ReaderSwipeGestureConfiguration.comicOnlineSupportedActions,
                isScrollMode: true
            )
        )
    }
}
