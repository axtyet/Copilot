import XCTest
@testable import Linker

/// The speed test's state: lines are marked while they are measured, the
/// results replace the old ones, a failure is shown, and the marks always
/// clear. The request is a stand-in; no daemon is needed.
@MainActor
final class SpeedTestTests: XCTestCase {
    private func model() -> AppModel {
        let m = AppModel()
        m.useFixture(status: Fixtures.status(running: true), delays: Fixtures.delays)
        return m
    }

    func testMarksTheLinesThenShowsTheResults() async throws {
        let m = model()
        let names = Array(Fixtures.lines.prefix(2))
        let gate = DispatchSemaphore(value: 0)
        let task = m.runTest(TestRequest(names: names), marking: names) { _ in
            gate.wait()
            return TestResult(results: names.map { Delay(name: $0, ms: 33, error: nil, at: nil, errorCode: nil) })
        }
        let running = try XCTUnwrap(task)
        XCTAssertEqual(m.testing, Set(names))
        XCTAssertTrue(m.isTesting(Fixtures.lines))
        XCTAssertFalse(m.isTesting([Fixtures.lines[2]]))

        // The same lines again while they are measured: nothing more is sent.
        let again = m.runTest(TestRequest(names: names), marking: names) { _ in
            XCTFail("a second test of the same lines was sent")
            return TestResult(results: [])
        }
        XCTAssertNil(again)

        gate.signal()
        await running.value
        XCTAssertTrue(m.testing.isEmpty)
        for n in names {
            XCTAssertEqual(m.delays[n]?.ms, 33)
            XCTAssertNotNil(m.delays[n]?.at, "a result without a time gets now")
        }
        XCTAssertEqual(m.delays[Fixtures.lines[2]]?.ms, Fixtures.delays[Fixtures.lines[2]]?.ms, "lines not tested keep their result")
        XCTAssertNil(m.errorMessage)
    }

    func testAFailureIsShownAndTheMarksClear() async throws {
        let m = model()
        let names = [Fixtures.lines[0]]
        let before = m.delays[names[0]]?.ms
        let task = try XCTUnwrap(m.runTest(TestRequest(names: names), marking: names) { _ in
            throw URLError(.timedOut)
        })
        XCTAssertEqual(m.testing, Set(names))
        await task.value
        XCTAssertTrue(m.testing.isEmpty)
        XCTAssertNotNil(m.errorMessage, "a failed test says so")
        XCTAssertEqual(m.delays[names[0]]?.ms, before, "the old result stays")
    }

    func testNothingToTestSendsNothing() {
        let m = model()
        XCTAssertNil(m.test(names: []))
        XCTAssertTrue(m.testing.isEmpty)
    }
}
