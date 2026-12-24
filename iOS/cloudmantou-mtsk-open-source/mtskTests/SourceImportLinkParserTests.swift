import Foundation
import XCTest
@testable import mtsk

final class SourceImportLinkParserTests: XCTestCase {
    func testShareTextStopsAtLineBreakOrPunctuation() {
        let link = "https://example.com/a.json"
        for raw in [link + "\n复制导入", link + "。", "书源：" + link + " 复制导入",
                    "yuedu://booksource/importonline?src=" + link + "\r\n备注"] {
            XCTAssertEqual(SourceImportLinkParser.parse(raw), .remoteURL(link))
            XCTAssertEqual(SourceImportLinkParser.parseExplicitSourceLink(raw), .remoteURL(link))
        }
    }

    func testInnerQueryDoesNotReplaceOuterDownloadURL() {
        let inner = "https://example.com/download?id=7&src=mobile&url=https://other.example/a.json"
        for prefix in ["yuedu://booksource/importonline?url=", "xiangse://import/", "xsreader://"] {
            XCTAssertEqual(SourceImportLinkParser.parse(prefix + inner), .remoteURL(inner))
        }
        XCTAssertEqual(SourceImportLinkParser.parse("mtsk://import?type=book&src=https%3A%2F%2Fexample.com%2Fa.json&v=2"),
                       .remoteURL("https://example.com/a.json"))
    }

    func testDeepLinkPreservesUnencodedInnerQueryParameters() {
        let raw = "yuedu://booksource/importonline?src=https://www.yckceo.com/yuedu/shuyuan/json/id/123.json?token=abc&v=2"
        XCTAssertEqual(
            SourceImportLinkParser.parse(raw),
            .remoteURL("https://www.yckceo.com/yuedu/shuyuan/json/id/123.json?token=abc&v=2")
        )
    }

    func testDeepLinkDecodesPercentEncodedSrcWithChineseFilename() {
        let raw = "legado://import/bookSource?src=https%3A%2F%2Fexample.com%2F%E4%B9%A6%E6%BA%90.json"
        XCTAssertEqual(
            SourceImportLinkParser.parse(raw),
            .remoteURL("https://example.com/%E4%B9%A6%E6%BA%90.json")
        )
    }

    func testXiangseLinkPreservesPercentEncodedQueryParameters() {
        let raw = "xiangse://import/https://example.com/api?path=a%2Fb&token=x%2By"
        XCTAssertEqual(
            SourceImportLinkParser.parse(raw),
            .remoteURL("https://example.com/api?path=a%2Fb&token=x%2By")
        )
    }

    func testParsesURLWithUnencodedChineseSpacesAndBrackets() {
        let raw = "https://example.com/精品书源 [2026].json"
        XCTAssertEqual(
            SourceImportLinkParser.parse(raw),
            .remoteURL("https://example.com/%E7%B2%BE%E5%93%81%E4%B9%A6%E6%BA%90%20%5B2026%5D.json")
        )
    }

    func testExtractsLinkGluedAfterChinesePunctuation() {
        let raw = "书源链接：https://example.com/sources.xbs"
        XCTAssertEqual(
            SourceImportLinkParser.parse(raw),
            .remoteURL("https://example.com/sources.xbs")
        )
    }

    func testRewritesGitHubAndGiteeBlobSourceURLsToRaw() {
        XCTAssertEqual(
            SourceImportLinkParser.parse("https://github.com/demo/repo/blob/main/sources/all.json"),
            .remoteURL("https://raw.githubusercontent.com/demo/repo/main/sources/all.json")
        )
        XCTAssertEqual(
            SourceImportLinkParser.parse("https://gitee.com/demo/repo/blob/master/all.xbs"),
            .remoteURL("https://gitee.com/demo/repo/raw/master/all.xbs")
        )
    }

    func testFetchRemoteSourceDataSendsBrowserHeadersAndRetriesOn403() async throws {
        let url = URL(string: "https://example.com/sources.json")!
        let lock = NSLock()
        var capturedRequests: [URLRequest] = []

        let (data, response) = try await SourceLibraryViewModel.fetchRemoteSourceData(
            from: url,
            fallbackUserAgent: "TestMobileSafari/1.0"
        ) { request in
            let attempt: Int = {
                lock.lock()
                defer { lock.unlock() }
                capturedRequests.append(request)
                return capturedRequests.count
            }()
            if attempt == 1 {
                let forbidden = HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!
                return (Data(), forbidden)
            }
            let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data("[]".utf8), ok)
        }

        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "[]")
        XCTAssertEqual(capturedRequests.count, 2)
        XCTAssertEqual(capturedRequests[0].value(forHTTPHeaderField: "User-Agent"), HTTPUserAgent.legado)
        XCTAssertNotNil(capturedRequests[0].value(forHTTPHeaderField: "Accept-Language"))
        XCTAssertEqual(capturedRequests[1].value(forHTTPHeaderField: "User-Agent"), "TestMobileSafari/1.0")
        XCTAssertEqual(capturedRequests[1].value(forHTTPHeaderField: "Referer"), "https://example.com/")
    }

    func testHttpStatusFailureMessageIncludesStatusCode() {
        XCTAssertTrue(SourceLibraryViewModel.httpStatusFailureMessage(statusCode: 403).contains("403"))
        XCTAssertTrue(SourceLibraryViewModel.httpStatusFailureMessage(statusCode: 404).contains("404"))
        XCTAssertTrue(SourceLibraryViewModel.httpStatusFailureMessage(statusCode: 502).contains("502"))
    }
}
