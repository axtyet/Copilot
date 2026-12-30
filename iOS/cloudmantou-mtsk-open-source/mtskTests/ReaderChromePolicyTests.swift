//
//  ReaderChromePolicyTests.swift
//  mtskTests
//
//  统一阅读器 chrome 策略：漫画与正文共用工具栏展开态右滑退出及四向手势白名单过滤。
//

import XCTest
@testable import mtsk

final class ReaderChromePolicyTests: XCTestCase {
    func testComicSharesVisibleChromeRightSwipeExitAndFiltersUnsupportedActions() {
        // 工具栏展开态下，漫画与正文一致：忽略四向自定义动作，仅保留右滑退出。
        let customComic = ReaderSwipeGestureConfiguration(
            up: .toggleMenu,
            down: .toggleBookmark,
            left: .openCatalog,
            right: .openSourceSwitch
        )
        let visibleChrome = customComic.resolvedForVisibleChrome(
            supportedActions: ReaderSwipeGestureConfiguration.comicOnlineSupportedActions
        )
        XCTAssertEqual(visibleChrome.right, .exitReader)
        XCTAssertEqual(visibleChrome.up, .none)
        XCTAssertEqual(visibleChrome.down, .none)
        XCTAssertEqual(visibleChrome.left, .none)

        // 工具栏收起态下：在线漫画排除书签/朗读/日夜，本地漫画额外排除换源。
        let onlineFiltered = customComic.filtering(
            supportedActions: ReaderSwipeGestureConfiguration.comicOnlineSupportedActions
        )
        XCTAssertEqual(onlineFiltered.up, .toggleMenu)
        XCTAssertEqual(onlineFiltered.down, .none)
        XCTAssertEqual(onlineFiltered.left, .openCatalog)
        XCTAssertEqual(onlineFiltered.right, .openSourceSwitch)

        let localFiltered = customComic.filtering(
            supportedActions: ReaderSwipeGestureConfiguration.comicLocalSupportedActions
        )
        XCTAssertEqual(localFiltered.up, .toggleMenu)
        XCTAssertEqual(localFiltered.down, .none)
        XCTAssertEqual(localFiltered.left, .openCatalog)
        XCTAssertEqual(localFiltered.right, .none)
    }
}
