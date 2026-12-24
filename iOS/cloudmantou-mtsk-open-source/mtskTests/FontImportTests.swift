import Foundation
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import mtsk

@MainActor
final class FontImportTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var libraryDir: URL!
    private var library: ReaderAppearanceLibrary!

    override func setUp() {
        super.setUp()
        suiteName = "FontImportTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        libraryDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FontImportTests-\(UUID().uuidString)", isDirectory: true)
        library = ReaderAppearanceLibrary(directory: libraryDir, defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: libraryDir)
        library = nil
        libraryDir = nil
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testFontImportValidationMetadataAndWiFiLimit() async throws {
        // WiFi font transfer limit stays aligned with ReaderAppearanceLibrary (300 MB).
        XCTAssertEqual(LocalWiFiTransferKind.font.maximumFileBytes, ReaderAppearanceLibrary.maximumFontFileSize)
        XCTAssertEqual(ReaderAppearanceLibrary.maximumFontFileSize, 300 * 1024 * 1024)

        // Font file picker keeps .data open so fonts from WeChat/QQ/cloud drives are never greyed out.
        XCTAssertTrue(ReaderAppearanceImportTarget.font.contentTypes.contains(.data))

        // Header magic detection accepts TTF, OTF, and TTC and rejects non-font payloads.
        XCTAssertEqual(ReaderAppearanceLibrary.fontExtension(pathExtension: "ttf", data: Data([0, 1, 0, 0, 0, 12])), "ttf")
        XCTAssertEqual(ReaderAppearanceLibrary.fontExtension(pathExtension: "bin", data: Data("OTTO".utf8)), "otf")
        XCTAssertEqual(ReaderAppearanceLibrary.fontExtension(pathExtension: "ttc", data: Data("ttcf".utf8)), "ttc")
        XCTAssertEqual(ReaderAppearanceLibrary.fontExtension(pathExtension: "", data: Data("ttcf".utf8)), "ttc")
        XCTAssertNil(ReaderAppearanceLibrary.fontExtension(pathExtension: "ttf", data: Data("PK\u{03}\u{04}".utf8)))

        // The test collection lists Bold first so selection must prefer the regular face.
        let sourceFontURL = try XCTUnwrap(
            Bundle(for: FontImportTests.self).url(forResource: "HJMYImportProbe", withExtension: "ttc")
        )
        let metadata = try ReaderAppearanceLibrary.inspectFontMetadata(at: sourceFontURL, ext: "ttc")
        XCTAssertEqual(metadata.candidates.map(\.postScriptName), ["HJMYImportProbe-Regular", "HJMYImportProbe-Bold"])

        let previousGate = PremiumGate.current
        PremiumGate.current = nil
        defer { PremiumGate.current = previousGate }

        let imported = try await library.importFont(sourceFontURL)
        XCTAssertEqual(imported.postScriptName, "HJMYImportProbe-Regular")
        XCTAssertTrue(library.fonts.contains(where: { $0.id == imported.id }))
        XCTAssertNotNil(UIFont(name: imported.postScriptName, size: 20))

        let reused = try await library.importFont(sourceFontURL, reusingExisting: true)
        XCTAssertEqual(reused.id, imported.id)
        XCTAssertEqual(library.fonts.count, 1)

        try library.deleteFont(imported, selectedName: "")
        XCTAssertFalse(library.fonts.contains(where: { $0.id == imported.id }))
    }
}
