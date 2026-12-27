import Foundation
import XCTest
@testable import mtsk

/// 听书「从当前位置」设置片头片尾：计算、边界与按书持久化。
final class AudioChapterSkipPolicyTests: XCTestCase {

    // MARK: - 输入与区间

    func testSecondsNormalizesInvalidAndOutOfRangeValues() {
        XCTAssertEqual(AudioChapterSkipPolicy.seconds(-1), 0)
        XCTAssertEqual(AudioChapterSkipPolicy.seconds(37.8), 37.8)
        XCTAssertEqual(AudioChapterSkipPolicy.seconds(3600), 3600)
        XCTAssertEqual(AudioChapterSkipPolicy.seconds(3601), 3600)
        XCTAssertEqual(AudioChapterSkipPolicy.seconds(.infinity), 0)
        XCTAssertEqual(AudioChapterSkipPolicy.seconds(.nan), 0)
    }

    func testIntervalUsesConfiguredIntroAndOutro() {
        XCTAssertEqual(
            AudioChapterSkipPolicy.interval(duration: 500, intro: 37, outro: 12),
            37...488
        )
        XCTAssertEqual(
            AudioChapterSkipPolicy.interval(duration: 500, intro: 0, outro: 0),
            0...500
        )
    }

    func testIntervalRejectsUnknownOrTooShortDuration() {
        XCTAssertNil(AudioChapterSkipPolicy.interval(duration: 0, intro: 10, outro: 10))
        XCTAssertNil(AudioChapterSkipPolicy.interval(duration: .nan, intro: 10, outro: 10))
        XCTAssertNil(AudioChapterSkipPolicy.interval(duration: .infinity, intro: 10, outro: 10))
        XCTAssertNil(AudioChapterSkipPolicy.interval(duration: 5, intro: 0, outro: 0))
    }

    func testIntervalRejectsOverlappingIntroAndOutro() {
        // 开头 + 结尾 >= 章节时长：整章不跳过。
        XCTAssertNil(AudioChapterSkipPolicy.interval(duration: 100, intro: 60, outro: 40))
        XCTAssertNil(AudioChapterSkipPolicy.interval(duration: 100, intro: 80, outro: 30))
        // 跳过后的正文不足 5 秒：整章不跳过。
        XCTAssertNil(AudioChapterSkipPolicy.interval(duration: 100, intro: 50, outro: 46))
        // 恰好保留 5 秒仍可播放。
        XCTAssertEqual(
            AudioChapterSkipPolicy.interval(duration: 100, intro: 50, outro: 45),
            50...55
        )
    }

    // MARK: - 片尾与手动跳转

    func testTailStartsAtConfiguredBoundary() {
        XCTAssertFalse(AudioChapterSkipPolicy.shouldSkipTail(
            time: 487.9, duration: 500, intro: 37, outro: 12))
        XCTAssertTrue(AudioChapterSkipPolicy.shouldSkipTail(
            time: 488, duration: 500, intro: 37, outro: 12))
        XCTAssertFalse(AudioChapterSkipPolicy.shouldSkipTail(
            time: 499, duration: 500, intro: 37, outro: 0))
    }

    func testTailDoesNotRunForUnknownOrOverlappingChapter() {
        XCTAssertFalse(AudioChapterSkipPolicy.shouldSkipTail(
            time: 99, duration: 0, intro: 0, outro: 10))
        XCTAssertFalse(AudioChapterSkipPolicy.shouldSkipTail(
            time: 99, duration: 100, intro: 80, outro: 30))
    }

    func testManualSeekIntoTailIsHandledButSeekBeforeTailRearmsIt() {
        XCTAssertTrue(AudioChapterSkipPolicy.tailHandledAfterSeek(
            to: 490, duration: 500, intro: 37, outro: 12))
        XCTAssertFalse(AudioChapterSkipPolicy.tailHandledAfterSeek(
            to: 100, duration: 500, intro: 37, outro: 12))
        // 手动进入片头同样不会被拉回片头结束点；该规则由播放器只在章节首次就绪时应用。
        XCTAssertEqual(
            AudioChapterSkipPolicy.interval(duration: 500, intro: 37, outro: 12)?.lowerBound,
            37
        )
    }

    // MARK: - 从播放器当前位置换算

    func testIntroFromCurrentPositionRoundsDown() {
        XCTAssertEqual(AudioChapterSkipPolicy.introSeconds(at: 197.8), 197)
        XCTAssertEqual(AudioChapterSkipPolicy.introSeconds(at: 0), 0)
        XCTAssertEqual(AudioChapterSkipPolicy.introSeconds(at: 3600.9), 3600)
        XCTAssertNil(AudioChapterSkipPolicy.introSeconds(at: -0.1))
        XCTAssertNil(AudioChapterSkipPolicy.introSeconds(at: .nan))
    }

    func testOutroFromCurrentPositionUsesDurationMinusPositionAndRoundsUp() {
        XCTAssertEqual(AudioChapterSkipPolicy.outroSeconds(at: 197.8, duration: 506), 309)
        XCTAssertEqual(AudioChapterSkipPolicy.outroSeconds(at: 0, duration: 506), 506)
        XCTAssertEqual(AudioChapterSkipPolicy.outroSeconds(at: 506, duration: 506), 0)
        // 播放器偶尔会在结束前略超时长：夹回时长后等价于不跳过片尾。
        XCTAssertEqual(AudioChapterSkipPolicy.outroSeconds(at: 506.4, duration: 506), 0)
        XCTAssertNil(AudioChapterSkipPolicy.outroSeconds(at: 10, duration: 0))
        XCTAssertNil(AudioChapterSkipPolicy.outroSeconds(at: .nan, duration: 506))
    }

    // MARK: - 按书持久化

    func testSettingsRoundTripAndRemainIsolatedPerBook() throws {
        let suiteName = "AudioChapterSkipPolicyTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        AudioChapterSkipPolicy.save(
            .init(intro: 197, outro: 309), bookID: "book-a", defaults: defaults)
        AudioChapterSkipPolicy.save(
            .init(intro: 5, outro: 10), bookID: "book-b", defaults: defaults)

        XCTAssertEqual(
            AudioChapterSkipPolicy.load(bookID: "book-a", defaults: defaults),
            .init(intro: 197, outro: 309)
        )
        XCTAssertEqual(
            AudioChapterSkipPolicy.load(bookID: "book-b", defaults: defaults),
            .init(intro: 5, outro: 10)
        )
        XCTAssertEqual(
            AudioChapterSkipPolicy.load(bookID: "book-c", defaults: defaults),
            .init(intro: 0, outro: 0)
        )
    }

    func testLegacyKeysAndCorruptValuesStayCompatible() throws {
        let suiteName = "AudioChapterSkipPolicyTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 旧版本已经使用这两个键；已有预设值不迁移、不改默认值。
        defaults.set(15, forKey: "audio.skipIntro.legacy-book")
        defaults.set(5, forKey: "audio.skipOutro.legacy-book")
        XCTAssertEqual(
            AudioChapterSkipPolicy.load(bookID: "legacy-book", defaults: defaults),
            .init(intro: 15, outro: 5)
        )

        defaults.set(-20, forKey: "audio.skipIntro.corrupt-book")
        defaults.set(99_999, forKey: "audio.skipOutro.corrupt-book")
        XCTAssertEqual(
            AudioChapterSkipPolicy.load(bookID: "corrupt-book", defaults: defaults),
            .init(intro: 0, outro: 3600)
        )
    }
}
