import Foundation
import XCTest
@testable import mtsk

final class AppInstallDefaultsTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "app.install.defaults.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testFreshInstallWritesNewDefaults() {
        let profile = AppInstallDefaults.applyIfNeeded(defaults: defaults, legacyInstallExists: false)

        XCTAssertEqual(profile, .current)
        XCTAssertEqual(AppInstallDefaults.profile(in: defaults), .current)
        XCTAssertTrue(defaults.bool(forKey: "bs_tapCoverOpensDetail"))
        XCTAssertTrue(defaults.bool(forKey: "tr_autoHomeIndicator"))
        XCTAssertEqual(defaults.integer(forKey: ReaderStatusBarVisibility.defaultsKey), ReaderStatusBarVisibility.menu.rawValue)
        XCTAssertEqual(defaults.string(forKey: ReaderSwipeDirection.up.storageKey), ReaderSwipeGestureAction.exitReader.rawValue)
        XCTAssertEqual(defaults.string(forKey: ReaderSwipeDirection.down.storageKey), ReaderSwipeGestureAction.toggleBookmark.rawValue)
        XCTAssertTrue(defaults.bool(forKey: "tr_showFProgress"))
        XCTAssertTrue(defaults.bool(forKey: "cr_showFProgress"))
        let catalogKeys = Set(ConfigTransferCatalog.switches.map(\.key))
        XCTAssertTrue(Set(AppInstallDefaults.currentValues.keys).isSubset(of: catalogKeys))
    }

    func testUpgradeRetainsExistingChoicesAndMissingLegacyDefaults() {
        defaults.set(false, forKey: "bs_tapCoverOpensDetail")
        defaults.set("openCatalog", forKey: ReaderSwipeDirection.up.storageKey)
        defaults.set(false, forKey: "cr_showFProgress")

        let profile = AppInstallDefaults.applyIfNeeded(defaults: defaults, legacyInstallExists: true)

        XCTAssertEqual(profile, .legacy)
        XCTAssertFalse(defaults.bool(forKey: "bs_tapCoverOpensDetail"))
        XCTAssertEqual(defaults.string(forKey: ReaderSwipeDirection.up.storageKey), "openCatalog")
        XCTAssertFalse(defaults.bool(forKey: "cr_showFProgress"))
        XCTAssertNil(defaults.object(forKey: ReaderStatusBarVisibility.defaultsKey))
        XCTAssertNil(defaults.object(forKey: ReaderSwipeDirection.down.storageKey))
        XCTAssertNil(defaults.object(forKey: "tr_showFProgress"))
    }

    func testProfileIsAppliedOnceAndNeverOverwritesLaterChanges() {
        _ = AppInstallDefaults.applyIfNeeded(defaults: defaults, legacyInstallExists: false)
        defaults.set(false, forKey: "bs_tapCoverOpensDetail")
        defaults.set(ReaderStatusBarVisibility.hidden.rawValue, forKey: ReaderStatusBarVisibility.defaultsKey)

        XCTAssertEqual(AppInstallDefaults.applyIfNeeded(defaults: defaults, legacyInstallExists: true), .current)
        XCTAssertFalse(defaults.bool(forKey: "bs_tapCoverOpensDetail"))
        XCTAssertEqual(defaults.integer(forKey: ReaderStatusBarVisibility.defaultsKey), ReaderStatusBarVisibility.hidden.rawValue)
    }

    func testExistingExplicitValueSurvivesEvenIfLegacyDatabaseIsMissing() {
        defaults.set(false, forKey: "bs_tapCoverOpensDetail")

        let profile = AppInstallDefaults.applyIfNeeded(defaults: defaults, legacyInstallExists: false)

        XCTAssertEqual(profile, .current)
        XCTAssertFalse(defaults.bool(forKey: "bs_tapCoverOpensDetail"))
        XCTAssertEqual(defaults.string(forKey: ReaderSwipeDirection.down.storageKey), ReaderSwipeGestureAction.toggleBookmark.rawValue)
    }
}
