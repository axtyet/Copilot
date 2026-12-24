import CloudKit
import Foundation
import XCTest
@testable import mtsk

final class CloudKitReadingSyncGuardTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "CloudKitReadingSyncGuardTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    // MARK: - Entitlement evaluation

    func testEvaluateSelectsPreferredContainerWhenEntitled() {
        let entitlements: [String: Any] = [
            "com.apple.developer.icloud-services": ["CloudDocuments", "CloudKit"],
            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.mantou.mtsk"],
        ]
        XCTAssertEqual(
            CloudKitEntitlementInspector.evaluate(
                entitlements: entitlements,
                preferredContainer: "iCloud.com.mantou.mtsk"
            ),
            .available(containerIdentifier: "iCloud.com.mantou.mtsk")
        )
    }

    func testUnrelatedContainerIsNotUsedForReadingData() {
        let entitlements: [String: Any] = [
            "com.apple.developer.icloud-services": ["CloudKit"],
            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.custom.reader"],
        ]
        XCTAssertEqual(
            CloudKitEntitlementInspector.evaluate(
                entitlements: entitlements,
                preferredContainer: "iCloud.com.mantou.mtsk"
            ),
            .unavailable(reason: CloudKitEntitlementInspector.mismatchedContainerMessage)
        )
    }

    func testEvaluateRejectsMissingCloudKitService() {
        let entitlements: [String: Any] = [
            "com.apple.developer.icloud-services": ["CloudDocuments"],
            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.mantou.mtsk"],
        ]
        if case .unavailable = CloudKitEntitlementInspector.evaluate(entitlements: entitlements) {
            // Expected
        } else {
            XCTFail("Expected CloudKit to be unavailable without CloudKit service entitlement")
        }
    }

    func testEvaluateRejectsEmptyContainerList() {
        let entitlements: [String: Any] = [
            "com.apple.developer.icloud-services": ["CloudKit"],
            "com.apple.developer.icloud-container-identifiers": [],
        ]
        if case .unavailable = CloudKitEntitlementInspector.evaluate(entitlements: entitlements) {
            // Expected
        } else {
            XCTFail("Expected CloudKit to be unavailable without container identifiers")
        }
    }

    func testSignatureWithoutEntitlementsCannotEnableSync() {
        for result in [CloudKitEntitlementInspector.MachOEntitlementResult.signedWithoutEntitlements, .unsigned] {
            XCTAssertEqual(CloudKitEntitlementInspector.availability(for: result, bundleID: "app"),
                           .unavailable(reason: CloudKitEntitlementInspector.missingEntitlementMessage))
        }
        for result in [CloudKitEntitlementInspector.MachOEntitlementResult.derOnly, .unreadable] {
            XCTAssertEqual(CloudKitEntitlementInspector.availability(for: result, bundleID: "app"),
                           .unavailable(reason: CloudKitEntitlementInspector.unverifiedMessage))
        }
    }

    func testResignedBundleNeedsMatchingSignatureAndProfile() {
        let bundle = "com.example.reader.resigned"
        let container = "iCloud." + bundle
        let signed: [String: Any] = [
            "application-identifier": "TEAM." + bundle,
            "com.apple.developer.icloud-services": ["CloudKit"],
            "com.apple.developer.icloud-container-identifiers": [container]
        ]
        let result = CloudKitEntitlementInspector.availability(for: .plist(signed), bundleID: bundle, profile: signed)
        XCTAssertEqual(result, .available(containerIdentifier: container))
        for key in signed.keys {
            var profile = signed
            profile.removeValue(forKey: key)
            guard case .unavailable = CloudKitEntitlementInspector.availability(
                for: .plist(signed), bundleID: bundle, profile: profile
            ) else { return XCTFail("Incomplete profile accepted") }
        }
        var stale = signed
        for identifier in ["*", "iCloud.com.example.reader"] {
            stale["com.apple.developer.icloud-container-identifiers"] = [identifier]
            guard case .unavailable = CloudKitEntitlementInspector.availability(
                for: .plist(stale), bundleID: bundle, profile: signed
            ) else { return XCTFail("Unexpected container accepted") }
        }
    }

    @MainActor
    func testUnreadableSignatureClearsSyncAndBlocksRetry() {
        defaults.set(true, forKey: CloudKitReadingSyncEngine.enabledKey)
        let engine = CloudKitReadingSyncEngine(defaults: defaults) {
            CloudKitEntitlementInspector.availability(for: .unreadable, bundleID: "com.example.reader")
        }
        XCTAssertFalse(engine.isEnabled)
        XCTAssertFalse(engine.enable())
        XCTAssertFalse(defaults.bool(forKey: CloudKitReadingSyncEngine.enabledKey))
        XCTAssertEqual(engine.unavailableReason, CloudKitEntitlementInspector.unverifiedMessage)
    }

    func testCloudKitCallbackEntitlementErrors() {
        let missing = CKError(.missingEntitlement)
        XCTAssertTrue(CloudKitReadingSyncEngine.isMissingEntitlement(missing))
        let partial = CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: ["one": missing]])
        XCTAssertTrue(CloudKitReadingSyncEngine.isMissingEntitlement(partial))
        XCTAssertFalse(CloudKitReadingSyncEngine.isMissingEntitlement(CKError(.networkFailure)))
    }

    func testInspectMachOParsesEmbeddedCodeSignatureEntitlements() {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
            <key>com.apple.developer.icloud-services</key>
            <array><string>CloudKit</string></array>
            <key>com.apple.developer.icloud-container-identifiers</key>
            <array><string>iCloud.com.mantou.mtsk</string></array>
        </dict></plist>
        """
        let machO = Self.makeMachO64(codeSignBlobs: [(slot: 5, magic: 0xfade_7171, payload: Data(plist.utf8))])
        switch CloudKitEntitlementInspector.inspectMachO(data: machO) {
        case .plist(let dict):
            XCTAssertEqual(
                CloudKitEntitlementInspector.evaluate(entitlements: dict),
                .available(containerIdentifier: "iCloud.com.mantou.mtsk")
            )
        default:
            XCTFail("Expected embedded XML entitlements plist from LC_CODE_SIGNATURE")
        }
    }

    func testInspectMachODetectsSignedBinaryWithoutEntitlements() {
        let machO = Self.makeMachO64(codeSignBlobs: [(slot: 0, magic: 0xfade_0c02, payload: Data([1, 2, 3, 4]))])
        if case .signedWithoutEntitlements = CloudKitEntitlementInspector.inspectMachO(data: machO) {
            // Expected
        } else {
            XCTFail("Expected signedWithoutEntitlements when LC_CODE_SIGNATURE has no entitlement blobs")
        }
    }

    func testInspectMachODetectsDEROnlyEntitlements() {
        let machO = Self.makeMachO64(codeSignBlobs: [(slot: 7, magic: 0xfade_7172, payload: Data([0x30, 0x00]))])
        if case .derOnly = CloudKitEntitlementInspector.inspectMachO(data: machO) {
            // Expected
        } else {
            XCTFail("Expected derOnly when only DER entitlements blob is present")
        }
    }

    func testInspectMachODetectsUnsignedBinary() {
        let machO = Self.makeMachO64(codeSignBlobs: nil)
        if case .unsigned = CloudKitEntitlementInspector.inspectMachO(data: machO) {
            // Expected
        } else {
            XCTFail("Expected unsigned when Mach-O has no LC_CODE_SIGNATURE")
        }
    }

    // MARK: - Objective-C exception guard

    func testObjCExceptionBridgeCatchesNSException() {
        XCTAssertThrowsError(try ObjCExceptionBridge.execute {
            NSException(
                name: .internalInconsistencyException,
                reason: "Missing com.apple.developer.icloud-services entitlement",
                userInfo: nil
            ).raise()
        }) { error in
            XCTAssertTrue(error.localizedDescription.contains("icloud-services"))
        }
    }

    // MARK: - Sync engine boot-loop healing and toggle protection

    @MainActor
    func testInitHealsPersistedEnabledFlagWhenCloudKitUnavailable() {
        defaults.set(true, forKey: CloudKitReadingSyncEngine.enabledKey)
        let reason = "missing cloudkit"
        let engine = CloudKitReadingSyncEngine(
            defaults: defaults,
            availabilityProvider: { .unavailable(reason: reason) }
        )

        XCTAssertFalse(engine.isEnabled)
        XCTAssertFalse(defaults.bool(forKey: CloudKitReadingSyncEngine.enabledKey))
        XCTAssertEqual(engine.status, .failed(reason))
        XCTAssertEqual(engine.unavailableReason, reason)
    }

    @MainActor
    func testEnableRefusesAndDoesNotPersistWhenCloudKitUnavailable() {
        let reason = "missing cloudkit"
        let engine = CloudKitReadingSyncEngine(
            defaults: defaults,
            availabilityProvider: { .unavailable(reason: reason) }
        )

        XCTAssertFalse(engine.enable())
        XCTAssertFalse(engine.isEnabled)
        XCTAssertFalse(defaults.bool(forKey: CloudKitReadingSyncEngine.enabledKey))
        XCTAssertEqual(engine.status, .failed(reason))
    }

    @MainActor
    func testDirectIsEnabledAssignmentDoesNotPersistTrueWhenUnavailable() async {
        let reason = "missing cloudkit"
        let engine = CloudKitReadingSyncEngine(
            defaults: defaults,
            availabilityProvider: { .unavailable(reason: reason) }
        )

        engine.isEnabled = true
        XCTAssertFalse(defaults.bool(forKey: CloudKitReadingSyncEngine.enabledKey))
        await Task.yield()
        XCTAssertFalse(engine.isEnabled)
        XCTAssertEqual(engine.status, .failed(reason))
    }

    // MARK: - Synthetic Mach-O builder

    private static func makeMachO64(codeSignBlobs: [(slot: UInt32, magic: UInt32, payload: Data)]?) -> Data {
        var data = Data()
        let hasCodeSign = codeSignBlobs != nil
        let ncmds: UInt32 = hasCodeSign ? 1 : 0
        let sizeofcmds: UInt32 = hasCodeSign ? 16 : 0

        // mach_header_64 (32 bytes, little-endian)
        appendUInt32LE(&data, 0xfeed_facf) // MH_MAGIC_64
        appendUInt32LE(&data, 0x0100_000c) // CPU_TYPE_ARM64
        appendUInt32LE(&data, 0)           // cpusubtype
        appendUInt32LE(&data, 2)           // MH_EXECUTE
        appendUInt32LE(&data, ncmds)
        appendUInt32LE(&data, sizeofcmds)
        appendUInt32LE(&data, 0)           // flags
        appendUInt32LE(&data, 0)           // reserved

        guard let blobs = codeSignBlobs else {
            return data
        }

        // Build CS_SuperBlob (big-endian)
        let headerAndIndexSize = 12 + blobs.count * 8
        var superBlob = Data()
        var blobBodies = Data()
        var indexEntries: [(slot: UInt32, offset: UInt32)] = []

        for blob in blobs {
            let offset = UInt32(headerAndIndexSize + blobBodies.count)
            indexEntries.append((blob.slot, offset))
            appendUInt32BE(&blobBodies, blob.magic)
            appendUInt32BE(&blobBodies, UInt32(8 + blob.payload.count))
            blobBodies.append(blob.payload)
        }

        let totalSuperSize = UInt32(headerAndIndexSize + blobBodies.count)
        appendUInt32BE(&superBlob, 0xfade_0cc0) // CSMAGIC_EMBEDDED_SIGNATURE
        appendUInt32BE(&superBlob, totalSuperSize)
        appendUInt32BE(&superBlob, UInt32(blobs.count))
        for entry in indexEntries {
            appendUInt32BE(&superBlob, entry.slot)
            appendUInt32BE(&superBlob, entry.offset)
        }
        superBlob.append(blobBodies)

        // LC_CODE_SIGNATURE (16 bytes, little-endian)
        let csOffset = UInt32(32 + 16)
        appendUInt32LE(&data, 0x1d) // LC_CODE_SIGNATURE
        appendUInt32LE(&data, 16)   // cmdsize
        appendUInt32LE(&data, csOffset)
        appendUInt32LE(&data, UInt32(superBlob.count))
        data.append(superBlob)
        return data
    }

    private static func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xff))
        data.append(UInt8((value >> 8) & 0xff))
        data.append(UInt8((value >> 16) & 0xff))
        data.append(UInt8((value >> 24) & 0xff))
    }

    private static func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8((value >> 24) & 0xff))
        data.append(UInt8((value >> 16) & 0xff))
        data.append(UInt8((value >> 8) & 0xff))
        data.append(UInt8(value & 0xff))
    }
}
