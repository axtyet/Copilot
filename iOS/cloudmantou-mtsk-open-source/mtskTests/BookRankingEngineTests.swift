import XCTest
@testable import mtsk

final class BookRankingEngineTests: XCTestCase {
    private func makeItem(_ index: Int, category: String, weight: Int = 10) -> SearchBookItem {
        SearchBookItem(
            sourceID: "test-source",
            sourceName: "测试书源",
            sourceType: "text",
            weight: weight,
            bookName: "测试书 \(index)",
            author: "作者 \(index % 3)",
            detailUrl: "https://example.test/book/\(index)",
            url: nil,
            cover: nil,
            desc: nil,
            category: category,
            status: "连载",
            lastChapterTitle: nil,
            wordCount: nil
        )
    }

    /// 单题材全源搜索即使命中大量候选，也不能因多样性打散而只展示前 2 本。
    func testSingleGenreDoesNotTruncateByDiversity() {
        let candidates = (0..<20).map { makeItem($0, category: "玄幻", weight: 50 - $0) }
        var profile = UserTasteProfile()
        profile.genreWeights = ["玄幻": 5.0]
        profile.representativeTitles = ["已读书"]

        let result = BookRankingEngine.rank(
            candidates: candidates,
            profile: profile,
            excludedTitles: [],
            dismissedIDs: [],
            limit: 60
        )
        XCTAssertEqual(result.count, 20)
        XCTAssertEqual(Set(result.map(\.item.id)).count, 20)
    }

    /// 跨题材时同题材连续不超过 2 本，且保留全部候选不重复。
    func testCrossGenreDiversityCapsConsecutiveAtTwo() {
        let candidates = (0..<6).map { makeItem($0, category: "玄幻", weight: 80 - $0) }
            + (6..<12).map { makeItem($0, category: "科幻", weight: 70 - ($0 - 6)) }
        var profile = UserTasteProfile()
        profile.genreWeights = ["玄幻": 6.0, "科幻": 2.0]
        profile.representativeTitles = ["已读书"]

        let result = BookRankingEngine.rank(
            candidates: candidates,
            profile: profile,
            excludedTitles: [],
            dismissedIDs: [],
            limit: 60
        )
        XCTAssertEqual(result.count, 12)
        XCTAssertEqual(Set(result.map(\.item.id)).count, 12)
        var streak = 0
        var lastGenre: String?
        for entry in result {
            if entry.genre == lastGenre { streak += 1 } else { streak = 1; lastGenre = entry.genre }
            XCTAssertLessThanOrEqual(streak, 2, "同题材连续超过 2 本：\(entry.item.bookName)")
        }
    }

    /// 无画像时退化为稳定的热度榜单排序。
    func testNoProfileFallsBackToHotRanking() {
        let candidates = [
            makeItem(0, category: "玄幻", weight: 10),
            makeItem(1, category: "科幻", weight: 99),
            makeItem(2, category: "历史", weight: 50)
        ]
        let result = BookRankingEngine.rank(
            candidates: candidates,
            profile: nil,
            excludedTitles: [],
            dismissedIDs: [],
            limit: 10
        )
        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result.first?.item.bookName, "测试书 1")
        XCTAssertEqual(result.last?.item.bookName, "测试书 0")
    }
}
