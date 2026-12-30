import XCTest
@testable import Linker

/// The Wi-Fi networks where Linker is off: what may join the list, and the
/// rules iOS follows.
final class WiFiOffTests: XCTestCase {
    func testAdding() {
        XCTAssertEqual(WiFiOff.adding(" Home 5G\n", to: []), .success(["Home 5G"]))
        XCTAssertEqual(WiFiOff.adding("Office", to: ["Home"]), .success(["Home", "Office"]))
        XCTAssertEqual(WiFiOff.adding("  ", to: []), .failure(.empty))
        XCTAssertEqual(WiFiOff.adding("Home", to: ["Home"]), .failure(.listed))
        // Another case is another network.
        XCTAssertEqual(WiFiOff.adding("home", to: ["Home"]), .success(["Home", "home"]))
    }

    func testLongestName() {
        let longest = String(repeating: "a", count: 32)
        XCTAssertEqual(WiFiOff.adding(longest, to: []), .success([longest]))
        XCTAssertEqual(WiFiOff.adding(longest + "a", to: []), .failure(.tooLong))
        // Bytes count, not characters: 11 of these are 33.
        XCTAssertEqual(WiFiOff.adding(String(repeating: "网", count: 11), to: []), .failure(.tooLong))
    }

    /// An iPhone's hotspot has a curly apostrophe; people write a straight one.
    func testApostrophes() {
        XCTAssertEqual(WiFiOff.spellings("Home"), ["Home"])
        XCTAssertEqual(WiFiOff.spellings("Ann's iPhone"), ["Ann's iPhone", "Ann\u{2019}s iPhone"])
        XCTAssertEqual(WiFiOff.spellings("Ann\u{2019}s iPhone"), ["Ann's iPhone", "Ann\u{2019}s iPhone"])
        XCTAssertEqual(WiFiOff.adding("Ann's iPhone", to: ["Ann\u{2019}s iPhone"]), .failure(.listed))
    }

    func testRules() {
        XCTAssertEqual(WiFiOff.rules(off: [], alwaysOn: false, killSwitch: false), [])
        // The kill switch includes Always on.
        XCTAssertEqual(WiFiOff.rules(off: [], alwaysOn: true, killSwitch: false), [.connect])
        XCTAssertEqual(WiFiOff.rules(off: [], alwaysOn: false, killSwitch: true), [.connect])
        XCTAssertEqual(WiFiOff.rules(off: [], alwaysOn: true, killSwitch: true), [.connect])
        // The networks come first: iOS takes the first rule that matches.
        for alwaysOn in [false, true] {
            for killSwitch in [false, true] {
                XCTAssertEqual(WiFiOff.rules(off: ["Home", "Office"], alwaysOn: alwaysOn, killSwitch: killSwitch), [.disconnect(["Home", "Office"]), .connect])
            }
        }
    }
}
