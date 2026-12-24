import Foundation
import XCTest
@testable import mtsk

final class SourceLatencyAdaptationTests: XCTestCase {
    private struct RankableSource: SearchRankable {
        let alias: String
        let weight: Int

        var searchRankAlias: String { alias }
        var searchRankWeight: Int { weight }
    }

    private func candidate(id: String, name: String, ms: Int?, bookScore: Int = 0) -> AlternativeSource {
        AlternativeSource(
            sourceID: id,
            sourceName: name,
            detailUrl: "https://example.invalid/\(id)",
            weight: 0,
            matchScore: 3,
            respondTimeMs: ms,
            bookScore: bookScore
        )
    }

    func testFastSwitchCandidateRanksBeforeSlowOneAtSameScore() {
        let ranked = sortedAlternativeSources([
            candidate(id: "slow", name: "慢源", ms: 9_000),
            candidate(id: "fast", name: "快源", ms: 400),
            candidate(id: "unknown", name: "未知", ms: nil)
        ])
        XCTAssertEqual(ranked.map(\.sourceID), ["fast", "unknown", "slow"])
    }

    func testUserRatingStillBeatsResponseTime() {
        let ranked = sortedAlternativeSources([
            candidate(id: "fast", name: "快源", ms: 200),
            candidate(id: "slow", name: "慢源", ms: 12_000, bookScore: 1)
        ])
        XCTAssertEqual(ranked.map(\.sourceID), ["slow", "fast"])
    }

    func testSearchRankPutsKnownSlowSourceLast() {
        let ranked = SearchSchedulingPolicy.rank(
            [
                RankableSource(alias: "slow", weight: 100),
                RankableSource(alias: "normal", weight: 0),
                RankableSource(alias: "fast", weight: 0)
            ],
            usage: [:],
            latencies: ["slow": 9_000, "fast": 300]
        )
        XCTAssertEqual(ranked.map(\.alias), ["fast", "normal", "slow"])
    }

    func testTimeoutOnlyShrinksForKnownFastGlobalSources() {
        XCTAssertEqual(
            SearchSchedulingPolicy.perSourceTimeout(
                requestTimeout: 20, isSingleSource: false, usesWebView: false, latencyMs: 300
            ),
            8
        )
        XCTAssertEqual(
            SearchSchedulingPolicy.perSourceTimeout(
                requestTimeout: 20, isSingleSource: false, usesWebView: false, latencyMs: 9_000
            ),
            10
        )
        XCTAssertEqual(
            SearchSchedulingPolicy.perSourceTimeout(
                requestTimeout: 20, isSingleSource: true, usesWebView: false, latencyMs: 300
            ),
            20
        )
        XCTAssertEqual(
            SearchSchedulingPolicy.perSourceTimeout(
                requestTimeout: 20, isSingleSource: false, usesWebView: true, latencyMs: 300
            ),
            20
        )
    }

    func testLatencyStoreUsesEWMAAndIgnoresInvalidSamples() {
        let suite = "SourceLatencyAdaptationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SourceLatencyStore(defaults: defaults)

        store.record(alias: "source-a", elapsedMs: 1_000)
        store.record(alias: "source-a", elapsedMs: 2_000)
        store.record(alias: "source-a", elapsedMs: -1)
        store.record(alias: "  ", elapsedMs: 500)

        XCTAssertEqual(store.latencyMs(for: "source-a"), 1_300)
        XCTAssertEqual(store.latencies(for: ["source-a", "missing"]), ["source-a": 1_300])

        store.reset(aliases: ["source-a"])
        XCTAssertNil(store.latencyMs(for: "source-a"))
    }
}
