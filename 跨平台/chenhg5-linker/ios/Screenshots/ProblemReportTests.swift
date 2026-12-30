import XCTest
@testable import Linker

final class ProblemReportTests: XCTestCase {
    func testKeepsOnlyTheLastReport() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let at = Date(timeIntervalSince1970: 1_798_533_000)
        let first = try ProblemReport.write(Data("a".utf8), at: at, in: tmp)
        XCTAssertEqual(first.lastPathComponent, "linker-diagnostics-20261229-083000.zip")
        let second = try ProblemReport.write(Data("b".utf8), at: at.addingTimeInterval(1), in: tmp)
        XCTAssertEqual(try Data(contentsOf: second), Data("b".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
    }
}
