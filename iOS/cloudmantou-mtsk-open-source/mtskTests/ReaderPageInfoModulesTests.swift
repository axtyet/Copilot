import UIKit
import XCTest
@testable import mtsk

final class ReaderPageInfoModulesTests: XCTestCase {
    // MARK: - 旧开关迁移

    func testLegacyBarsMigrationMatchesOldDefaults() {
        let bars = ReaderPageInfoBars(
            legacyShowingChapterTitle: true,
            showTime: true,
            showBatteryView: true,
            showBatteryLabel: false,
            showChapterProgress: true,
            showBookProgress: true
        )
        // 默认排版：页眉左侧启用书名与章节标题（首页显示书名，其余页显示章节标题）
        XCTAssertEqual(bars.headerLeading, [.bookTitle, .chapterTitle])
        XCTAssertEqual(bars.headerTrailing, [])
        XCTAssertEqual(bars.footerLeading, [.time, .batteryIcon])
        XCTAssertEqual(bars.footerTrailing, [.chapterPage, .bookProgress])

        let flags = bars.legacyFlags
        XCTAssertTrue(flags.showChapterTitle)
        XCTAssertTrue(flags.showTime)
        XCTAssertTrue(flags.showBattery)
        XCTAssertFalse(flags.showBatteryLevel)
        XCTAssertTrue(flags.showChapterProgress)
        XCTAssertTrue(flags.showBookProgress)
    }

    func testVisibilityLegacyInitDerivesBars() {
        let visibility = ReaderPageInfoVisibility(
            showChapterTitle: false,
            showChapterProgress: true,
            showBookProgress: false,
            showTime: false,
            showBattery: false,
            showBatteryLevel: true
        )
        XCTAssertEqual(visibility.pageInfoBars.headerLeading, [])
        XCTAssertEqual(visibility.pageInfoBars.footerLeading, [.batteryLevel])
        XCTAssertEqual(visibility.pageInfoBars.footerTrailing, [.chapterPage])
        XCTAssertTrue(visibility.showsFooter)
        XCTAssertFalse(visibility.showsHeader)
    }

    // MARK: - 同侧去重 / 跨侧保留

    func testNormalizedDedupesPerSideButAllowsAcrossSides() {
        let bars = ReaderPageInfoBars(
            headerLeading: [.chapterTitle, .chapterTitle, .bookTitle, .chapterTitle],
            headerTrailing: [.time],
            footerLeading: [.chapterPage, .time],
            footerTrailing: [.chapterPage, .bookProgress, .chapterPage]
        ).normalized()
        XCTAssertEqual(bars.headerLeading, [.chapterTitle, .bookTitle])
        XCTAssertEqual(bars.headerTrailing, [.time])
        XCTAssertEqual(bars.footerLeading, [.chapterPage, .time])
        XCTAssertEqual(bars.footerTrailing, [.chapterPage, .bookProgress])
    }

    // MARK: - 首页书名规则

    func testResolverShowsBookTitleOnlyOnFirstPageAndHidesChapterTitleThere() {
        let leading: [ReaderPageInfoModuleKind] = [.chapterTitle, .bookTitle]
        let first = ReaderPageInfoModuleResolver.visibleKinds(
            leading: leading, trailing: [], isChapterFirstPage: true,
            hasBatteryLevel: true, hasBookPage: true
        )
        XCTAssertEqual(first.leading, [.bookTitle])
        XCTAssertEqual(first.trailing, [])

        let other = ReaderPageInfoModuleResolver.visibleKinds(
            leading: leading, trailing: [], isChapterFirstPage: false,
            hasBatteryLevel: true, hasBookPage: true
        )
        XCTAssertEqual(other.leading, [.chapterTitle])
    }

    func testResolverDoesNotHideChapterTitleOnFirstPageWithoutBookTitleInSameBar() {
        let first = ReaderPageInfoModuleResolver.visibleKinds(
            leading: [.chapterTitle], trailing: [], isChapterFirstPage: true,
            hasBatteryLevel: true, hasBookPage: true
        )
        XCTAssertEqual(first.leading, [.chapterTitle])
    }

    func testResolverHidesUnavailableBatteryAndBookPage() {
        let visible = ReaderPageInfoModuleResolver.visibleKinds(
            leading: [.time, .batteryIcon, .batteryLevel],
            trailing: [.bookPage, .bookProgress],
            isChapterFirstPage: true,
            hasBatteryLevel: false,
            hasBookPage: false
        )
        XCTAssertEqual(visible.leading, [.time])
        XCTAssertEqual(visible.trailing, [.bookProgress])
    }

    // MARK: - 文案

    func testChapterProgressAndBookPageTexts() {
        XCTAssertEqual(ReaderPageInfoText.chapterProgress(pageIndex: 1, totalPages: 8), "25.0%")
        XCTAssertEqual(ReaderPageInfoText.bookPage(ordinal: 37, totalPages: 420), "37/420")
        XCTAssertEqual(ReaderPageInfoText.bookPage(ordinal: 37, totalPages: nil), "第 37 页")
        XCTAssertNil(ReaderPageInfoText.bookPage(ordinal: nil, totalPages: nil))
    }

    // MARK: - 栏布局求解器

    func testBarSolverPlacesWidthsWithinAvailableWidthAndHidesOverflow() {
        let leading: [ReaderPageBarResolvedModule] = [
            .init(kind: .time, text: "21:30", hasSeparatorBefore: false),
            .init(kind: .batteryIcon, text: nil, hasSeparatorBefore: false),
            .init(kind: .batteryLevel, text: "86%", hasSeparatorBefore: false),
            .init(kind: .chapterPage, text: "1/6", hasSeparatorBefore: false),
            .init(kind: .bookProgress, text: "36.8%", hasSeparatorBefore: true)
        ]
        let trailing: [ReaderPageBarResolvedModule] = [
            .init(kind: .bookTitle, text: "红笺旧事", hasSeparatorBefore: false)
        ]
        let narrow = ReaderPageBarLayoutSolver.layout(
            leading: leading, trailing: trailing,
            availableWidth: 140, styleFontSize: 11, styleFontWeight: 0
        )
        XCTAssertFalse(narrow.hidden.isEmpty)
        for placed in narrow.leading + narrow.trailing {
            XCTAssertGreaterThanOrEqual(placed.frame.minX, -0.5)
            XCTAssertLessThanOrEqual(placed.frame.maxX, 140.5)
        }
        XCTAssertEqual(narrow.font.pointSize, 11 * 0.85, accuracy: 0.2)

        let wide = ReaderPageBarLayoutSolver.layout(
            leading: leading, trailing: trailing,
            availableWidth: 600, styleFontSize: 11, styleFontWeight: 0
        )
        XCTAssertTrue(wide.hidden.isEmpty)
        XCTAssertEqual(wide.font.pointSize, 11, accuracy: 0.01)
        // 右侧模块贴右对齐
        if let last = wide.trailing.last {
            XCTAssertEqual(last.frame.maxX, 600, accuracy: 1.0)
        }
    }

    // MARK: - 快照 Codable 与迁移

    func testSnapshotRoundTripKeepsPageInfoBars() throws {
        var snapshot = ReaderLayoutSnapshot()
        snapshot.pageInfoBars = ReaderPageInfoBars(
            headerLeading: [.chapterTitle, .bookTitle],
            headerTrailing: [.time],
            footerLeading: [.chapterPage, .batteryIcon],
            footerTrailing: [.bookProgress]
        )
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(ReaderLayoutSnapshot.self, from: data)
        XCTAssertEqual(decoded.pageInfoBars, snapshot.pageInfoBars.normalized())
        // 兼容布尔值由槽位推导：头部含章节标题、页脚含电池图标/章节页码/全书进度
        XCTAssertTrue(decoded.showChapterTitle)
        XCTAssertTrue(decoded.showBatteryView)
        XCTAssertTrue(decoded.showChapterProgress)
        XCTAssertTrue(decoded.showBookProgress)
        XCTAssertFalse(decoded.showTime)
    }

    func testLegacySnapshotWithoutBarsMigratesFromOldBooleans() throws {
        var snapshot = ReaderLayoutSnapshot()
        snapshot.showChapterTitle = true
        snapshot.showTime = true
        snapshot.showBatteryLabel = true
        snapshot.showChapterProgress = true
        snapshot.showBookProgress = false
        let data = try JSONEncoder().encode(snapshot)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "pageInfoBars")
        let legacyData = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(ReaderLayoutSnapshot.self, from: legacyData)
        XCTAssertEqual(decoded.pageInfoBars.headerLeading, [.bookTitle, .chapterTitle])
        XCTAssertEqual(decoded.pageInfoBars.footerLeading, [.time, .batteryLevel])
        XCTAssertEqual(decoded.pageInfoBars.footerTrailing, [.chapterPage])
    }

    func testDefaultBarsEnableBookTitleAndBookProgress() {
        XCTAssertEqual(
            ReaderPageInfoBars(),
            ReaderPageInfoBars(
                headerLeading: [.bookTitle, .chapterTitle],
                headerTrailing: [],
                footerLeading: [],
                footerTrailing: [.chapterPage, .bookProgress]
            )
        )
        // 首页：同栏有书名 → 只显示书名；其他页：显示章节标题
        let first = ReaderPageInfoModuleResolver.visibleKinds(
            leading: ReaderPageInfoBars().headerLeading, trailing: [], isChapterFirstPage: true,
            hasBatteryLevel: true, hasBookPage: false
        )
        XCTAssertEqual(first.leading, [.bookTitle])
        let other = ReaderPageInfoModuleResolver.visibleKinds(
            leading: ReaderPageInfoBars().headerLeading, trailing: [], isChapterFirstPage: false,
            hasBatteryLevel: true, hasBookPage: false
        )
        XCTAssertEqual(other.leading, [.chapterTitle])
    }
}
