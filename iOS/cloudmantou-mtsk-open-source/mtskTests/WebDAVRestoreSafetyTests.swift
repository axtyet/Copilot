import Foundation
import XCTest
@testable import mtsk

final class WebDAVRestoreSafetyTests: XCTestCase {
    private static let configA = WebDAVBackupConfiguration(
        endpoint: "https://webdav-a.example.com/backups/",
        username: "alice",
        password: "secret"
    )
    private static let configAEquivalent = WebDAVBackupConfiguration(
        endpoint: "https://webdav-a.example.com/backups",
        username: " alice ",
        password: "secret"
    )
    private static let configB = WebDAVBackupConfiguration(
        endpoint: "https://webdav-b.example.com/backups/",
        username: "bob",
        password: "secret"
    )
    private static let fileA = WebDAVBackupRemoteFile(
        name: "mtsk-backup-A.mtskbackup",
        url: URL(string: "https://webdav-a.example.com/backups/mtsk-backup-A.mtskbackup")!,
        size: 1024,
        modifiedAt: Date(timeIntervalSince1970: 1_720_000_000)
    )
    private static let fileB = WebDAVBackupRemoteFile(
        name: "mtsk-backup-B.mtskbackup",
        url: URL(string: "https://webdav-a.example.com/backups/mtsk-backup-B.mtskbackup")!,
        size: 2048,
        modifiedAt: Date(timeIntervalSince1970: 1_720_000_500)
    )

    @MainActor
    func testCredentialScopeKeyNormalizesEquivalentDirectoryAndSeparatesAccounts() {
        XCTAssertEqual(
            MeViewModel.credentialScopeKey(for: Self.configA),
            MeViewModel.credentialScopeKey(for: Self.configAEquivalent)
        )
        XCTAssertNotEqual(
            MeViewModel.credentialScopeKey(for: Self.configA),
            MeViewModel.credentialScopeKey(for: Self.configB)
        )
        let anon = WebDAVBackupConfiguration(endpoint: "https://webdav-a.example.com/backups/", username: "", password: "")
        XCTAssertNotEqual(
            MeViewModel.credentialScopeKey(for: Self.configA),
            MeViewModel.credentialScopeKey(for: anon)
        )
    }

    @MainActor
    func testPreviewFailureRecordsPreviewRetryAndNeverWritesOnRetry() async throws {
        let localDate = Date(timeIntervalSince1970: 1_720_000_000)
        let remoteDate = Date(timeIntervalSince1970: 1_720_010_000)
        let bookID = "src::https://example.com/protected"
        let validRemoteData = try encodeBackup(entries: [
            makeEntry(bookID: bookID, title: "远端新标题", updatedAt: remoteDate, isInBookshelf: true)
        ])

        let attemptBox = DownloadAttemptCounter()
        let fixture = try await makeFixture(
            operations: MeViewModel.WebDAVOperations(
                upload: { _, _, _ in WebDAVBackupUploadResult(finalURL: Self.fileA.url, statusCode: 201) },
                listBackups: { _ in [Self.fileA] },
                delete: { _, _ in },
                download: { _, _ in
                    let attempt = await attemptBox.next()
                    if attempt == 1 {
                        throw WebDAVBackupError.downloadFailed(503, "Service Unavailable")
                    }
                    return validRemoteData
                }
            )
        )
        defer { fixture.cleanup() }

        try await fixture.container.progressRepository.save(
            makeEntry(bookID: bookID, title: "本地旧标题", updatedAt: localDate, isInBookshelf: true)
        )

        await fixture.viewModel.previewWebDAVBackup(Self.fileA, configuration: Self.configA)
        XCTAssertNil(fixture.viewModel.webDAVRestoreSession)
        let retryItem = try XCTUnwrap(fixture.viewModel.webDAVRetryQueue.first)
        XCTAssertEqual(retryItem.kind, .preview)
        XCTAssertEqual(fixture.viewModel.webDAVSyncHistory.first?.operation, .preview)

        // Retrying `.preview` removes queue item and opens preview session without writing DB.
        let retrySucceeded = await fixture.viewModel.retryWebDAVOperation(
            retryItem,
            configuration: Self.configA,
            initialStrategy: .localWins
        )
        XCTAssertTrue(retrySucceeded)
        XCTAssertEqual(fixture.viewModel.webDAVRestoreSession?.strategy, .localWins)
        XCTAssertFalse(fixture.viewModel.webDAVRetryQueue.contains(where: { $0.id == retryItem.id }))
        let afterPreviewRetry = try await fixture.container.progressRepository.fetch(bookID: bookID)
        XCTAssertEqual(afterPreviewRetry?.bookTitle, "本地旧标题")

        // Retrying a legacy persisted `.restore` item must ALSO only run read-only preview.
        let legacyRestoreRetry = WebDAVRetryItem(kind: .restore, file: Self.fileA, message: "legacy failure")
        let legacyRetrySucceeded = await fixture.viewModel.retryWebDAVOperation(legacyRestoreRetry, configuration: Self.configA)
        XCTAssertTrue(legacyRetrySucceeded)
        XCTAssertNotNil(fixture.viewModel.webDAVRestoreSession)
        let afterLegacyRetry = try await fixture.container.progressRepository.fetch(bookID: bookID)
        XCTAssertEqual(afterLegacyRetry?.bookTitle, "本地旧标题")
    }

    @MainActor
    func testCancelDuringConfirmVerificationAbortsWriteEvenWhenSHAUnchanged() async throws {
        let localDate = Date(timeIntervalSince1970: 1_720_000_000)
        let remoteDate = Date(timeIntervalSince1970: 1_720_010_000)
        let bookID = "src::https://example.com/cancel-confirm"
        let payload = try encodeBackup(entries: [
            makeEntry(bookID: bookID, title: "不应写入的远端标题", updatedAt: remoteDate, isInBookshelf: true)
        ])

        let attemptBox = DownloadAttemptCounter()
        let gate = PreviewGate()
        let fixture = try await makeFixture(
            operations: MeViewModel.WebDAVOperations(
                upload: { _, _, _ in WebDAVBackupUploadResult(finalURL: Self.fileA.url, statusCode: 201) },
                listBackups: { _ in [Self.fileA] },
                delete: { _, _ in },
                download: { _, _ in
                    let attempt = await attemptBox.next()
                    if attempt == 2 {
                        await gate.waitForRelease()
                    }
                    return payload
                }
            )
        )
        defer { fixture.cleanup() }

        try await fixture.container.progressRepository.save(
            makeEntry(bookID: bookID, title: "本机原始标题", updatedAt: localDate, isInBookshelf: true)
        )

        await fixture.viewModel.previewWebDAVBackup(Self.fileA, configuration: Self.configA)
        XCTAssertNotNil(fixture.viewModel.webDAVRestoreSession)

        let confirmTask = Task { @MainActor in
            await fixture.viewModel.confirmWebDAVRestore(configuration: Self.configA, verifyRemoteUnchanged: true)
        }
        await gate.waitForEntered()
        // Cancel while second verification download is suspended.
        fixture.viewModel.cancelWebDAVRestorePreview()
        await gate.release()
        let committed = await confirmTask.value

        XCTAssertFalse(committed)
        let persisted = try await fixture.container.progressRepository.fetch(bookID: bookID)
        XCTAssertEqual(persisted?.bookTitle, "本机原始标题")
    }

    @MainActor
    func testStaleListResponseDoesNotOverwriteNewerAccountList() async throws {
        let gate = PreviewGate()
        let fixture = try await makeFixture(
            operations: MeViewModel.WebDAVOperations(
                upload: { _, _, _ in WebDAVBackupUploadResult(finalURL: Self.fileA.url, statusCode: 201) },
                listBackups: { config in
                    if config.username == "alice" {
                        await gate.waitForRelease()
                        return [Self.fileA]
                    }
                    return [Self.fileB]
                },
                delete: { _, _ in },
                download: { _, _ in Data() }
            )
        )
        defer { fixture.cleanup() }

        let taskA = Task { @MainActor in
            await fixture.viewModel.refreshWebDAVBackups(configuration: Self.configA)
        }
        await gate.waitForEntered()

        let okB = await fixture.viewModel.refreshWebDAVBackups(configuration: Self.configB)
        XCTAssertTrue(okB)
        XCTAssertEqual(fixture.viewModel.webDAVRemoteFiles, [Self.fileB])
        XCTAssertTrue(fixture.viewModel.isVerifiedScopeMatching(endpoint: Self.configB.endpoint, username: Self.configB.username))

        await gate.release()
        let okA = await taskA.value
        XCTAssertFalse(okA)
        XCTAssertEqual(fixture.viewModel.webDAVRemoteFiles, [Self.fileB])
        XCTAssertTrue(fixture.viewModel.isVerifiedScopeMatching(endpoint: Self.configB.endpoint, username: Self.configB.username))
    }

    @MainActor
    func testRemoteSHA256ChangeAbortsWriteAndRefreshesPreview() async throws {
        let localDate = Date(timeIntervalSince1970: 1_720_000_000)
        let remoteDateV1 = Date(timeIntervalSince1970: 1_720_010_000)
        let remoteDateV2 = Date(timeIntervalSince1970: 1_720_020_000)
        let bookID = "src::https://example.com/changing"
        let v1Data = try encodeBackup(entries: [
            makeEntry(bookID: bookID, title: "远端版本1", updatedAt: remoteDateV1, isInBookshelf: true)
        ])
        let v2Data = try encodeBackup(entries: [
            makeEntry(bookID: bookID, title: "远端版本2", updatedAt: remoteDateV2, isInBookshelf: true)
        ])

        let attemptBox = DownloadAttemptCounter()
        let fixture = try await makeFixture(
            operations: MeViewModel.WebDAVOperations(
                upload: { _, _, _ in WebDAVBackupUploadResult(finalURL: Self.fileA.url, statusCode: 201) },
                listBackups: { _ in [Self.fileA] },
                delete: { _, _ in },
                download: { _, _ in
                    let attempt = await attemptBox.next()
                    return attempt == 1 ? v1Data : v2Data
                }
            )
        )
        defer { fixture.cleanup() }

        try await fixture.container.progressRepository.save(
            makeEntry(bookID: bookID, title: "本地基线", updatedAt: localDate, isInBookshelf: true)
        )

        await fixture.viewModel.previewWebDAVBackup(Self.fileA, configuration: Self.configA)
        let key = WebDAVRestoreConflictDetail.recordKey(kind: .bookshelf, recordID: bookID)
        fixture.viewModel.setWebDAVRestoreDecision(recordKey: key, decision: .useRemote)

        let confirmed = await fixture.viewModel.confirmWebDAVRestore(configuration: Self.configA, verifyRemoteUnchanged: true)
        XCTAssertFalse(confirmed)
        let stillLocal = try await fixture.container.progressRepository.fetch(bookID: bookID)
        XCTAssertEqual(stillLocal?.bookTitle, "本地基线")
        XCTAssertTrue(fixture.viewModel.webDAVRestoreSession?.recordDecisions.isEmpty == true)
        XCTAssertEqual(fixture.viewModel.webDAVRestoreSession?.preview.conflictDetails.first?.title, "远端版本2")
    }

    @MainActor
    func testReadingHistoryKeepLocalDecisionUsesUnifiedRecordKey() async throws {
        let localDate = Date(timeIntervalSince1970: 1_720_000_000)
        let remoteDate = Date(timeIntervalSince1970: 1_720_010_000)
        let historyBookID = "src::https://example.com/hist-book"
        let categoryData = try encodeBackup(
            category: .readingHistory,
            entries: [
                makeEntry(bookID: historyBookID, title: "远端足迹新标题", updatedAt: remoteDate, isInBookshelf: false)
            ]
        )

        let fixture = try await makeFixture(
            operations: MeViewModel.WebDAVOperations(
                upload: { _, _, _ in WebDAVBackupUploadResult(finalURL: Self.fileA.url, statusCode: 201) },
                listBackups: { _ in [Self.fileA] },
                delete: { _, _ in },
                download: { _, _ in categoryData }
            )
        )
        defer { fixture.cleanup() }

        try await fixture.container.progressRepository.save(
            makeEntry(bookID: historyBookID, title: "本地足迹标题", updatedAt: localDate, isInBookshelf: false)
        )

        await fixture.viewModel.previewWebDAVBackup(Self.fileA, configuration: Self.configA)
        let detail = try XCTUnwrap(fixture.viewModel.webDAVRestoreSession?.preview.conflictDetails.first)
        XCTAssertEqual(detail.recordKind, .readingHistory)
        XCTAssertEqual(detail.id, WebDAVRestoreConflictDetail.recordKey(kind: .readingHistory, recordID: historyBookID))

        fixture.viewModel.setWebDAVRestoreDecision(recordKey: detail.id, decision: .keepLocal)
        let ok = await fixture.viewModel.confirmWebDAVRestore(configuration: Self.configA, verifyRemoteUnchanged: false)
        XCTAssertTrue(ok)

        let persisted = try await fixture.container.progressRepository.fetch(bookID: historyBookID)
        XCTAssertEqual(persisted?.bookTitle, "本地足迹标题")
    }

    @MainActor
    func testRetryDeleteRequiresExplicitConfirmation() async throws {
        let deleteBox = DownloadAttemptCounter()
        let fixture = try await makeFixture(
            operations: MeViewModel.WebDAVOperations(
                upload: { _, _, _ in WebDAVBackupUploadResult(finalURL: Self.fileA.url, statusCode: 201) },
                listBackups: { _ in [Self.fileA] },
                delete: { _, _ in _ = await deleteBox.next() },
                download: { _, _ in Data() }
            )
        )
        defer { fixture.cleanup() }

        let deleteRetry = WebDAVRetryItem(kind: .delete, file: Self.fileA, message: "previous delete error")
        let didDeleteWithoutConfirm = await fixture.viewModel.retryWebDAVOperation(deleteRetry, configuration: Self.configA)
        XCTAssertFalse(didDeleteWithoutConfirm)
        let callsBeforeConfirm = await deleteBox.current
        XCTAssertEqual(callsBeforeConfirm, 0)

        let didDeleteWithConfirm = await fixture.viewModel.confirmRetryWebDAVDelete(deleteRetry, configuration: Self.configA)
        XCTAssertTrue(didDeleteWithConfirm)
        let callsAfterConfirm = await deleteBox.current
        XCTAssertEqual(callsAfterConfirm, 1)
    }

    @MainActor
    func testStaleSlowPreviewResponseIsDiscardedWhenNewerPreviewFinishes() async throws {
        let now = Date(timeIntervalSince1970: 1_720_000_000)
        let dataA = try encodeBackup(entries: [
            makeEntry(bookID: "src::slow-a", title: "Slow A", updatedAt: now, isInBookshelf: true)
        ])
        let dataB = try encodeBackup(entries: [
            makeEntry(bookID: "src::fast-b", title: "Fast B", updatedAt: now, isInBookshelf: true)
        ])

        let gate = PreviewGate()
        let fixture = try await makeFixture(
            operations: MeViewModel.WebDAVOperations(
                upload: { _, _, _ in WebDAVBackupUploadResult(finalURL: Self.fileA.url, statusCode: 201) },
                listBackups: { _ in [Self.fileA, Self.fileB] },
                delete: { _, _ in },
                download: { file, _ in
                    if file.id == Self.fileA.id {
                        await gate.waitForRelease()
                        return dataA
                    }
                    return dataB
                }
            )
        )
        defer { fixture.cleanup() }

        let taskA = Task { @MainActor in
            await fixture.viewModel.previewWebDAVBackup(Self.fileA, configuration: Self.configA)
        }
        await gate.waitForEntered()

        await fixture.viewModel.previewWebDAVBackup(Self.fileB, configuration: Self.configA)
        XCTAssertEqual(fixture.viewModel.webDAVRestoreSession?.file.id, Self.fileB.id)

        await gate.release()
        await taskA.value
        XCTAssertEqual(fixture.viewModel.webDAVRestoreSession?.file.id, Self.fileB.id)
    }

    @MainActor
    func testConflictDetailsAbove80FollowGlobalStrategy() async throws {
        let localDate = Date(timeIntervalSince1970: 1_720_000_000)
        let remoteDate = Date(timeIntervalSince1970: 1_720_010_000)
        let entries = (0..<85).map { idx in
            makeEntry(bookID: "src::book-\(idx)", title: "远端-\(idx)", updatedAt: remoteDate, isInBookshelf: true)
        }
        let remoteData = try encodeBackup(entries: entries)

        let fixture = try await makeFixture(
            operations: MeViewModel.WebDAVOperations(
                upload: { _, _, _ in WebDAVBackupUploadResult(finalURL: Self.fileA.url, statusCode: 201) },
                listBackups: { _ in [Self.fileA] },
                delete: { _, _ in },
                download: { _, _ in remoteData }
            )
        )
        defer { fixture.cleanup() }

        for idx in 0..<85 {
            try await fixture.container.progressRepository.save(
                makeEntry(bookID: "src::book-\(idx)", title: "本地-\(idx)", updatedAt: localDate, isInBookshelf: true)
            )
        }

        await fixture.viewModel.previewWebDAVBackup(Self.fileA, configuration: Self.configA, initialStrategy: .localWins)
        XCTAssertEqual(fixture.viewModel.webDAVRestoreSession?.preview.conflictDetails.count, 85)

        let ok = await fixture.viewModel.confirmWebDAVRestore(configuration: Self.configA, verifyRemoteUnchanged: false)
        XCTAssertTrue(ok)
        let book84 = try await fixture.container.progressRepository.fetch(bookID: "src::book-84")
        XCTAssertEqual(book84?.bookTitle, "本地-84")
    }

    @MainActor
    func testServerDraftClearsOldPasswordOnScopeChangeAndAnonymousSwitch() {
        let backend = InMemoryWebDAVSecretBackend()
        let vault = WebDAVCredentialVault(backend: backend)
        vault.save(password: "secret-A", for: Self.configA.endpoint, username: Self.configA.username)

        var draft = WebDAVServerDraftState(endpoint: Self.configA.endpoint, username: Self.configA.username, vault: vault)
        XCTAssertEqual(draft.configuration().password, "secret-A")

        // Switching to server B must immediately clear A's password.
        draft.updateEndpoint(Self.configB.endpoint, vault: vault)
        XCTAssertEqual(draft.password, "")
        XCTAssertEqual(draft.configuration().password, "")

        // Switching to subdirectory on A must also clear password.
        draft = WebDAVServerDraftState(endpoint: Self.configA.endpoint, username: Self.configA.username, vault: vault)
        draft.updateEndpoint("https://webdav-a.example.com/other-dir/", vault: vault)
        XCTAssertEqual(draft.configuration().password, "")

        // Switching to another username or anonymous must clear password.
        draft = WebDAVServerDraftState(endpoint: Self.configA.endpoint, username: Self.configA.username, vault: vault)
        draft.updateUsername("bob", vault: vault)
        XCTAssertEqual(draft.configuration().password, "")

        draft = WebDAVServerDraftState(endpoint: Self.configA.endpoint, username: Self.configA.username, vault: vault)
        draft.updateUsername("", vault: vault)
        XCTAssertEqual(draft.configuration().password, "")

        // Default draft initialization MUST NOT fall back to legacy unscoped passwords.
        let legacyBackend = InMemoryWebDAVSecretBackend()
        let legacyVault = WebDAVCredentialVault(backend: legacyBackend)
        let canonicalDir = WebDAVBackupClient.canonicalDirectoryURLString(from: Self.configA.endpoint) ?? Self.configA.endpoint
        for legacyKey in WebDAVCredentialVault.legacyAccountKeys(for: Self.configA.endpoint, canonicalDirectoryURL: canonicalDir) {
            legacyBackend.write("legacy-secret", accountKey: legacyKey)
        }
        let defaultDraft = WebDAVServerDraftState(
            endpoint: Self.configA.endpoint,
            username: "other-account",
            vault: legacyVault
        )
        XCTAssertEqual(defaultDraft.password, "")
        XCTAssertEqual(defaultDraft.configuration().password, "")
    }

    @MainActor
    func testDraftVerificationDoesNotPolluteLiveStateUntilPublished() async throws {
        let fixture = try await makeFixture(
            operations: MeViewModel.WebDAVOperations(
                upload: { _, _, _ in WebDAVBackupUploadResult(finalURL: Self.fileA.url, statusCode: 201) },
                listBackups: { config in
                    if config.username == "alice" { return [Self.fileA] }
                    if config.username == "bob" { return [Self.fileB] }
                    throw WebDAVBackupError.listFailed(401, "Unauthorized")
                },
                delete: { _, _ in },
                download: { _, _ in Data() }
            )
        )
        defer { fixture.cleanup() }

        let okA = await fixture.viewModel.refreshWebDAVBackups(configuration: Self.configA)
        XCTAssertTrue(okA)
        let historyCountAfterA = fixture.viewModel.webDAVSyncHistory.count

        // Failing draft must leave live connection, files, history, and retry queue untouched.
        let badDraft = WebDAVBackupConfiguration(endpoint: "https://bad.example.com/dav/", username: "evil", password: "wrong")
        let failOutcome = await fixture.viewModel.verifyWebDAVDraft(configuration: badDraft)
        if case .success = failOutcome {
            XCTFail("Expected bad draft verification to fail")
        }
        XCTAssertEqual(fixture.viewModel.webDAVRemoteFiles, [Self.fileA])
        XCTAssertTrue(fixture.viewModel.isVerifiedScopeMatching(endpoint: Self.configA.endpoint, username: Self.configA.username))
        XCTAssertEqual(fixture.viewModel.webDAVSyncHistory.count, historyCountAfterA)
        XCTAssertTrue(fixture.viewModel.webDAVRetryQueue.isEmpty)

        // Successful un-committed draft B must not overwrite live A until published.
        let okOutcome = await fixture.viewModel.verifyWebDAVDraft(configuration: Self.configB)
        guard case .success(let verifiedB) = okOutcome else {
            return XCTFail("Expected draft B verification to succeed")
        }
        XCTAssertEqual(fixture.viewModel.webDAVRemoteFiles, [Self.fileA])
        fixture.viewModel.publishVerifiedWebDAVConnection(verifiedB)
        XCTAssertEqual(fixture.viewModel.webDAVRemoteFiles, [Self.fileB])
        XCTAssertTrue(fixture.viewModel.isVerifiedScopeMatching(endpoint: Self.configB.endpoint, username: Self.configB.username))
    }

    @MainActor
    func testApplyBackupSettingsForcesAutoSyncOffWhenWebDAVTargetChanges() throws {
        let suiteName = "MeViewModelWebDAVGuard.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(Self.configA.endpoint, forKey: "webdav.endpoint")
        defaults.set(Self.configA.username, forKey: "webdav.username")
        defaults.set(true, forKey: "webdav.autoSync")
        defaults.set(1_720_000_000.0, forKey: "webdav.lastAutoSyncAt")

        _ = try MeViewModel.applyBackupSettings(
            [
                BackupSettingRecord(key: "webdav.endpoint", kind: .string, value: Self.configB.endpoint),
                BackupSettingRecord(key: "webdav.username", kind: .string, value: Self.configB.username),
                BackupSettingRecord(key: "webdav.autoSync", kind: .bool, value: "true"),
                BackupSettingRecord(key: "webdav.lastAutoSyncAt", kind: .double, value: "1720099999")
            ],
            userDefaults: defaults
        )
        XCTAssertEqual(defaults.string(forKey: "webdav.endpoint"), Self.configB.endpoint)
        XCTAssertEqual(defaults.string(forKey: "webdav.username"), Self.configB.username)
        XCTAssertFalse(defaults.bool(forKey: "webdav.autoSync"))
        XCTAssertNil(defaults.object(forKey: "webdav.lastAutoSyncAt"))
    }

    @MainActor
    func testTargetChangeClearsLastAutoSyncAndNotifiesEvenWhenAutoSyncInitiallyOff() {
        let suite = "webdav.guard.off.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(Self.configA.endpoint, forKey: "webdav.endpoint")
        defaults.set(Self.configA.username, forKey: "webdav.username")
        defaults.set(false, forKey: "webdav.autoSync")
        defaults.set(1_720_000_000.0, forKey: "webdav.lastAutoSyncAt")

        var notifiedScope: String?
        let observer = NotificationCenter.default.addObserver(
            forName: .webDAVConnectionTargetDidChange,
            object: nil,
            queue: nil
        ) { note in
            if (note.userInfo?["defaults"] as? UserDefaults) === defaults {
                notifiedScope = note.userInfo?["scopeKey"] as? String
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let result = WebDAVConnectionChangeGuard.applyConnectionChange(
            endpoint: Self.configB.endpoint,
            username: Self.configB.username,
            incomingAutoSync: true,
            in: defaults
        )
        XCTAssertTrue(result.targetChanged)
        XCTAssertFalse(result.didPauseAutoSync)
        XCTAssertFalse(defaults.bool(forKey: "webdav.autoSync"))
        XCTAssertNil(defaults.object(forKey: "webdav.lastAutoSyncAt"))
        XCTAssertEqual(notifiedScope, WebDAVConnectionChangeGuard.normalizedScopeKey(endpoint: Self.configB.endpoint, username: Self.configB.username))

        // 仅修改同步间隔不触发目标变更通知
        notifiedScope = nil
        let intervalOnly = WebDAVConnectionChangeGuard.applyConnectionChange(
            intervalHours: 24,
            in: defaults
        )
        XCTAssertFalse(intervalOnly.targetChanged)
        XCTAssertTrue(intervalOnly.didChangeSchedule)
        XCTAssertNil(notifiedScope)
    }

    // MARK: - Helpers

    private func makeEntry(
        bookID: String,
        title: String,
        updatedAt: Date,
        isInBookshelf: Bool
    ) -> ReadingProgressEntry {
        ReadingProgressEntry(
            bookID: bookID,
            bookTitle: title,
            author: "Author",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://example.com/\(bookID)/c1",
            chapterTitle: "Chapter 1",
            offset: 0,
            createdAt: updatedAt,
            updatedAt: updatedAt,
            isInBookshelf: isInBookshelf
        )
    }

    private func encodeBackup(
        category: BackupContentCategory? = nil,
        entries: [ReadingProgressEntry]
    ) throws -> Data {
        let package = BackupPackage(
            version: BackupConstants.version,
            exportedAt: Date(timeIntervalSince1970: 1_720_000_000),
            category: category,
            sources: [],
            readingProgress: entries,
            searchHistory: [],
            settings: [],
            includesSearchHistory: false
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(package)
    }

    @MainActor
    private struct Fixture {
        let container: DependencyContainer
        let viewModel: MeViewModel
        let cleanup: () -> Void
    }

    @MainActor
    private func makeFixture(
        operations: MeViewModel.WebDAVOperations
    ) async throws -> Fixture {
        let token = UUID().uuidString
        let suiteName = "WebDAVRestoreSafetyTests.\(token)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)

        let dbFilename = "webdav-safety-\(token).sqlite"
        let appSupportDir = try XCTUnwrap(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ).appendingPathComponent("mtsk", isDirectory: true)

        let container = DependencyContainer(databaseFilename: dbFilename)
        let viewModel = MeViewModel(
            sourceRepository: container.sourceRepository,
            cacheRepository: container.cacheRepository,
            progressRepository: container.progressRepository,
            coverStore: container.coverStore,
            fetchSearchHistoryUseCase: FetchSearchHistoryUseCase(defaults: defaults),
            saveSearchHistoryUseCase: SaveSearchHistoryUseCase(defaults: defaults),
            fetchBookDetailUseCase: container.fetchBookDetailUseCase,
            fetchChapterListUseCase: container.fetchChapterListUseCase,
            fetchChapterContentUseCase: container.fetchChapterContentUseCase,
            userDefaults: defaults,
            webDAVOperations: operations
        )

        let cleanup = {
            defaults.removePersistentDomain(forName: suiteName)
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(
                    at: appSupportDir.appendingPathComponent(dbFilename + suffix)
                )
            }
        }

        return Fixture(container: container, viewModel: viewModel, cleanup: cleanup)
    }
}

private final class InMemoryWebDAVSecretBackend: WebDAVSecretBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func read(accountKey: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[accountKey]
    }

    @discardableResult
    func write(_ password: String, accountKey: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if password.isEmpty {
            storage.removeValue(forKey: accountKey)
        } else {
            storage[accountKey] = password
        }
        return true
    }

    func delete(accountKey: String) {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: accountKey)
    }
}

private actor DownloadAttemptCounter {
    private(set) var current = 0

    func next() -> Int {
        current += 1
        return current
    }
}

private actor PreviewGate {
    private var entered = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func waitForEntered() async {
        if entered { return }
        await withCheckedContinuation { enteredWaiters.append($0) }
    }

    func waitForRelease() async {
        entered = true
        let waiters = enteredWaiters
        enteredWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
        if released { return }
        await withCheckedContinuation { releaseWaiters.append($0) }
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
}
