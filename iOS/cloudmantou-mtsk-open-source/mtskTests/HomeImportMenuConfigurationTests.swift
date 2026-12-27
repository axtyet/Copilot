import XCTest
@testable import mtsk

final class HomeImportMenuConfigurationTests: XCTestCase {
    @MainActor
    func testCustomMenuRoundTripsThroughFullAndSelectiveBackup() throws {
        let key = HomeImportMenuConfiguration.storageKey
        let suite = "HomeImportMenuBackup.\(UUID().uuidString)"
        let source = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { source.removePersistentDomain(forName: suite) }
        var menu = HomeImportMenuConfiguration.standard
        menu.setEnabled(false, for: .scanSourceQRCode)
        menu.setEnabled(true, for: .lanReading)
        menu.move(fromOffsets: IndexSet(integer: 4), toOffset: 0)
        let json = try XCTUnwrap(menu.encodedJSONString())
        source.set(json, forKey: key)

        let full = try BackupSettingsTransfer.collect(userDefaults: source, includeRSS: false)
        let keys = LocalBackupSettingPartition.bookshelfAndHomeSettingKeys
        let selective = try LocalBackupSettingPartition.validateSettingRecords(
            BackupPreferenceCodec.collectRecords(for: keys, from: source),
            allowedKeys: keys,
            rejectUnknownKeys: true
        )
        for records in [full, selective] {
            let targetSuite = "HomeImportMenuRestore.\(UUID().uuidString)"
            let target = try XCTUnwrap(UserDefaults(suiteName: targetSuite))
            defer { target.removePersistentDomain(forName: targetSuite) }
            try BackupSettingsTransfer.apply(records, userDefaults: target, emitNotifications: false)
            XCTAssertEqual(target.string(forKey: key), json)
            XCTAssertEqual(HomeImportMenuConfiguration.decoded(from: target.string(forKey: key)), menu)
        }
    }

    func testStandardKeepsOnlyThreePrimaryImportItemsEnabled() {
        let config = HomeImportMenuConfiguration.standard
        XCTAssertEqual(config.entries.map(\.id), [
            .importDocument,
            .scanSourceQRCode,
            .importSourceFromClipboard,
            .wifiTransfer,
            .lanReading
        ])
        XCTAssertEqual(config.visibleItems, [
            .importDocument,
            .scanSourceQRCode,
            .importSourceFromClipboard
        ])
        XCTAssertFalse(config.isEnabled(.wifiTransfer))
        XCTAssertFalse(config.isEnabled(.lanReading))
    }

    func testToggleAndPreventDisablingLastEnabledItem() {
        var config = HomeImportMenuConfiguration.standard
        XCTAssertTrue(config.setEnabled(true, for: .wifiTransfer))
        XCTAssertTrue(config.setEnabled(true, for: .lanReading))
        XCTAssertEqual(config.visibleItems.count, 5)

        XCTAssertTrue(config.setEnabled(false, for: .importDocument))
        XCTAssertTrue(config.setEnabled(false, for: .scanSourceQRCode))
        XCTAssertTrue(config.setEnabled(false, for: .importSourceFromClipboard))
        XCTAssertTrue(config.setEnabled(false, for: .wifiTransfer))
        XCTAssertEqual(config.visibleItems, [.lanReading])
        XCTAssertFalse(config.canDisable(.lanReading))
        XCTAssertFalse(config.setEnabled(false, for: .lanReading))
        XCTAssertEqual(config.visibleItems, [.lanReading])
    }

    func testMoveAndJSONRoundTripPreserveOrderAndState() throws {
        var config = HomeImportMenuConfiguration.standard
        XCTAssertTrue(config.setEnabled(true, for: .lanReading))
        XCTAssertTrue(config.move(fromOffsets: IndexSet(integer: 4), toOffset: 0))
        XCTAssertEqual(config.visibleItems.first, .lanReading)

        let encoded = try XCTUnwrap(config.encodedJSONString())
        XCTAssertTrue(HomeImportMenuConfiguration.isValidEncodedJSON(encoded))
        let decoded = HomeImportMenuConfiguration.decoded(from: encoded)
        XCTAssertEqual(decoded, config)
    }

    func testDecodeHandlesDuplicatesMissingItemsAllDisabledAndMalformedJSON() {
        let partialJSON = """
        [
          {"id":"wifiTransfer","isEnabled":true},
          {"id":"wifiTransfer","isEnabled":false},
          {"id":"lanReading","isEnabled":true}
        ]
        """
        let decodedPartial = HomeImportMenuConfiguration.decoded(from: partialJSON)
        XCTAssertEqual(decodedPartial.entries.map(\.id), [
            .wifiTransfer,
            .lanReading,
            .importDocument,
            .scanSourceQRCode,
            .importSourceFromClipboard
        ])
        XCTAssertTrue(decodedPartial.isEnabled(.wifiTransfer))
        XCTAssertTrue(decodedPartial.isEnabled(.lanReading))
        XCTAssertTrue(decodedPartial.isEnabled(.importDocument))

        let allDisabledJSON = """
        [
          {"id":"wifiTransfer","isEnabled":false},
          {"id":"lanReading","isEnabled":false},
          {"id":"importDocument","isEnabled":false},
          {"id":"scanSourceQRCode","isEnabled":false},
          {"id":"importSourceFromClipboard","isEnabled":false}
        ]
        """
        let recovered = HomeImportMenuConfiguration.decoded(from: allDisabledJSON)
        XCTAssertEqual(recovered.visibleItems, [.wifiTransfer])

        XCTAssertFalse(HomeImportMenuConfiguration.isValidEncodedJSON("{bad json"))
        XCTAssertFalse(HomeImportMenuConfiguration.isValidEncodedJSON(""))
        XCTAssertFalse(HomeImportMenuConfiguration.isValidEncodedJSON("[]"))
        XCTAssertEqual(HomeImportMenuConfiguration.decoded(from: "{bad json"), .standard)
    }

    func testValidatedClipboardTextRejectsEmptyOrInvalidAndReturnsTrimmedSourceURL() {
        XCTAssertNil(SourceImportLinkParser.validatedClipboardText(nil).text)
        XCTAssertNotNil(SourceImportLinkParser.validatedClipboardText("   \n ").errorMessage)
        XCTAssertNil(SourceImportLinkParser.validatedClipboardText("hello world").text)
        let valid = SourceImportLinkParser.validatedClipboardText("  https://example.com/sources.json\n")
        XCTAssertEqual(valid.text, "https://example.com/sources.json")
        XCTAssertNil(valid.errorMessage)
    }

    func testDeferredSiteManagerPresentationActionRespectsNavigationState() {
        XCTAssertEqual(
            ExternalSourceImportPreviewGate.presentationAction(isAlreadyInSiteManager: true, isAtHomeIdle: false),
            .alreadyInSiteManager
        )
        XCTAssertEqual(
            ExternalSourceImportPreviewGate.presentationAction(isAlreadyInSiteManager: true, isAtHomeIdle: true),
            .alreadyInSiteManager
        )
        XCTAssertEqual(
            ExternalSourceImportPreviewGate.presentationAction(isAlreadyInSiteManager: false, isAtHomeIdle: true),
            .presentNow
        )
        XCTAssertEqual(
            ExternalSourceImportPreviewGate.presentationAction(isAlreadyInSiteManager: false, isAtHomeIdle: false),
            .deferUntilHomeIdle
        )
    }
}
