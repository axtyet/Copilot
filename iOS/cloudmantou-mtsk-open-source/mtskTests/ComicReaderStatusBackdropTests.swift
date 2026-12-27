//
//  ComicReaderStatusBackdropTests.swift
//  mtskTests
//
//  底栏状态行明暗映射：引擎上报的「背后偏暗」必须落到亮字，反之落到暗字。
//

import Foundation
import XCTest
@testable import mtsk

/// `ComicReaderViewModel.reportStatusBackdrop(isDark:)` 的标志映射：
/// 背后偏暗用亮字、偏亮用暗字；同一取值连续上报不改变结果。
@MainActor
final class ComicReaderStatusBackdropTests: XCTestCase {
    func testLightBackdropSelectsDarkStatusText() {
        let context = makeContext()
        defer { context.cleanup() }
        context.viewModel.reportStatusBackdrop(isDark: false)
        XCTAssertFalse(context.viewModel.statusTextIsLight, "浅色纸页应使用暗字")
    }

    func testDarkBackdropSelectsLightStatusText() {
        let context = makeContext()
        defer { context.cleanup() }
        // 先落到暗字，再上报深色：只有映射正确才会翻回亮字。
        context.viewModel.reportStatusBackdrop(isDark: false)
        context.viewModel.reportStatusBackdrop(isDark: true)
        XCTAssertTrue(context.viewModel.statusTextIsLight, "深色纸页应使用亮字")
    }

    func testRepeatedBackdropKeepsSelection() {
        let context = makeContext()
        defer { context.cleanup() }
        context.viewModel.reportStatusBackdrop(isDark: true)
        context.viewModel.reportStatusBackdrop(isDark: true)
        XCTAssertTrue(context.viewModel.statusTextIsLight)
        context.viewModel.reportStatusBackdrop(isDark: false)
        context.viewModel.reportStatusBackdrop(isDark: false)
        XCTAssertFalse(context.viewModel.statusTextIsLight)
    }

    private func makeContext() -> (viewModel: ComicReaderViewModel, cleanup: () -> Void) {
        let suiteName = "ComicReaderStatusBackdropTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        let cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(suiteName, isDirectory: true)
        let settings = ComicReaderSettings(defaults: defaults)
        settings.prefetchingEnabled = false
        let viewModel = ComicReaderViewModel(
            chapters: [ComicChapterDescriptor(index: 0, id: "c0", url: "https://example.com/c0", title: "第一章")],
            startIndex: 0,
            provider: { _ in throw ComicImageError.chapterNotLoaded },
            imagePipeline: ComicImagePipeline(
                transport: UnusedComicTransport(),
                bytesDecoder: UnusedComicBytesDecoder(),
                diskCache: ComicImageCache(rootDirectory: cacheDirectory),
                perSourceConcurrency: 1
            ),
            settings: settings
        )
        return (
            viewModel,
            {
                defaults.removePersistentDomain(forName: suiteName)
                try? FileManager.default.removeItem(at: cacheDirectory)
            }
        )
    }
}
