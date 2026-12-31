import Foundation

struct AssetExitReport: Sendable {
    enum Backup: String, Codable, Sendable { case excluded, included, unknown, notApplicable }

    struct Row: Sendable {
        let asset: ManagedAsset
        let bytes: Int64?
        let backup: Backup
    }

    let date = Date()
    let rows: [Row]
    let pending: Int
    let available: Int64?
    let agentRequired: Bool

    var total: Int64? {
        var sum: Int64 = 0
        for row in rows {
            guard let bytes = row.bytes, bytes >= 0, bytes <= Int64.max - sum else { return nil }
            sum += bytes
        }
        return sum
    }
    var shortage: Int64? {
        guard let total, let available else { return nil }
        return max(0, total - available)
    }
    var canRestore: Bool { !rows.isEmpty && pending == 0 && shortage == 0 }
    var canDisable: Bool { rows.isEmpty && pending == 0 && !agentRequired }

    static func size(_ bytes: Int64?) -> String {
        guard let bytes else { return "未知大小".localized }
        return LocalizedByteCountFormatter.string(fromByteCount: bytes)
    }

    enum Format: String { case markdown = "md", json }

    // The ledger contains paths and volume identities, never credentials or cleanup rights.
    private struct Entry: Encodable {
        let name: String
        let kind: PortableAsset.Kind
        let localPath: String
        let externalPath: String
        let volumeUUID: String?
        let bundleID: String?
        let dataType: String?
        let bytes: Int64?
        let timeMachine: Backup

        init(_ row: Row) {
            let asset = row.asset
            name = asset.name
            localPath = asset.local.path
            bytes = row.bytes
            timeMachine = row.backup
            switch asset.source {
            case .application(let app):
                kind = .application
                externalPath = app.externalPath
                volumeUUID = app.volumeUUID
                bundleID = app.targetBundleIdentifier
                dataType = nil
            case .link(let link):
                kind = .directory
                externalPath = link.destinationPath
                volumeUUID = link.destinationIdentity.volumeUUID
                bundleID = link.bundleIdentifier
                dataType = link.dataDirType
            case .mount(let mount):
                kind = mount.effectiveBackingEngine == .sparseBundle ? .image : .volume
                externalPath = mount.imagePath ?? mount.externalRootPath
                volumeUUID = mount.volumeUUID
                bundleID = mount.bundleIdentifier
                dataType = mount.dataDirType
            }
        }
    }

    func export(_ format: Format) throws -> Data {
        struct Ledger: Encodable {
            let date: Date
            let totalBytes: Int64?
            let availableBytes: Int64?
            let pending: Int
            let assets: [Entry]
        }
        let entries = rows.map(Entry.init)
        if format == .json {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return try encoder.encode(Ledger(date: date, totalBytes: total, availableBytes: available,
                                             pending: pending, assets: entries))
        }
        var lines = ["# AppPorts · " + "资产清单与全部撤回检查".localized, date.ISO8601Format(), "",
                     "已迁移资产".localized + " · " + Self.size(total), "",
                     "本机磁盘".localized + " · " + Self.size(available), "",
                     "待完成".localized + " · " + String(pending)]
        for entry in entries {
            // Indented code keeps user-supplied paths literal, including pipes and backticks.
            lines += ["", "    " + [entry.name, entry.kind.rawValue, entry.dataType, entry.bundleID,
                entry.localPath, entry.externalPath, entry.volumeUUID, Self.size(entry.bytes),
                "Time Machine · " + entry.timeMachine.rawValue].compactMap { $0 }
                .map { $0.debugDescription }.joined(separator: "\n    ")]
        }
        return Data(lines.joined(separator: "\n").utf8)
    }
}

struct AssetExitService: Sendable {
    var inventory: @Sendable () throws -> AssetInventory = { try .load() }
    var available: @Sendable () -> Int64? = {
        StorageSpaceSnapshot.read(at: URL(fileURLWithPath: "/System/Volumes/Data"))?.available
    }
    var agentRequired: @Sendable () throws -> Bool = {
        if try ContainerMountAgentInstaller.requiresAgent(store: .shared) { return true }
        return try requiresUpdateGuardian(at: WriterAdmission.defaultDataDirectory)
    }
    var runner: any ShellCommandRunning = ProcessCommandRunner(captureLimit: 8192)
    var mover = DataDirMover()
    var makeLock: @Sendable () -> OperationLock = { OperationLock() }

    // The diagnostics snapshot treats unreadable directories as empty. Disabling the
    // guardian requires a successful read of the registrations and rollback intents.
    static func requiresUpdateGuardian(at directory: URL) throws -> Bool {
        func files(_ name: String) throws -> [String] {
            let url = directory.appendingPathComponent(name)
            guard try AppTransferStore.exists(url) else { return [] }
            return try FileManager.default.contentsOfDirectory(atPath: url.path)
        }
        if try files("homebrew-casks").contains(where: { $0.hasSuffix(".json") }) { return true }
        if try files("shipit-recovery").contains(where: {
            $0.hasSuffix(".rollback.json") || $0.hasSuffix(".rollback-intent.json")
        }) { return true }
        let records = AppSearchRecordStore(fileURL: directory.appendingPathComponent("app-search-records.json"))
        if try !ShipItUpdateRecovery(records: records).monitoredBundleIdentifiers().isEmpty { return true }
        let guardian = UpdateGuardianMaintenance(records: records, dataDirectory: directory, homebrewRouting: nil)
        if try AppTransferStore.exists(guardian.noticesFileURL) {
            let data = try SignatureRecordFile.data(at: guardian.noticesFileURL, maxBytes: 1_048_576)
            let notices = try JSONDecoder().decode([UpdateGuardianMaintenance.PendingLocalReplacement].self, from: data)
            return !notices.isEmpty
        }
        return false
    }

    func inspect() async throws -> AssetExitReport {
        let list = try inventory()
        var rows: [AssetExitReport.Row] = []
        for asset in list.assets.sorted(by: Self.precedes) {
            try Task.checkCancellation()
            let bytes = await Self.measure(asset)
            let backup = await backupStatus(asset, online: bytes != nil)
            rows.append(.init(asset: asset, bytes: bytes, backup: backup))
        }
        try Task.checkCancellation()
        let required = rows.isEmpty ? (try? agentRequired()) != false : true
        return AssetExitReport(rows: rows, pending: list.pending, available: available(), agentRequired: required)
    }

    private static func precedes(_ left: ManagedAsset, _ right: ManagedAsset) -> Bool {
        func priority(_ asset: ManagedAsset) -> Int {
            if case .application = asset.source { return 0 }
            return asset.local.pathComponents.count
        }
        return priority(left) == priority(right) ? left.id < right.id : priority(left) > priority(right)
    }

    private static func measure(_ asset: ManagedAsset) async -> Int64? {
        await DiskScanScheduler.run(at: asset.dataURL) { cancelled -> Int64? in
            do {
                try asset.verifyOnline()
                let size = measureDirectorySize(at: asset.dataURL, useCache: false, allowWriteToCache: false,
                                                shouldCancel: cancelled)
                try asset.verifyOnline()
                return size.isComplete ? size.bytes : nil
            } catch { return nil }
        }
    }

    func backupStatus(_ asset: ManagedAsset, online: Bool) async -> AssetExitReport.Backup {
        let type: String
        switch asset.source {
        case .application: return .notApplicable
        case .link(let link): type = link.dataDirType
        case .mount(let mount): type = mount.dataDirType
        }
        let personal: [DataDirType] = [.custom, .containers, .groupContainers, .applicationSupport, .preferences]
        guard asset.custom || personal.contains(where: { $0.rawValue == type }) else { return .notApplicable }
        guard online, let result = try? await runner.run(executable: "/usr/bin/tmutil",
            arguments: ["isexcluded", asset.dataURL.path], timeout: 5), result.status == 0,
            !result.timedOut, !result.outputWasTruncated else { return .unknown }
        switch result.stdoutText.split(whereSeparator: { $0.isWhitespace }).first {
        case "[Excluded]": return .excluded
        case "[Included]": return .included
        default: return .unknown
        }
    }

    private func withLock(_ operation: () async throws -> Void) async throws {
        try await MigrationExecution.$managed.withValue(true) {
            let lock = makeLock()
            guard await lock.acquire(timeout: OperationLock.appWaitTimeout) else {
                throw lock.diagnosticFailure(scope: .global)
            }
            defer { lock.release() }
            try Task.checkCancellation()
            try await operation()
        }
    }

    func restore(_ report: AssetExitReport, progress: @MainActor @Sendable (String) -> Void,
                 perform: (@Sendable (ManagedAsset, Int64) async throws -> String?)? = nil) async throws {
        guard report.canRestore else { throw AssetError.incomplete }
        try await withLock {
            var remaining = report.rows[...]
            for (index, row) in report.rows.enumerated() {
                try Task.checkCancellation()
                let list = try inventory()
                guard list.pending == 0, list.assets.count == remaining.count,
                      zip(list.assets.sorted(by: Self.precedes), remaining).allSatisfy({ $0.matches($1.asset) }) else {
                    throw AssetError.incomplete
                }
                let asset = row.asset
                await progress(String(format: "正在还原 %lld / %lld：%@".localized, Int64(index + 1),
                                      Int64(report.rows.count), asset.name))
                guard let bytes = await Self.measure(asset), let free = available() else { throw AssetError.incomplete }
                let required = remaining.dropFirst().reduce(bytes) { sum, next in
                    let additional = next.bytes ?? 0
                    return additional > Int64.max - sum ? Int64.max : sum + additional
                }
                guard required <= free else {
                    throw AssetExitError(String(format: "本机还差 %@".localized, AssetExitReport.size(required - free)))
                }
                try Task.checkCancellation()
                let operation = perform ?? { try await restoreOne($0, bytes: $1) }
                if let warning = try await operation(asset, bytes) { throw AssetExitError(warning) }
                remaining.removeFirst()
            }
            let final = try inventory()
            guard final.pending == 0, final.assets.isEmpty else { throw AssetError.incomplete }
        }
    }

    private func restoreOne(_ asset: ManagedAsset, bytes: Int64) async throws -> String? {
        try asset.verifyOnline()
        guard await !MigrationApplicationState.isRunning(appURL: asset.dataURL, bundleIdentifier: asset.bundleID) else {
            throw AssetExitError(asset.name + " · " + "该应用正在运行。请先退出应用，然后再试。".localized)
        }
        switch asset.source {
        case .application(let record):
            let scanner = AppScanner()
            let flags = await scanner.detectAppStoreAndIOSApp(at: asset.external)
            if let expected = record.targetBundleIdentifier,
               await scanner.readBundleIdentifier(from: asset.external) != expected {
                throw AssetError.conflict(asset.external.path)
            }
            guard asset.external.pathExtension.lowercased() == "app",
                  AppMigrationService.folderMirrorExternalURL(at: asset.local.deletingLastPathComponent()) == nil,
                  StorageCapabilityProbe.probe(destination: asset.external)?.mayHoldDegradedBundle != true else {
                throw AssetExitError(String(format: "请在应用迁移页单独还原「%@」。".localized, asset.name))
            }
            let masDirectory = AppMigrationService.masApplicationsURL(for: asset.external)
            let app = AppItem(name: asset.external.lastPathComponent, path: asset.external,
                              status: record.expectsLocalEntry ? AppStatus.linked : AppStatus.unlinked,
                              isAppStoreApp: flags.isAppStore,
                              isMASExternal: flags.isAppStore && AppMigrationService.isMASExternalInstallSupported
                                  && asset.external.deletingLastPathComponent().path == masDirectory.path,
                              isIOSApp: flags.isIOS)
            let result = try await AppMigrationService().moveBack(app: app, localDestinationURL: asset.local,
                                                                  progressHandler: nil)
            guard result.isSwitchComplete else { return result.transferResult.pendingMessage ?? AssetError.incomplete.localizedDescription }
            try AppPortalMaintenance.recordCompletedTransfer(.movedBack(app, localDestination: asset.local,
                externalSourceRemains: result.externalSourceRemains, retiredLocalURLs: result.retiredLocalPortalURLs))
            return result.transferResult.pendingMessage
        case .link(let record):
            guard let type = DataDirType(rawValue: record.dataDirType) else { throw AssetError.invalid }
            let item = DataDirItem(name: asset.name, path: asset.local, type: type, priority: .critical,
                description: "", associatedAppName: asset.name, associatedBundleIdentifier: record.bundleIdentifier,
                status: DataDirStatus.linked, sizeBytes: bytes, hasManagedLinkRecord: true, linkedDestination: asset.external)
            return try await mover.restoreAndComplete(item: item, progressHandler: nil).cleanupWarning
        case .mount(let record):
            return try await BackingEngineWiring.migrator().restoreAndComplete(record: record,
                estimatedTotalBytes: bytes, progressHandler: nil)?.message
        }
    }

    func disableAgents(apply: @Sendable () throws -> Void = {
        UserDefaults.standard.set(false, forKey: BackgroundAgentPreferences.diskMaintenanceKey)
        UserDefaults.standard.set(false, forKey: BackgroundAgentPreferences.updateGuardianKey)
        try BackgroundAgents.applyConfiguration(
            diskMaintenance: { try ContainerMountAgentInstaller.synchronizeConfiguration() },
            updateGuardian: { try UpdateRecoveryAgentInstaller.synchronizeConfiguration() })
    }) async throws {
        try await withLock {
            let list = try inventory()
            guard list.assets.isEmpty, list.pending == 0, try !agentRequired() else { throw AssetError.incomplete }
            try apply()
        }
    }
}

private struct AssetExitError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private extension ManagedAsset {
    var bundleID: String? {
        switch source {
        case .application(let app): return app.targetBundleIdentifier
        case .link(let link): return link.bundleIdentifier
        case .mount(let mount): return mount.bundleIdentifier
        }
    }

    func matches(_ other: ManagedAsset) -> Bool {
        switch (source, other.source) {
        case (.application(let lhs), .application(let rhs)): return lhs == rhs
        case (.link(let lhs), .link(let rhs)): return lhs == rhs
        case (.mount(let lhs), .mount(let rhs)): return lhs == rhs
        default: return false
        }
    }
}
