// Includes the v1 recipe compatibility cases from lara.
import TweakCore
import Foundation
import XCTest

final class LoaderTests: XCTestCase {


    private func recipe(_ id: String, _ params: [String], version: Int = 1) throws -> Recipe {
        let dict: [String: Any] = ["id": id, "name": "Example", "author": "Author",
            "summary": "Sample", "version": version, "params": params]
        return try Recipe(data: JSONSerialization.data(withJSONObject: dict))
    }
    let radius = "@param:slider|radius|Corners|14.5"

    func testLoadOrderAndPersistence() throws {
        let base = try recipe("base.test", [radius, "@param:switch|compact|Compact|true"])
        let other = try recipe("base.other", ["@param:color|accent|Tint|#112233"])
        let custom = try recipe("demo.new", ["@param:slider|radius|Corner|30"])
        var lib = try Library(bundled: [base, other])
        lib.enable(base.id, true)
        try lib.set(base.id, .radius, "5")
        try lib.install(custom)
        XCTAssertEqual(lib.output[.radius], "5")
        lib.enable(custom.id, true)
        XCTAssertEqual(lib.output[.radius], "30")
        XCTAssertEqual(lib.output[.compact], "true")
        try lib.set(custom.id, .radius, "0")
        let data = try lib.saved()
        lib = try Library(bundled: [other, base], saved: data)
        XCTAssertEqual(lib.output[.radius], "0")
        XCTAssertEqual(lib.entries.map(\.enabled), [false, true, true])
        lib.reset(custom.id)
        XCTAssertEqual(lib.output[.radius], "30")
        lib.enable(custom.id, false)
        XCTAssertEqual(lib.output[.radius], "5")
        lib.remove(base.id)
        lib.remove(custom.id)
        XCTAssertEqual(lib.entries.count, 2)
    }

    func testValidation() throws {
        for input in ["", "@param:text|radius|Corners|12", "@param:slider|scale|Size|nan",
                      "@param:slider|radius|Corner|31", "@param:switch|dark|Mode|1",
                      "@param:slider|columns|Count|2.3", "@param:color|accent|Tint|red",
                      "@param:slider|foo|Name|5", radius + "\n" + radius] {
            XCTAssertThrowsError(try recipe("demo.test", [input]), input)
        }
        XCTAssertThrowsError(try recipe("demo.test", [radius, radius]))
        XCTAssertThrowsError(try recipe("../test", [radius]))
        XCTAssertThrowsError(try recipe("demo.test", [radius], version: 2))
        XCTAssertThrowsError(try Recipe(data: Data(repeating: 32, count: 32769)))
        let base = try recipe("demo.test", [radius])
        var lib = try Library(bundled: [base])
        XCTAssertThrowsError(try lib.install(base))
        XCTAssertThrowsError(try lib.set(base.id, .dark, "true"))
        XCTAssertThrowsError(try lib.set(base.id, .radius, "-5"))
        XCTAssertThrowsError(try Library(bundled: [], saved: Data("invalid".utf8)))
    }

    func testSnowBoard() throws {
        for options in [IconOptions(), IconOptions(radius: 0, scale: 0.3, hideLabels: true),
                        IconOptions(radius: 30, scale: 1.5)] {
            XCTAssertEqual(try IconOptions(plist: options.plist()), options)
        }
        func decode(_ dict: [String: Any]) throws -> IconOptions {
            try IconOptions(plist: PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0))
        }
        XCTAssertEqual(try decode(["CustomCornerRadiusEnabled": true, "HideLabels": false]).radius, 13.5)
        XCTAssertThrowsError(try decode(["HideLabels": "false"]))
        XCTAssertThrowsError(try decode(["CustomIconSizeEnabled": true, "CustomIconSize": 5]))
        XCTAssertThrowsError(try decode(["Hello": true]))
        XCTAssertEqual(IconOptions(radius: 12).applying([.scale: "0.5", .hideLabels: "true"]),
                       IconOptions(radius: 12, scale: 0.5, hideLabels: true))
    }

    func testCatalogAndConfiguredRecipe() throws {
        let catalog = try Recipe.bundled()
        XCTAssertEqual(catalog.map(\.name), ["Snow", "IconShapes", "IconBounce", "Cylinder", "Gravity", "Ink"])
        var lib = try Library(bundled: catalog)
        for recipe in catalog { lib.enable(recipe.id, true) }
        XCTAssertEqual(lib.output[.flakes], "85")
        XCTAssertEqual(lib.output[.bounce], "true")
        XCTAssertEqual(lib.output[.rotation], "90")
        XCTAssertEqual(lib.output[.tilt], "9")
        XCTAssertEqual(lib.output[.accent], "#4262DB")
        try lib.set("lara.shapes", .radius, "12.5")
        let json = try lib.entries[1].configuredRecipe().encoded()
        let copy = try Recipe(data: json)
        XCTAssertEqual(copy.controls.first?.initial, "12.5")
    }

    private func temporary() throws -> URL {
        let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testThemeAndFolderRoundTrip() throws {
        let dir = try temporary()
        let theme = try IconTheme.classic()
        let options = IconOptions(radius: 27.5, scale: 1.1, hideLabels: true)
        let folder = dir.appendingPathComponent("Cyanide Classic.theme")
        try theme.write(to: folder, options: options)
        guard case let .theme(copy, decoded) = try ImportItem.read(folder) else { return XCTFail() }
        XCTAssertEqual(copy.images, theme.images)
        XCTAssertEqual(copy.name, theme.name)
        XCTAssertEqual(decoded, options)
        XCTAssertThrowsError(try theme.write(to: folder))
        let flat = dir.appendingPathComponent("Custom")
        try copy.write(to: flat, flat: true)
        XCTAssertEqual(try IconTheme.load(flat).images, theme.images)
        XCTAssertEqual(try IconTheme.load(folder.appendingPathComponent("IconBundles")).images, theme.images)
    }

    func testRankAndValidation() throws {
        let dir = try temporary()
        let icons = try IconTheme.classic().images
        let sms = try XCTUnwrap(icons["com.apple.MobileSMS"])
        let phone = try XCTUnwrap(icons["com.apple.mobilephone"])
        let broken = dir.appendingPathComponent("demo.app-large.png")
        try Data("invalid".utf8).write(to: broken)
        XCTAssertThrowsError(try IconTheme.load(dir))
        try phone.write(to: dir.appendingPathComponent("demo.app@2x.png"))
        try sms.write(to: dir.appendingPathComponent("demo.app@3x.png"))
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("link.png"), withDestinationURL: broken)
        XCTAssertEqual(try IconTheme.load(dir).images, ["demo.app": sms])
        try phone.write(to: broken)
        XCTAssertEqual(try IconTheme.load(dir).images, ["demo.app": phone])
        let link = dir.appendingPathComponent("IconBundles")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir)
        XCTAssertThrowsError(try IconTheme.load(dir))
    }

    func testPlistCompatibility() throws {
        let values: [String: Any] = ["CustomIconSizeEnabled": true, "CustomIconSize": 1.25,
                                     "CustomCornerRadiusEnabled": false, "CustomCornerRadius": 18,
                                     "HideLabels": true, "AdditionalOption": ["value"]]
        for format: PropertyListSerialization.PropertyListFormat in [.binary, .xml] {
            let raw = try PropertyListSerialization.data(fromPropertyList: values, format: format, options: 0)
            let options = try IconOptions(plist: raw)
            XCTAssertNil(options.radius)
            XCTAssertEqual(options.scale, 1.25)
            let saved = try PropertyListSerialization.propertyList(from: options.plist(), format: nil) as? [String: Any]
            XCTAssertEqual(saved?["AdditionalOption"] as? [String], ["value"])
        }
        XCTAssertThrowsError(try IconOptions(plist: Data(repeating: 0, count: 262145)))
        XCTAssertThrowsError(try IconOptions(radius: .nan).plist())
    }

    @MainActor private func assertRejected(
        _ operation: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            try await operation()
            XCTFail("Expected host transaction to fail", file: file, line: line)
        } catch {}
    }

    @MainActor func testHostTransaction() async throws {
        let dir = try temporary()
        let host = MockHost()
        let session = try LoaderSession(host: host, directory: dir)
        try await session.reapply()
        let custom = try recipe("demo.test", [radius])
        try await session.update { try $0.install(.recipe(custom)) }
        XCTAssertEqual(host.current?.activeIDs, [])
        try await session.update { $0.library.enable(custom.id, true) }
        host.failNext = true
        await assertRejected { try await session.update { $0.library.remove(custom.id) } }
        XCTAssertEqual(host.current?.options.radius, 14.5)
        XCTAssertEqual(session.applied?.activeIDs, [custom.id])
        let restored = try LoaderSession(host: host, directory: dir)
        try await restored.reapply()
        XCTAssertEqual(restored.applied?.activeIDs, [custom.id])
        host.connected = false
        await assertRejected { try await restored.update { $0.library.remove(custom.id) } }
        host.connected = true
        try await restored.update { $0.library.remove(custom.id) }
        XCTAssertNil(host.current?.options.radius)
        XCTAssertEqual(try LoaderSession(host: host, directory: dir).configuration.library.entries.count, 6)
    }

    @MainActor func testPersistedThemeAndOptions() async throws {
        let dir = try temporary()
        let host = MockHost()
        let session = try LoaderSession(host: host, directory: dir)
        let folder = dir.appendingPathComponent("Sky.theme")
        try IconTheme.classic().write(to: folder, options: IconOptions(radius: 1))
        try await session.update { try $0.install(ImportItem.read(folder)) }
        try await session.update { $0.library.enable("lara.shapes", true) }
        XCTAssertEqual(host.current?.options.radius, 30)
        let restored = try LoaderSession(host: host, directory: dir)
        XCTAssertEqual(restored.configuration.icons.name, "Sky")
        try await restored.update { $0.library.enable("lara.shapes", false); try $0.restoreClassic() }
        XCTAssertEqual(host.current?.options.radius, 1)
        XCTAssertFalse(try LoaderSession(host: host, directory: dir).configuration.customTheme)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }
}

extension LoaderTests {
    func testFileImportsAndOversizedRecipe() throws {
        let root = try temporary()
        let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Midnight.json")
        guard case let .recipe(example) = try ImportItem.read(sample) else { return XCTFail() }
        XCTAssertEqual(example.id, "example.midnight")
        let file = root.appendingPathComponent("IconOptions.plist")
        let prefs = IconOptions(radius: 0, scale: 0.55, hideLabels: true)
        try prefs.plist().write(to: file)
        guard case let .options(found) = try ImportItem.read(file) else { return XCTFail() }
        XCTAssertEqual(found, prefs)
        let big = root.appendingPathComponent("Oversize.json")
        try (example.encoded() + Data(repeating: 32, count: 33000)).write(to: big)
        XCTAssertThrowsError(try ImportItem.read(big))
    }

    @MainActor func testRejectedThemeCleansStaging() async throws {
        let directory = try temporary()
        let host = MockHost()
        let session = try LoaderSession(host: host, directory: directory)
        try await session.reapply()
        host.failNext = true
        await assertRejected { try await session.update { try $0.install(.theme(.classic(), IconOptions(radius: 22))) } }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
        XCTAssertNil(host.current?.options.radius)
        XCTAssertFalse(session.configuration.customTheme)
    }

    @MainActor func testPersistenceFailureRollsHostBack() async throws {
        let root = try temporary()
        let host = MockHost()
        let session = try LoaderSession(host: host, directory: root)
        try await session.reapply()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Library.plist"), withIntermediateDirectories: false)
        await assertRejected { try await session.update { $0.library.enable("lara.snow", true) } }
        XCTAssertEqual(host.current?.activeIDs, [])
        XCTAssertEqual(session.configuration.snapshot.activeIDs, [])
        XCTAssertEqual(session.applied?.activeIDs, [])
    }

    @MainActor func testDraftEditRevertAndExplicitApply() async throws {
        let root = try temporary()
        let host = MockHost()
        let session = try LoaderSession(host: host, directory: root)
        XCTAssertEqual(host.applyCount, 0)
        XCTAssertNil(host.current)
        XCTAssertNil(session.applied)
        XCTAssertFalse(session.hasUnappliedChanges)
        XCTAssertFalse(session.isApplied)

        let custom = try recipe("demo.draft", [radius])
        try session.edit {
            try $0.install(.recipe(custom))
            $0.library.enable("lara.snow", true)
            try $0.library.set("lara.snow", .flakes, "120")
            $0.base.radius = 20
        }
        XCTAssertEqual(host.applyCount, 0)
        XCTAssertNil(host.current)
        XCTAssertNil(session.applied)
        XCTAssertTrue(session.hasUnappliedChanges)
        XCTAssertEqual(session.configuration.snapshot.activeIDs, ["lara.snow"])
        XCTAssertEqual(session.saved.snapshot.activeIDs, [])

        // Unapplied draft edits are not persisted or auto-applied on reopen.
        let reopened = try LoaderSession(host: host, directory: root)
        XCTAssertEqual(host.applyCount, 0)
        XCTAssertEqual(reopened.configuration.snapshot.activeIDs, [])
        XCTAssertEqual(reopened.configuration.library.entries.count, 6)

        session.revert()
        XCTAssertFalse(session.hasUnappliedChanges)
        XCTAssertEqual(session.configuration.snapshot.activeIDs, [])
        XCTAssertEqual(session.configuration.library.entries.count, 6)
        XCTAssertNil(session.configuration.base.radius)
        XCTAssertEqual(host.applyCount, 0)

        try session.edit {
            $0.library.enable("lara.snow", true)
            try $0.library.set("lara.snow", .flakes, "120")
        }
        XCTAssertEqual(host.applyCount, 0)
        try await session.apply()
        XCTAssertEqual(host.applyCount, 1)
        XCTAssertEqual(host.current?.activeIDs, ["lara.snow"])
        XCTAssertEqual(host.current?.settings[.flakes], "120")
        XCTAssertEqual(session.applied?.activeIDs, ["lara.snow"])
        XCTAssertFalse(session.hasUnappliedChanges)
        XCTAssertTrue(session.isApplied)

        // Failed host apply preserves the draft so the user can retry or revert.
        try session.edit { $0.library.enable("lara.bounce", true) }
        host.failNext = true
        await assertRejected { try await session.apply() }
        XCTAssertEqual(host.current?.activeIDs, ["lara.snow"])
        XCTAssertEqual(session.applied?.activeIDs, ["lara.snow"])
        XCTAssertEqual(session.saved.snapshot.activeIDs, ["lara.snow"])
        XCTAssertTrue(session.hasUnappliedChanges)
        XCTAssertEqual(session.configuration.snapshot.activeIDs, ["lara.snow", "lara.bounce"])

        try await session.apply()
        XCTAssertEqual(host.current?.activeIDs, ["lara.snow", "lara.bounce"])
        XCTAssertFalse(session.hasUnappliedChanges)

        // Manifest write failure rolls back the host while preserving the draft.
        try session.edit { $0.library.enable("lara.cylinder", true) }
        let manifest = root.appendingPathComponent("Library.plist")
        let backup = root.appendingPathComponent("Library.backup")
        try FileManager.default.moveItem(at: manifest, to: backup)
        try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: false)
        await assertRejected { try await session.apply() }
        XCTAssertEqual(host.current?.activeIDs, ["lara.snow", "lara.bounce"])
        XCTAssertEqual(session.applied?.activeIDs, ["lara.snow", "lara.bounce"])
        XCTAssertTrue(session.hasUnappliedChanges)
        XCTAssertEqual(session.configuration.snapshot.activeIDs, ["lara.snow", "lara.bounce", "lara.cylinder"])

        try FileManager.default.removeItem(at: manifest)
        try FileManager.default.moveItem(at: backup, to: manifest)
        session.revert()
        XCTAssertFalse(session.hasUnappliedChanges)
        let beforeReapply = host.applyCount
        try await session.reapply()
        XCTAssertEqual(host.applyCount, beforeReapply + 1)
        XCTAssertEqual(host.current?.activeIDs, ["lara.snow", "lara.bounce"])
    }
}
