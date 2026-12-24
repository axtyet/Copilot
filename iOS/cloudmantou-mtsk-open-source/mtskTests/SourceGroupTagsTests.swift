import XCTest
@testable import mtsk

final class SourceGroupTagsTests: XCTestCase {
    func testParseSplitsOnAllSeparatorsAndTrims() {
        XCTAssertEqual(SourceGroupTags.parse("🌙 小说,📚 漫画；音频 | 视频"), ["🌙 小说", "📚 漫画", "音频", "视频"])
        XCTAssertEqual(SourceGroupTags.parse(" a , ,b；  "), ["a", "b"])
        XCTAssertEqual(SourceGroupTags.parse("a,b，c；d；|e"), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(SourceGroupTags.parse("仅一个分组"), ["仅一个分组"])
        XCTAssertEqual(SourceGroupTags.parse(""), [])
        XCTAssertEqual(SourceGroupTags.parse("  "), [])
        XCTAssertEqual(SourceGroupTags.parse(nil), [])
    }

    func testSerializeJoinsWithCommaAndRoundTrips() {
        XCTAssertEqual(SourceGroupTags.serialize(["a", "b"]), "a,b")
        XCTAssertEqual(SourceGroupTags.serialize([]), "")
        let tags = ["🌙 小说", "📚 漫画", "收藏"]
        XCTAssertEqual(SourceGroupTags.parse(SourceGroupTags.serialize(tags)), tags)
    }

    func testCommonTagsReturnsIntersectionInFirstSourceOrder() {
        XCTAssertEqual(SourceGroupTags.commonTags(among: ["a,b", "b,a", "b,c"]), ["b"])
        XCTAssertEqual(SourceGroupTags.commonTags(among: ["a", "b"]), [])
        XCTAssertEqual(SourceGroupTags.commonTags(among: ["a,b", "a,b"]), ["a", "b"])
        XCTAssertEqual(SourceGroupTags.commonTags(among: [nil, "a"]), [])
        XCTAssertEqual(SourceGroupTags.commonTags(among: ["a"]), ["a"])
        XCTAssertEqual(SourceGroupTags.commonTags(among: []), [])
    }

    func testValidationErrorRejectsEmptyOversizedAndSeparatorNames() {
        XCTAssertNil(SourceGroupTags.validationError("我的分组"))
        XCTAssertNil(SourceGroupTags.validationError("  收藏  "))
        XCTAssertNil(SourceGroupTags.validationError(String(repeating: "组", count: 40)))
        XCTAssertNotNil(SourceGroupTags.validationError(""))
        XCTAssertNotNil(SourceGroupTags.validationError("   "))
        XCTAssertNotNil(SourceGroupTags.validationError(String(repeating: "组", count: 41)))
        XCTAssertNotNil(SourceGroupTags.validationError("a,b"))
        XCTAssertNotNil(SourceGroupTags.validationError("a，b"))
        XCTAssertNotNil(SourceGroupTags.validationError("a；b"))
        XCTAssertNotNil(SourceGroupTags.validationError("a|b"))
    }

    func testSortedForDisplayOrdersNovelComicAudioVideoThenOthers() {
        let tags = ["BB", "视频", "📚 漫画", "🌙 小说", "音频", "AA"]
        XCTAssertEqual(
            SourceGroupTags.sortedForDisplay(tags),
            ["🌙 小说", "📚 漫画", "音频", "视频", "AA", "BB"]
        )
    }
}
