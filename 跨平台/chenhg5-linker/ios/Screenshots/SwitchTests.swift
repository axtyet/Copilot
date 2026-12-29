import XCTest
@testable import Linker

/// Turning Linker on and off: not held up by other actions, never sent
/// twice, and a failure is shown. The request is a stand-in; no daemon is
/// needed.
@MainActor
final class SwitchTests: XCTestCase {
    private func model(running: Bool) -> AppModel {
        let m = AppModel()
        m.useFixture(status: Fixtures.status(running: running))
        return m
    }

    func testASecondTapIsIgnoredWhileItSwitches() async throws {
        let m = model(running: false)
        let gate = DispatchSemaphore(value: 0)
        let task = try XCTUnwrap(m.toggle { path in
            XCTAssertEqual(path, "/v1/core/start")
            gate.wait()
        })
        XCTAssertTrue(m.switching)
        XCTAssertTrue(m.busy)
        XCTAssertNil(m.toggle { _ in XCTFail("a second request was sent") })
        gate.signal()
        await task.value
        XCTAssertFalse(m.switching)
        XCTAssertFalse(m.busy)
        XCTAssertNil(m.errorMessage)
    }

    func testItWorksWhileAnotherActionRuns() async throws {
        let m = model(running: true)
        m.useBusyFixture()
        XCTAssertTrue(m.busy)
        var sent: [String] = []
        let task = try XCTUnwrap(m.toggle { sent.append($0) })
        await task.value
        XCTAssertEqual(sent, ["/v1/core/stop"])
        XCTAssertFalse(m.switching)
        XCTAssertTrue(m.busy, "the other action still runs")
    }

    func testAFailureIsShownAndTheMarkClears() async throws {
        let m = model(running: false)
        let task = try XCTUnwrap(m.toggle { _ in throw URLError(.timedOut) })
        await task.value
        XCTAssertFalse(m.switching)
        XCTAssertNotNil(m.errorMessage)
    }
}
