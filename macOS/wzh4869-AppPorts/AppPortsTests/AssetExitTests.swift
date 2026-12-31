import XCTest
@testable import AppPorts

final class AssetExitTests: XCTestCase {
    private struct Runner: ShellCommandRunning {
        var path: String? = nil
        var output = "[Excluded]"
        var status: Int32 = 0
        var timedOut = false
        func run(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ShellCommandResult {
            if let path {
                XCTAssertEqual(executable, "/usr/bin/tmutil")
                XCTAssertEqual(arguments, ["isexcluded", path])
                XCTAssertGreaterThan(timeout, 0)
            }
            return .init(status: status, standardOutput: Data(output.utf8), standardError: Data(), timedOut: timedOut)
        }
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func fixture(_ root: URL, name: String = "Personal", type: DataDirType = .custom) throws -> ManagedAsset {
        let target = root.appendingPathComponent("External/" + name)
        let local = root.appendingPathComponent("Home/" + name)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let record = ManagedDataLinkRecord(operationID: UUID(), originalPath: local.path, destinationPath: target.path,
            destinationIdentity: try DataPathIdentity.capture(target), appName: name, dataDirType: type.rawValue)
        return .init(source: .link(record), local: local, external: target, name: name, custom: type == .custom)
    }

    private func service(_ root: URL, assets: [ManagedAsset] = [], pending: Int = 0) -> AssetExitService {
        AssetExitService(inventory: { AssetInventory(assets: assets, pending: pending) }, available: { 1_000_000 },
                         agentRequired: { false }, runner: Runner(),
                         makeLock: { OperationLock(fileURL: root.appendingPathComponent("operation.lock"), writerAdmissionCheck: {}) })
    }

    func testExclusionUsesDataPathAndRequiresSuccessfulUnambiguousResult() async throws {
        let root = try temporaryRoot()
        let personal = try fixture(root, name: "a | b")
        let cache = try fixture(root, name: "cache", type: .caches)
        var subject = service(root)
        subject.runner = Runner(path: personal.external.path)
        let excluded = await subject.backupStatus(personal, online: true)
        let skipped = await subject.backupStatus(cache, online: true)
        let offline = await subject.backupStatus(personal, online: false)
        XCTAssertEqual(excluded, .excluded)
        XCTAssertEqual(skipped, .notApplicable)
        XCTAssertEqual(offline, .unknown)
        for bad in [Runner(output: "unknown [Excluded]"), Runner(status: 1), Runner(timedOut: true)] {
            subject.runner = bad
            let result = await subject.backupStatus(personal, online: true)
            XCTAssertEqual(result, .unknown)
        }
        subject.runner = Runner(output: "[Included]   /tmp/file")
        let included = await subject.backupStatus(personal, online: true)
        XCTAssertEqual(included, .included)
    }

    func testOfflineAndEmptyAreDistinctInBothLedgers() async throws {
        let root = try temporaryRoot()
        let empty = try fixture(root, name: "A")
        let missing = try fixture(root, name: "B | C")
        try FileManager.default.removeItem(at: missing.external)
        let report = try await service(root, assets: [missing, empty]).inspect()
        XCTAssertEqual(report.rows.map(\.bytes), [0, nil])
        XCTAssertNil(report.total)
        XCTAssertFalse(report.canRestore)
        XCTAssertFalse(report.canDisable)
        let data = try report.export(.json)
        let dictionary = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try XCTUnwrap(dictionary["assets"] as? [[String: Any]])
        XCTAssertEqual(rows[0]["bytes"] as? Int, 0)
        XCTAssertNil(rows[1]["bytes"])
        XCTAssertEqual(rows[1]["externalPath"] as? String, missing.external.path)
        XCTAssertEqual(rows[0]["timeMachine"] as? String, "excluded")
        let markdown = String(decoding: try report.export(.markdown), as: UTF8.self)
        XCTAssertTrue(markdown.contains(missing.local.path))
        XCTAssertTrue(markdown.contains(AssetExitReport.size(nil)))
    }

    func testCapacityPendingAndStaleInventoryBlockRestoration() async throws {
        let root = try temporaryRoot()
        let item = try fixture(root)
        try Data(repeating: 1, count: 4096).write(to: item.external.appendingPathComponent("payload"))
        var subject = service(root, assets: [item])
        let report = try await subject.inspect()
        XCTAssertTrue(report.canRestore)
        subject.available = { 1 }
        let short = try await subject.inspect()
        XCTAssertEqual(short.shortage, 4095)
        XCTAssertFalse(short.canRestore)
        let stale = try fixture(root)
        for blocked in [subject, service(root, assets: [stale]), service(root, assets: [item], pending: 1)] {
            do {
                try await blocked.restore(report, progress: { _ in }) { _, _ in XCTFail("Unexpected write"); return nil }
                XCTFail("Expected refusal")
            } catch {}
            XCTAssertFalse(OperationLock.isCurrentlyHeld(fileURL: root.appendingPathComponent("operation.lock")))
        }
    }

    func testStopsOnFirstWarningAndKeepsAgentsEnabled() async throws {
        let root = try temporaryRoot()
        let first = try fixture(root, name: "a")
        let second = try fixture(root, name: "b")
        let subject = service(root, assets: [second, first])
        let report = try await subject.inspect()
        do {
            try await subject.restore(report, progress: { _ in }) { asset, _ in
                XCTAssertEqual(asset.id, first.id)
                XCTAssertTrue(OperationLock.isCurrentlyHeld(fileURL: root.appendingPathComponent("operation.lock")))
                return "retained"
            }
            XCTFail("Expected warning")
        } catch { XCTAssertEqual(error.localizedDescription, "retained") }
        var required = service(root)
        required.agentRequired = { true }
        for blocked in [required, subject, service(root, pending: 1)] {
            do {
                try await blocked.disableAgents { XCTFail("Unsafe agent removal") }
                XCTFail("Expected refusal")
            } catch {}
        }
    }

    func testAppOnCorrectDiskWithReplacedBundleIdentifierIsNotRestored() async throws {
        let root = try temporaryRoot()
        let external = root.appendingPathComponent("External/Fixture.app")
        let local = root.appendingPathComponent("Applications/Fixture.app")
        let contents = external.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = contents.appendingPathComponent("Info.plist")
        let replacement = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.fixture.changed"],
                                                              format: .xml, options: 0)
        try replacement.write(to: plist)
        let record = AppSearchRecord(name: "Fixture", localPath: local.path, externalPath: external.path,
            volumeUUID: try XCTUnwrap(DiskUtility.mountedVolumeUUID(at: external)), expectsLocalEntry: false,
            targetBundleIdentifier: "org.fixture.original")
        let asset = ManagedAsset(source: .application(record), local: local, external: external, name: "Fixture", custom: false)
        let subject = service(root, assets: [asset])
        let report = try await subject.inspect()
        XCTAssertTrue(report.canRestore)
        do {
            try await subject.restore(report, progress: { _ in })
            XCTFail("Expected an identity conflict")
        } catch AssetError.conflict(let path) { XCTAssertEqual(path, external.path) }
        XCTAssertEqual(try Data(contentsOf: plist), replacement)
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.path))
    }

    func testGuardianRequiresReadableRecordsAndNoOutstandingRegistrationsOrRollbacks() throws {
        let root = try temporaryRoot()
        XCTAssertFalse(try AssetExitService.requiresUpdateGuardian(at: root))
        for file in ["homebrew-casks/installed.json", "shipit-recovery/app.rollback.json",
                     "shipit-recovery/app.rollback-intent.json"] {
            let url = root.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
            XCTAssertTrue(try AssetExitService.requiresUpdateGuardian(at: root))
            try FileManager.default.removeItem(at: url)
        }
        try Data("invalid".utf8).write(to: root.appendingPathComponent("update-guardian-notices.json"))
        XCTAssertThrowsError(try AssetExitService.requiresUpdateGuardian(at: root))
    }

    func testRestoresTwoRealManagedLinksAndOnlyDisablesAfterSeparateAction() async throws {
        let root = try temporaryRoot()
        let home = root.appendingPathComponent("Home")
        let external = root.appendingPathComponent("External")
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        let store = ContainerMountStore(fileURL: root.appendingPathComponent("ledger.plist"))
        let apps = AppSearchRecordStore(fileURL: root.appendingPathComponent("apps.json"))
        let transfers = AppTransferStore(directoryURL: root.appendingPathComponent("transfers"))
        let mover = DataDirMover(homeDir: home, store: store, runner: Runner(status: 1))
        var subject = service(root)
        subject.inventory = { try .load(store: store, apps: apps, transfers: transfers) }
        subject.mover = mover
        for name in [".asset-a", ".asset-b"] {
            let local = home.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
            try Data(name.utf8).write(to: local.appendingPathComponent("payload"))
            let item = DataDirItem(name: name, path: local, type: .custom, priority: .optional, description: "")
            _ = try await mover.migrateAndComplete(item: item, to: external, progressHandler: nil)
        }
        let before = try await subject.inspect()
        XCTAssertEqual(before.rows.count, 2)
        try await subject.restore(before, progress: { _ in })
        for row in before.rows {
            let url = row.asset.local
            XCTAssertEqual(url.resolvingSymlinksInPath().path, url.path)
            XCTAssertEqual(try Data(contentsOf: url.appendingPathComponent("payload")), Data(url.lastPathComponent.utf8))
            XCTAssertFalse(FileManager.default.fileExists(atPath: row.asset.external.path))
        }
        let after = try await subject.inspect()
        XCTAssertTrue(after.canDisable)
        let marker = root.appendingPathComponent("confirmed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        try await subject.disableAgents { try Data().write(to: marker) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }
}
