import XCTest
@testable import Linker

/// The Settings tab's badge: subscription troubles the person has not seen.
@MainActor
final class SubscriptionTroublesTests: XCTestCase {
    private let suite = "SubscriptionTroublesTests"
    private var defaults: UserDefaults!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func sub(_ name: String, alert: String? = nil, failures: Int? = nil, error: String? = nil) -> SubscriptionInfo {
        let usage = alert.map { SubscriptionUsage(used: 0, total: 0, remaining: 0, expire: nil, daysLeft: nil, alert: $0) }
        return SubscriptionInfo(name: name, url: "https://example.com", nodes: 1, lastError: error, failures: failures, usage: usage)
    }

    /// The app started with these subscriptions, on Home.
    private func start(_ subs: [SubscriptionInfo], tab: AppTab = .home) -> AppModel {
        let m = AppModel()
        m.useFixture(status: nil, subscriptions: subs, tab: tab, defaults: defaults)
        return m
    }

    func testOnlyRealTroublesCount() {
        XCTAssertEqual(SubscriptionTroubles.of(sub("a")), [])
        XCTAssertEqual(SubscriptionTroubles.of(sub("a", alert: "")), [])
        XCTAssertEqual(SubscriptionTroubles.of(sub("a", failures: 2, error: "timeout")), [])
        XCTAssertEqual(SubscriptionTroubles.of(sub("a", failures: 3)), [])
        XCTAssertEqual(SubscriptionTroubles.of(sub("a", failures: 3, error: "timeout")), ["failing:a"])
        XCTAssertEqual(SubscriptionTroubles.of(sub("a", alert: "low", failures: 3, error: "timeout")), ["low:a", "failing:a"])
    }

    func testOpeningSettingsClearsTheBadgeButNotTheRow() {
        let m = start([sub("a", alert: "expiring"), sub("b")])
        XCTAssertEqual(m.unseenTroubles, 1)
        m.tab = .lines
        XCTAssertEqual(m.unseenTroubles, 1, "only Settings shows the trouble")
        m.tab = .settings
        XCTAssertEqual(m.unseenTroubles, 0)
        m.tab = .home
        XCTAssertEqual(m.unseenTroubles, 0)
        XCTAssertEqual(m.subscriptionTroubles, 1, "the row still says so")
    }

    func testSeenStaysAfterARelaunchAndANewTroubleShows() {
        start([sub("a", alert: "expiring")]).tab = .settings
        XCTAssertEqual(start([sub("a", alert: "expiring")]).unseenTroubles, 0)
        XCTAssertEqual(start([sub("a", alert: "expired")]).unseenTroubles, 1, "another kind")
        XCTAssertEqual(start([sub("b", alert: "expiring")]).unseenTroubles, 1, "another subscription")
    }

    func testATroubleThatWentAwayCountsAgain() {
        let failing = sub("a", failures: 3, error: "timeout")
        start([failing]).tab = .settings
        XCTAssertEqual(start([failing]).unseenTroubles, 0)
        XCTAssertEqual(start([sub("a")]).unseenTroubles, 0)
        XCTAssertEqual(start([failing]).unseenTroubles, 1)
    }

    func testATroubleThatComesWhileSettingsIsOpenIsSeen() {
        let m = start([sub("a", alert: "low")], tab: .settings)
        XCTAssertEqual(m.unseenTroubles, 0)
        m.tab = .home
        XCTAssertEqual(m.unseenTroubles, 0)
    }
}
