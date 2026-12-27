//
//  ActualReadingConfirmationTests.swift
//  mtskTests
//
//  验证 R09「实际阅读」确认门禁（纯 Foundation）：
//  - 未确认前拒绝记录进度保存；确认后仅允许 `.actualReading`；
//  - `progressSaveUpdateSource` 与 `invalidateCapturingProgressSaveSource` 原子捕获退出来源；
//  - 会话失效后拒绝后续确认与进度保存；reset 清空状态；
//  - 与 LastActualReadingStore 联动时遵守时间戳单调不回退与来源过滤。
//

import Foundation
import XCTest
@testable import mtsk

final class ActualReadingConfirmationTests: XCTestCase {
    @MainActor
    func testReopenedStoreRejectsLateProgressFromPreviousBook() throws {
        let suite = "mtsk.tests.resume.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = LastActualReadingStore(defaults: defaults)
        let oldTime = Date(timeIntervalSince1970: 1_000)
        var previous = ActualReadingSessionGate()
        previous.confirmActualReading(eventTime: oldTime)
        let exitSource = previous.invalidateCapturingProgressSaveSource()
        XCTAssertTrue(first.record(bookID: "new", sourceID: "online", mediaKind: "text",
                                   isLocal: false, lastReadAt: oldTime.addingTimeInterval(5), source: .actualReading))

        let reopened = LastActualReadingStore(defaults: defaults)
        XCTAssertFalse(reopened.record(bookID: "old", sourceID: "local", mediaKind: "text",
                                       isLocal: true, lastReadAt: oldTime, source: exitSource))
        XCTAssertEqual(reopened.latest?.bookID, "new")
    }

    func testGateRejectsProgressSaveBeforeConfirmationAndForNonActualSources() {
        var gate = ActualReadingSessionGate()
        XCTAssertTrue(gate.isActive)
        XCTAssertFalse(gate.hasConfirmedActualReading)
        XCTAssertFalse(gate.canRecordProgressSave(source: .actualReading))
        XCTAssertFalse(gate.canRecordProgressSave(source: .inactiveSessionFlush))
        XCTAssertEqual(gate.progressSaveUpdateSource, .inactiveSessionFlush)

        let t1 = Date(timeIntervalSince1970: 100)
        XCTAssertEqual(gate.confirmActualReading(eventTime: t1), t1)
        XCTAssertTrue(gate.hasConfirmedActualReading)
        XCTAssertTrue(gate.canRecordProgressSave(source: .actualReading))
        XCTAssertEqual(gate.progressSaveUpdateSource, .actualReading)

        let blockedSources: [LastActualReadingUpdateSource] = [
            .addToBookshelf,
            .builtinSampleInstall,
            .refreshBookMetadata,
            .backupImportOrRestore,
            .backgroundChapterUpdate,
            .editBookInfo,
            .inactiveSessionFlush
        ]
        for source in blockedSources {
            XCTAssertFalse(gate.canRecordProgressSave(source: source), "Source \(source) must not record actual reading")
        }
    }

    func testInvalidateCapturingProgressSaveSourcePreservesPriorConfirmationOnce() {
        var unconfirmed = ActualReadingSessionGate()
        XCTAssertEqual(unconfirmed.invalidateCapturingProgressSaveSource(), .inactiveSessionFlush)
        XCTAssertFalse(unconfirmed.isActive)

        var confirmed = ActualReadingSessionGate()
        let t1 = Date(timeIntervalSince1970: 300)
        XCTAssertEqual(confirmed.confirmActualReading(eventTime: t1), t1)

        XCTAssertEqual(confirmed.invalidateCapturingProgressSaveSource(), .actualReading)
        XCTAssertFalse(confirmed.isActive)
        XCTAssertEqual(confirmed.progressSaveUpdateSource, .inactiveSessionFlush)
        XCTAssertEqual(confirmed.invalidateCapturingProgressSaveSource(), .inactiveSessionFlush)
        XCTAssertNil(confirmed.confirmActualReading(eventTime: t1.addingTimeInterval(10)))
    }

    func testResetClearsConfirmationAndAppliesActiveState() {
        var gate = ActualReadingSessionGate()
        let t1 = Date(timeIntervalSince1970: 400)
        _ = gate.confirmActualReading(eventTime: t1)
        gate.invalidate()

        gate.reset(active: true)
        XCTAssertTrue(gate.isActive)
        XCTAssertFalse(gate.hasConfirmedActualReading)
        XCTAssertEqual(gate.progressSaveUpdateSource, .inactiveSessionFlush)

        gate.reset(active: false)
        XCTAssertFalse(gate.isActive)
        XCTAssertNil(gate.confirmActualReading(eventTime: t1.addingTimeInterval(5)))
    }

    @MainActor
    func testStoreIntegrationRespectsGateOrderAndUpdateSource() {
        let suiteName = "mtsk.tests.actualReadingConfirmation.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = LastActualReadingStore(defaults: defaults)
        var gate = ActualReadingSessionGate()

        XCTAssertFalse(gate.canRecordProgressSave(source: .actualReading))
        XCTAssertNil(store.latest)

        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 1_020)
        let tOlder = Date(timeIntervalSince1970: 1_010)

        if let confirmed = gate.confirmActualReading(eventTime: t1) {
            XCTAssertTrue(store.record(
                bookID: "book-a",
                sourceID: "src-a",
                mediaKind: "text",
                isLocal: false,
                lastReadAt: confirmed,
                source: .actualReading
            ))
        }
        XCTAssertEqual(store.latest?.bookID, "book-a")
        XCTAssertEqual(store.latest?.lastReadAt, t1)

        XCTAssertFalse(store.record(
            bookID: "book-b",
            sourceID: "src-b",
            mediaKind: "comic",
            isLocal: false,
            lastReadAt: t2,
            source: .inactiveSessionFlush
        ))
        XCTAssertEqual(store.latest?.bookID, "book-a")

        XCTAssertTrue(store.record(
            bookID: "book-b",
            sourceID: "src-b",
            mediaKind: "comic",
            isLocal: false,
            lastReadAt: t2,
            source: .actualReading
        ))
        XCTAssertFalse(store.record(
            bookID: "book-a",
            sourceID: "src-a",
            mediaKind: "text",
            isLocal: false,
            lastReadAt: tOlder,
            source: .actualReading
        ))
        XCTAssertEqual(store.latest?.bookID, "book-b")
        XCTAssertEqual(store.latest?.lastReadAt, t2)
    }

    @MainActor
    func testRecordSkipIfSameBookAvoidsRedundantUserDefaultsWrite() throws {
        let suiteName = "mtsk.tests.actualReadingSkipSameBook.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = LastActualReadingStore(defaults: defaults)
        var didChangeCount = 0
        let observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: nil
        ) { _ in
            didChangeCount += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let t1 = Date(timeIntervalSince1970: 2_000)
        let t2 = Date(timeIntervalSince1970: 2_010)
        let t3 = Date(timeIntervalSince1970: 2_020)
        let t4 = Date(timeIntervalSince1970: 2_030)

        // 1. First record with skipIfSameBook writes and returns true.
        XCTAssertTrue(store.record(
            bookID: "book-a",
            sourceID: "src-a",
            mediaKind: "text",
            isLocal: false,
            lastReadAt: t1,
            source: .actualReading,
            skipIfSameBook: true
        ))
        XCTAssertEqual(store.latest?.lastReadAt, t1)
        let writesAfterFirst = didChangeCount
        XCTAssertGreaterThan(writesAfterFirst, 0)

        // 2. Repeated record for same book/source/kind/isLocal with skipIfSameBook returns false without posting didChange.
        XCTAssertFalse(store.record(
            bookID: "book-a",
            sourceID: "src-a",
            mediaKind: "text",
            isLocal: false,
            lastReadAt: t2,
            source: .actualReading,
            skipIfSameBook: true
        ))
        XCTAssertEqual(store.latest?.lastReadAt, t1)
        XCTAssertEqual(didChangeCount, writesAfterFirst)

        // 3. Settled write (skipIfSameBook: false) updates lastReadAt and returns true.
        XCTAssertTrue(store.record(
            bookID: "book-a",
            sourceID: "src-a",
            mediaKind: "text",
            isLocal: false,
            lastReadAt: t3,
            source: .actualReading,
            skipIfSameBook: false
        ))
        XCTAssertEqual(store.latest?.lastReadAt, t3)
        XCTAssertGreaterThan(didChangeCount, writesAfterFirst)

        // 4. Different bookID or sourceID with skipIfSameBook writes immediately.
        XCTAssertTrue(store.record(
            bookID: "book-a",
            sourceID: "src-b",
            mediaKind: "text",
            isLocal: false,
            lastReadAt: t4,
            source: .actualReading,
            skipIfSameBook: true
        ))
        XCTAssertEqual(store.latest?.sourceID, "src-b")
        XCTAssertEqual(store.latest?.lastReadAt, t4)
    }
}
