import XCTest
@testable import mtsk

final class SourceBrowserOptionsTests: XCTestCase {
    func testUserAgentOnlyKeepsDefaultPresentation() {
        let options = SourceBrowserOptions(json: #"{"userAgent":"DesktopUA"}"#)
        XCTAssertEqual(options.userAgent, "DesktopUA")
        XCTAssertFalse(options.isCustom)
    }

    func testUAOnlyKeepsDefaultPresentation() {
        let options = SourceBrowserOptions(json: #"{"ua":"DesktopUA"}"#)
        XCTAssertEqual(options.userAgent, "DesktopUA")
        XCTAssertFalse(options.isCustom)
    }

    func testExplicitLayoutParameterEnablesCustomPresentation() {
        let options = SourceBrowserOptions(json: #"{"userAgent":"DesktopUA","heightPercentage":0.5}"#)
        XCTAssertEqual(options.userAgent, "DesktopUA")
        XCTAssertEqual(options.heightPercentage, 0.5, accuracy: 0.001)
        XCTAssertTrue(options.isCustom)
    }

    func testEmptyOptionsKeepDefaultPresentation() {
        XCTAssertFalse(SourceBrowserOptions().isCustom)
        XCTAssertFalse(SourceBrowserOptions(json: "{}").isCustom)
    }
}
