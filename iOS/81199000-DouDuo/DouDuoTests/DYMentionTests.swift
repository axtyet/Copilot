import XCTest

final class DYMentionTests: XCTestCase {
    func testUTF16Offsets() {
        let text = "😀哈哈 @小明 你好"
        let m = DYMention(start: 5, end: 8, sec: "MS4w", uid: "1")
        let hits = DYMentionLink.hits(in: text, mentions: [m])
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(String(text[hits[0].range]), "@小明")
    }

    func testCharacterOffsetsAndTrailingSpace() {
        let text = "@甲 @乙乙 好"
        let hits = DYMentionLink.hits(in: text, mentions: [DYMention(start: 3, end: 7, sec: "S", uid: nil)])
        XCTAssertEqual(hits.map { String(text[$0.range]) }, ["@乙乙"])
    }

    func testRejectsWrongOffsetsAndMissingSec() {
        let text = "你好 @小明"
        XCTAssertTrue(DYMentionLink.hits(in: text, mentions: [DYMention(start: 0, end: 2, sec: "S", uid: nil)]).isEmpty)
        XCTAssertTrue(DYMentionLink.hits(in: text, mentions: [DYMention(start: 3, end: 6, sec: nil, uid: "1")]).isEmpty)
        XCTAssertTrue(DYMentionLink.hits(in: text, mentions: [DYMention(start: 3, end: 99, sec: "S", uid: nil)]).isEmpty)
    }

    func testLinkRoundTrip() throws {
        let text = "@小明 a"
        let hit = try XCTUnwrap(DYMentionLink.hits(in: text, mentions: [DYMention(start: 0, end: 3, sec: "MS4w-_x", uid: "9")]).first)
        let url = try XCTUnwrap(DYMentionLink.url(for: hit, in: text))
        let back = try XCTUnwrap(DYMentionLink.parse(url))
        XCTAssertEqual(back.name, "小明")
        XCTAssertEqual(back.sec, "MS4w-_x")
        XCTAssertEqual(back.uid, "9")
        XCTAssertNil(DYMentionLink.parse(URL(string: "douduo://expand-caption")!))
    }
}
