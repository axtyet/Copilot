import XCTest
@testable import Linker

/// The notifications Linker hands over (linkerkit BackgroundUpdate).
final class SubscriptionRefreshTests: XCTestCase {
    func testParse() {
        XCTAssertEqual(SubscriptionRefresh.parse("[]"), [])
        XCTAssertEqual(SubscriptionRefresh.parse("not json"), [])
        XCTAssertEqual(
            SubscriptionRefresh.parse(#"[{"subject": "air", "title": "Subscription expires soon", "body": "air: the plan expires on 2027-01-02."}]"#),
            [.init(subject: "air", title: "Subscription expires soon", body: "air: the plan expires on 2027-01-02.")]
        )
    }

    /// iOS refuses (and stops the app) for a task Info.plist does not list.
    func testInfoPlist() {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String], [SubscriptionRefresh.task])
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String], ["fetch"])
    }
}
