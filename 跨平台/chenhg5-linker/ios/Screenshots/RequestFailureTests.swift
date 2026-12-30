import XCTest
@testable import Linker

/// Why a request failed, in the person's language.
@MainActor
final class RequestFailureTests: XCTestCase {
    override func tearDown() {
        Words.useLanguage(nil)
        super.tearDown()
    }

    private func request(_ fields: String) throws -> RequestEntry {
        let json = #"{"id":"1","host":"example.com","rule":"final","upload":0,"download":0"# + fields + "}"
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(RequestEntry.self, from: Data(json.utf8))
    }

    func testTheReasonIsTranslatedAndKeepsItsLine() throws {
        let r = try request(#","chain":["Proxy","DE 1"],"error":"DE 1: no answer in time","error_code":"conn.timeout""#)
        Words.useLanguage("en")
        XCTAssertEqual(Words.requestFailure(r), "DE 1: No answer in time")
        Words.useLanguage("zh-Hans")
        XCTAssertEqual(Words.requestFailure(r), "DE 1: 没有及时回应")
    }

    func testRefusedIPv6SaysTheNetworkHasNone() throws {
        let r = try request(#","error":"IPv6 is off","error_code":"conn.ipv6_off""#)
        Words.useLanguage("en")
        XCTAssertEqual(Words.requestFailure(r), "This network has no IPv6")
        Words.useLanguage("zh-Hans")
        XCTAssertEqual(Words.requestFailure(r), "当前网络不支持 IPv6")
    }

    func testAnUnknownReasonShowsLinkersText() throws {
        XCTAssertEqual(Words.requestFailure(try request(#","error":"something new","error_code":"conn.something-new""#)), "something new")
        XCTAssertEqual(Words.requestFailure(try request(#","error":"no code""#)), "no code")
        XCTAssertNil(Words.requestFailure(try request("")))
    }
}
