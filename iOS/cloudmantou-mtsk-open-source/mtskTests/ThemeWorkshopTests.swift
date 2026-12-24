import Foundation
import XCTest
@testable import mtsk

@MainActor
final class ThemeWorkshopTests: XCTestCase {
    func testBuiltinTemplatesRoundTripBothFileFormats() throws {
        for source in AppTheme.builtins {
            let manifest = try ThemeDraft.builtinManifest(source)
            for archive in [false, true] {
                let url = try ThemePackage.exportFile(manifest: manifest, archive: archive)
                defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                let restored = try ThemePackage.read(from: url)
                XCTAssertEqual(restored.manifestData, manifest)
                XCTAssertEqual(restored.theme.presetID, source.id)
                XCTAssertFalse(restored.theme.isBuiltin)
                XCTAssertEqual(restored.theme.layout, source.layout)
                XCTAssertEqual(restored.theme.tokens, source.tokens)
                XCTAssertEqual(restored.theme.behavior, source.behavior)
                XCTAssertEqual(restored.theme.presentationDefaults, source.presentationDefaults)
                XCTAssertEqual(restored.theme.requiredFeature, source.requiredFeature)
                XCTAssertEqual(restored.theme.detailActionOrder, source.detailActionOrder)
            }
        }
    }

    func testEditingAndCopyingPreserveV1AndUneditedFields() throws {
        let data = Data(#"{"schemaVersion":1,"id":"author.snow","name":"雪","base":"classic","tokens":{"hudRadius":17},"behavior":{"coverFadeIn":true},"layout":{"catalog":"ink"}}"#.utf8)
        var original = try ThemeDraft(data: data, copy: false)
        original.setMetadata("name", "雪夜")
        XCTAssertEqual(original.schema, 1)
        let edited = try original.candidate()
        XCTAssertEqual(edited.summary.id, "author.snow")
        XCTAssertEqual(edited.summary.name, "雪夜")
        let copy = try ThemeDraft(data: edited.manifestData, copy: true)
        XCTAssertEqual(copy.schema, 2)
        XCTAssertNotEqual(copy.id, original.id)
        let theme = try copy.candidate().theme
        XCTAssertEqual(theme.tokens.hudRadius, 17)
        XCTAssertTrue(theme.behavior.coverFadeIn)
        XCTAssertEqual(theme.layout.catalog, .ink)
        original.set("layout", "bookDetail", "yelan")
        XCTAssertThrowsError(try original.candidate())
    }

    func testMixedLayoutAndPreferencesSurviveReopeningLibrary() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = ThemeLibrary(directory: folder)
        var draft = try ThemeGallerySample.pine.makeDraft()
        draft.set("layout", "bookDetail", "yelan")
        draft.set("layout", "shelfCover", "dengxia")
        draft.set("presentationDefaults", "discoverDisplayMode", "curated")
        draft.set("presentationDefaults", "showsBookshelfResumeCard", true)
        draft.set("presentationDefaults", "bookshelfSortPlacement", "header")
        let order = try draft.preview().detailActionOrder
        draft.moveActionLeft(.catalog, in: order)
        try library.install(draft.candidate())
        let restored = try ThemeLibrary(directory: folder).load(id: draft.id).theme
        XCTAssertEqual(restored.requiredFeature, .premiumThemes)
        XCTAssertEqual(restored.layout.bookDetail, .yelan)
        XCTAssertEqual(restored.layout.catalog, .classic)
        XCTAssertTrue(restored.usesDengxiaTypography)
        XCTAssertEqual(restored.detailActionOrder, [.startReading, .catalog, .toggleBookshelf])
        XCTAssertEqual(restored.presentationDefaults.discoverDisplayMode, .curated)
        XCTAssertTrue(restored.presentationDefaults.showsBookshelfResumeCard)
        XCTAssertEqual(restored.presentationDefaults.bookshelfSortPlacement, .header)
        XCTAssertEqual(try library.manifestData(id: draft.id), try draft.data())
        draft.set("layout", "bookDetail", "classic")
        XCTAssertEqual(try draft.preview().detailActionOrder, [.toggleBookshelf, .startReading])
    }

    func testAuthorErrorsDoNotChangeLiveTheme() throws {
        let active = AppTheme.current
        for sample in ThemeGallerySample.allCases {
            var draft = try sample.makeDraft()
            XCTAssertEqual(try draft.candidate().summary.name, sample.title)
            draft.setMetadata("name", "")
            XCTAssertNoThrow(try draft.preview())
            XCTAssertThrowsError(try draft.candidate())
        }
        let invalid = [
            #""version":"v1""#,
            #""preset":"builtin.classic""#,
            #""layout":{"catalog":"yelan"}"#,
            #""presentationDefaults":{"discoverDisplayMode":"auto"}"#,
            #""presentationDefaults":{"showsBookshelfResumeCard":1}"#,
            #""components":{"detailActions":{"order":["startReading","startReading","catalog"]}}"#,
            #""components":{"detailActions":{"order":["startReading","toggleBookshelf"]}}"#,
            #""assets":{"shelfBackground":"shelf.png"}"#
        ]
        for field in invalid {
            let version = field.hasPrefix("\"version\"") ? "" : "\"version\":\"1.0.0\","
            let text = "{\"id\":\"test.demo\",\"name\":\"示例\",\"base\":\"refined\",\"schemaVersion\":2,\(version)\(field)}"
            XCTAssertThrowsError(try ThemeManifest.parse(Data(text.utf8)), field)
        }
        XCTAssertTrue(AppTheme.current === active)
    }

    func testThemeGalleryRowActionPartitionHasNoOverlapAndCoversAllActions() {
        let customSwipe = ThemeGalleryRowActionPartition.trailingSwipeActions(isCustomTheme: true)
        let customMenu = ThemeGalleryRowActionPartition.menuActions(isCustomTheme: true)
        XCTAssertEqual(customSwipe, [.delete, .edit, .toggleFavorite])
        XCTAssertEqual(customMenu, [.duplicateAndEdit, .sharePackage, .exportJSON])
        XCTAssertTrue(Set(customSwipe).isDisjoint(with: Set(customMenu)))
        XCTAssertEqual(Set(customSwipe).union(Set(customMenu)), Set(ThemeGalleryRowAction.allCases))

        let builtinSwipe = ThemeGalleryRowActionPartition.trailingSwipeActions(isCustomTheme: false)
        let builtinMenu = ThemeGalleryRowActionPartition.menuActions(isCustomTheme: false)
        XCTAssertTrue(builtinSwipe.isEmpty)
        XCTAssertEqual(builtinMenu, [.duplicateAndEdit, .toggleFavorite, .sharePackage, .exportJSON])
    }

    func testSameIDReinstallPreservesLocalCatalogDismissDirectionAndManifestStaysLocalOnly() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "ThemeWorkshopReinstall.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let previous = AppTheme.current
        defer {
            AppTheme.current = previous
            InkPaperAppearance.apply()
            try? FileManager.default.removeItem(at: folder)
            defaults.removePersistentDomain(forName: suite)
        }

        let library = ThemeLibrary(directory: folder)
        let store = AppSkinStore(defaults: defaults, notifications: NotificationCenter(), library: library)

        let v1Data = Data(#"{"schemaVersion":2,"id":"author.river","name":"江雾","version":"1.0.0","base":"refined","layout":{"catalog":"ink"}}"#.utf8)
        let v1Candidate = try ThemePackage.read(data: v1Data, fileName: ThemeManifest.fileName)
        try store.install(v1Candidate, activate: true)
        XCTAssertEqual(ReaderCatalogDismissDirectionPreference.resolved(for: store.theme, in: defaults), .right)

        // 用户为该主题设置本机目录返回方向 .left
        ReaderCatalogDismissDirectionPreference.set(.left, forThemeID: "author.river", in: defaults)
        XCTAssertEqual(ReaderCatalogDismissDirectionPreference.resolved(for: store.theme, in: defaults), .left)

        // 同 ID 重新导入/覆盖新版本主题包，本机目录返回方向不被抹掉，且主题包原文不含该偏好。
        let v2Data = Data(#"{"schemaVersion":2,"id":"author.river","name":"江雾 · 修订","version":"1.1.0","base":"classic","layout":{"catalog":"classic"}}"#.utf8)
        let v2Candidate = try ThemePackage.read(data: v2Data, fileName: ThemeManifest.fileName)
        try store.install(v2Candidate, activate: true)
        XCTAssertEqual(store.theme.id, "author.river")
        XCTAssertEqual(store.theme.title, "江雾 · 修订")
        XCTAssertEqual(ReaderCatalogDismissDirectionPreference.resolved(for: store.theme, in: defaults), .left)

        // 导出的主题清单也不携带本机目录返回方向。
        let persistedManifest = try String(decoding: library.manifestData(id: "author.river"), as: UTF8.self)
        XCTAssertFalse(persistedManifest.contains("dismissDirection"))
        XCTAssertFalse(persistedManifest.contains(ReaderCatalogDismissDirectionPreference.storageKey))
    }

    func testWorkshopAllowsConfiguringBuiltinThemesWithoutSavingCopy() throws {
        let suite = "ThemeWorkshopBuiltinDirection.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // 从内置「灯下」打开创作草稿（未保存副本），默认方向目标直接指向 builtin.dengxia。
        let dengxiaDraft = try ThemeDraft(data: ThemeDraft.builtinManifest(.dengxia), copy: true)
        XCTAssertNil(dengxiaDraft.originalID)
        XCTAssertEqual(
            ThemeWorkshopCatalogDirectionModel.defaultTargetID(draft: dengxiaDraft, currentTheme: .dengxia),
            AppTheme.dengxia.id
        )

        let targets = ThemeWorkshopCatalogDirectionModel.targets(
            draft: dengxiaDraft,
            currentTheme: .dengxia,
            installed: []
        )
        for builtin in AppTheme.builtins {
            XCTAssertTrue(targets.contains(where: { $0.id == builtin.id && $0.isBuiltin && !$0.isUnsavedDraft }), builtin.id)
        }
        let dengxiaTarget = try XCTUnwrap(targets.first(where: { $0.id == AppTheme.dengxia.id }))
        let classicTarget = try XCTUnwrap(targets.first(where: { $0.id == AppTheme.classic.id }))

        // 直接设置内置主题方向，无需保存副本，且不影响其他内置主题。
        ReaderCatalogDismissDirectionPreference.set(.down, forThemeID: dengxiaTarget.id, in: defaults)
        XCTAssertEqual(
            ThemeWorkshopCatalogDirectionModel.resolvedDirection(
                for: dengxiaTarget,
                pendingDraftDirection: nil,
                in: defaults
            ),
            .down
        )
        XCTAssertTrue(
            ThemeWorkshopCatalogDirectionModel.hasCustomDirection(
                for: dengxiaTarget,
                pendingDraftDirection: nil,
                in: defaults
            )
        )
        XCTAssertEqual(
            ThemeWorkshopCatalogDirectionModel.resolvedDirection(
                for: classicTarget,
                pendingDraftDirection: nil,
                in: defaults
            ),
            .right
        )

        // 重置内置主题恢复默认 .right。
        ReaderCatalogDismissDirectionPreference.reset(forThemeID: dengxiaTarget.id, in: defaults)
        XCTAssertEqual(
            ThemeWorkshopCatalogDirectionModel.resolvedDirection(
                for: dengxiaTarget,
                pendingDraftDirection: nil,
                in: defaults
            ),
            .right
        )
        XCTAssertFalse(
            ThemeWorkshopCatalogDirectionModel.hasCustomDirection(
                for: dengxiaTarget,
                pendingDraftDirection: nil,
                in: defaults
            )
        )

        // 编辑已有导入主题时，默认目标为该导入主题的稳定 ID。
        let customData = Data(#"{"schemaVersion":1,"id":"author.mist","name":"薄雾","base":"refined"}"#.utf8)
        let customDraft = try ThemeDraft(data: customData, copy: false)
        XCTAssertEqual(
            ThemeWorkshopCatalogDirectionModel.defaultTargetID(draft: customDraft, currentTheme: .classic),
            "author.mist"
        )
    }
}
