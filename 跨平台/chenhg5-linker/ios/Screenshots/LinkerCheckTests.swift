import XCTest
@testable import Linker

/// "Is Linker slowing me down?": every answer has its words, and only what
/// was measured is shown.
final class LinkerCheckTests: XCTestCase {
    private func decode(_ json: String) throws -> LinkerCheck {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(LinkerCheck.self, from: Data(json.utf8))
    }

    func testWords() throws {
        for v in ["ok", "linker", "line", "network", "offline", "off", "unknown"] {
            XCTAssertEqual(try decode(#"{"verdict":"\#(v)"}"#).words.says, Words.text("phone.check.v.\(v)"))
        }
        // The codes in docs/api.md with words of their own.
        for code in ["line.down", "linker.dns", "linker.dns_direct", "linker.memory", "linker.fails", "network.dns"] {
            let v = code.prefix { $0 != "." }
            let w = try decode(#"{"verdict":"\#(v)","reason_code":"\#(code)"}"#).words
            XCTAssertEqual(w.says, Words.text("phone.check.v.\(code)"))
            XCTAssertEqual(w.next, Words.text("phone.check.next.\(code)") ?? Words.text("phone.check.next.\(v)"))
        }
        // One without, and a new verdict.
        XCTAssertEqual(try decode(#"{"verdict":"line","reason_code":"line.unstable"}"#).words.says, Words.text("phone.check.v.line"))
        XCTAssertEqual(try decode(#"{"verdict":"later"}"#).words.says, Words.text("phone.check.v.unknown"))
    }

    func testRows() throws {
        let c = try decode(#"""
        {"verdict":"line","node":"HK 01","direct":{"samples":10,"lost":0,"avg_ms":14,"jitter_ms":2},
         "line":{"samples":10,"lost":10},"added_ms":3,"dns_ms":24,"dns_failed":false,
         "memory":{"used":31,"limit":45,"near_limit":false,"gc_cpu":0.01},"samples_minutes":60}
        """#)
        let rows = c.rows { "\($0) MB" }
        XCTAssertEqual(rows.map(\.title), ["phone.check.added", "phone.check.dns", "net.local", "net.line", "phone.check.memory"])
        XCTAssertEqual(rows.map(\.value), ["3 ms", "24 ms", "14 ms", Words.ui("net.noReply"), Words.ui("phone.check.of", ["used": "31 MB", "limit": "45 MB"])])
        XCTAssertEqual(rows[3].name, "HK 01")
        XCTAssertNil(rows[3].detail)
    }

    func testOldMemoryIsNotShown() throws {
        for (stale, titles) in [(false, ["phone.check.memory"]), (true, [])] {
            let c = try decode(#"{"verdict":"unknown","memory":{"used":31,"limit":45,"age_seconds":900,"stale":\#(stale)}}"#)
            XCTAssertEqual(c.rows { _ in "" }.map(\.title), titles)
        }
    }

    func testOffShowsOnlyTheNetwork() throws {
        let c = try decode(#"{"verdict":"off","direct":{"samples":10,"lost":1,"avg_ms":14},"memory":{"used":31,"limit":45}}"#)
        XCTAssertEqual(c.rows { _ in "" }.map(\.title), ["net.local"])
    }
}
