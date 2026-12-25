import Foundation
import Testing
@testable import Runner

struct ImageSearchTests {
    @Test("网页链接和无扩展名的图片可提交；只拒绝无效地址")
    func acceptsHTTPPages() {
        #expect(ImageSearchURL.httpURL(from: "  https://example.invalid  ")?.host == "example.invalid")
        #expect(ImageSearchURL.httpURL(from: "http://example.invalid/media?id=4") != nil)
        #expect(ImageSearchURL.httpURL(from: "file:///tmp/screenshot.jpg") == nil)
        #expect(ImageSearchURL.httpURL(from: "https://") == nil)
        #expect(ImageSearchURL.httpURL(from: "   ") == nil)
    }

    @Test("发送到 trace.moe 的签名链接保持完整")
    func encodesNestedQuery() throws {
        let source = try #require(URL(string: "https://example.invalid/media?token=a+%2B&path=%2F"))
        let request = try TraceAPI.makeRequest(anilistInfo: 2, imageURL: source)
        let url = try #require(request.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.first { $0.name == "url" }?.value == source.absoluteString)
        #expect(!url.absoluteString.contains("+"))
    }

    @Test("优先使用明确的 API 错误，不把回显的 URL 带出解析器")
    func categorizesServiceErrors() throws {
        let echoed = Data(#"{"error":"Failed to fetch image https://example.invalid/private?token=secret"}"#.utf8)
        #expect(throws: TraceAPI.SearchFailure.unreadableLink) {
            try TraceAPI.decodeResponse(echoed, status: 403, isLink: true)
        }
        #expect(throws: TraceAPI.SearchFailure.unreadableLink) {
            try TraceAPI.decodeResponse(echoed, status: 200, isLink: true)
        }
        let bodyTooLarge = Data(#"{"error":"Failed to fetch image https://example.invalid/private: Response body exceeds maximum allowed size of 26214400 bytes"}"#.utf8)
        #expect(throws: TraceAPI.SearchFailure.imageTooLarge) {
            try TraceAPI.decodeResponse(bodyTooLarge, status: 400, isLink: true)
        }
        #expect(throws: TraceAPI.SearchFailure.rateLimited) {
            try TraceAPI.decodeResponse(Data(), status: 402, isLink: true)
        }
        #expect(throws: TraceAPI.SearchFailure.service) {
            try TraceAPI.decodeResponse(Data(), status: 503, isLink: true)
        }
        let processFailure = Data(#"{"error":"Failed to process image"}"#.utf8)
        #expect(throws: TraceAPI.SearchFailure.ambiguousImage) {
            try TraceAPI.decodeResponse(processFailure, status: 400, isLink: true)
        }
        #expect(throws: TraceAPI.SearchFailure.ambiguousImage) {
            try TraceAPI.decodeResponse(Data("Bad Request".utf8), status: 400, isLink: true)
        }
        let empty = Data(#"{"frameCount":0,"error":"","result":[]}"#.utf8)
        #expect(try TraceAPI.decodeResponse(empty, status: 200, isLink: true).isEmpty)
    }

    @Test("不依赖后缀或 MIME，实际解码并拒绝被伪装的网页和截断图片")
    func checksActualImageBytes() async throws {
        let session = fixtureSession()
        defer { session.invalidateAndCancel() }
        let image = await ImageSearchLinkProbe.read(fixtureURL("image"), previous: nil, session: session)
        #expect(image.image?.width == 1)
        for path in ["page", "page.jpg", "broken.png"] {
            let result = await ImageSearchLinkProbe.read(fixtureURL(path), previous: nil, session: session)
            guard case .unreadable = result else { Issue.record("应拒绝 \(path)"); continue }
        }
    }

    @Test("有 Content-Length 和未知长度的响应都受字节上限约束")
    func boundsResponseBody() async {
        let session = fixtureSession()
        defer { session.invalidateAndCancel() }
        for path in ["declared-large", "chunked"] {
            let result = await ImageSearchLinkProbe.read(fixtureURL(path), previous: nil, session: session, maxBytes: 16)
            guard case .tooLarge = result else { Issue.record("未限制 \(path) 的响应大小"); continue }
        }
    }

    @Test("304 不重下图片；源站已换成网页时不能用预览作证")
    func revalidatesPreviouslyDecodedImage() async throws {
        let session = fixtureSession()
        defer { session.invalidateAndCancel() }
        let stableURL = fixtureURL("stable")
        let preview = await ImageSearchLinkProbe.read(stableURL, previous: nil, session: session)
        let image = try #require(preview.image)
        let unchanged = await ImageSearchLinkProbe.read(stableURL, previous: preview, session: session, maxBytes: 1)
        #expect(unchanged.image === image)

        let reusedURL = fixtureURL("changed")
        let stale = await ImageSearchLinkProbe.read(reusedURL, previous: preview, session: session)
        #expect(stale.image != nil) // 别的链接即使使用相同的 ETag，也不能参与条件请求。
        let changed = await ImageSearchLinkProbe.read(reusedURL, previous: stale, session: session)
        guard case .unreadable = changed else { Issue.record("已不用的旧图不应作证"); return }
    }

    @MainActor
    @Test("同一草稿的在途读取被复用，重提时重新验证已完成的预览")
    func sharesInFlightReadButNotStaleResult() async throws {
        let image = try #require(ImageSearchLinkProbe.decode(fixturePNG).image)
        let reads = LinkReads([.image(image, validator: nil), .unreadable])
        let controller = ImageSearchController(searchLink: { _ in [] }, inspectLink: { url, previous in
            await reads.read(url, previous: previous)
        })
        let url = fixtureURL("image")
        controller.updatePreview(for: url)
        await controller.search(imageURL: url)
        #expect(status(of: controller) == .noMatches)
        #expect(controller.previewImage != nil)
        #expect(await reads.urls == [url])

        await controller.search(imageURL: url)
        #expect(status(of: controller) == .unreadableLink)
        #expect(controller.previewImage == nil)
        #expect(await reads.urls == [url, url])
    }

    @MainActor
    @Test("编辑或清空草稿不清已提交错误，下一次提交替换错误")
    func draftDoesNotReplaceCommittedStatus() async {
        let old = fixtureURL("page.jpg")
        let new = fixtureURL("image")
        let reads = LinkReads([])
        let best = TraceResultItem.fromJSON(.object(["filename": .string("best"), "similarity": .double(0.95)]))
        let other = TraceResultItem.fromJSON(.object(["filename": .string("other"), "similarity": .double(0.7)]))
        let controller = ImageSearchController(searchLink: { url in
            if url == old { throw TraceAPI.SearchFailure.unreadableLink }
            return [other, best]
        }, inspectLink: { url, previous in
            await reads.read(url, previous: previous)
        })
        await controller.search(imageURL: old)
        #expect(status(of: controller) == .unreadableLink)
        controller.updatePreview(for: new)
        #expect(controller.previewURL == new)
        #expect(status(of: controller) == .unreadableLink)
        controller.updatePreview(for: nil)
        #expect(controller.previewURL == nil)
        #expect(status(of: controller) == .unreadableLink)
        await controller.search(imageURL: new)
        guard case .matches(let matches) = controller.outcome else { Issue.record("新结果没有替换旧错误"); return }
        #expect(matches.map(\.filename) == ["best", "other"])
        #expect(await reads.urls.isEmpty)
    }

    @MainActor
    @Test("接口处理失败时，可解码图与源站网页给出不同的结果")
    func differentiatesAmbiguousFailure() async throws {
        let image = try #require(ImageSearchLinkProbe.decode(fixturePNG).image)
        let reads = LinkReads([.image(image, validator: nil), .unreadable, .unavailable])
        let controller = ImageSearchController(searchLink: { _ in throw TraceAPI.SearchFailure.ambiguousImage }, inspectLink: { url, previous in
            await reads.read(url, previous: previous)
        })
        for (path, expected) in [("image", ImageSearchController.Status.failed), ("page", .unreadableLink), ("timeout", .failed)] {
            await controller.search(imageURL: fixtureURL(path))
            #expect(status(of: controller) == expected)
        }
    }

    @MainActor
    @Test("输入校验的提示留在结果区，下一次提交才覆盖")
    func rejectedInputPersistsUntilSubmit() async {
        let url = fixtureURL("page")
        let controller = ImageSearchController(searchLink: { _ in [] }, inspectLink: { _, _ in .unreadable })
        controller.rejectInput(.invalidLink)
        controller.updatePreview(for: url)
        controller.updatePreview(for: nil)
        #expect(status(of: controller) == .invalidLink)

        await controller.search(imageURL: url)
        #expect(status(of: controller) == .unreadableLink)
    }

    @MainActor
    private func status(of controller: ImageSearchController) -> ImageSearchController.Status? {
        if case .status(let status) = controller.outcome { return status }
        return nil
    }

    private func fixtureSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.protocolClasses = [ImageSearchFixtureProtocol.self]
        return URLSession(configuration: configuration)
    }
}

private let fixturePNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!

private func fixtureURL(_ path: String) -> URL {
    URL(string: "https://image-search-test.invalid/\(path)")!
}

private actor LinkReads {
    private var results: [ImageSearchLinkProbe.Result]
    private(set) var urls: [URL] = []

    init(_ results: [ImageSearchLinkProbe.Result]) { self.results = results }

    func read(_ url: URL, previous: ImageSearchLinkProbe.Result?) -> ImageSearchLinkProbe.Result {
        urls.append(url)
        return results.isEmpty ? .unavailable : results.removeFirst()
    }
}

private final class ImageSearchFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "image-search-test.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        var status = 200
        var body = fixturePNG
        var headers = ["Content-Type": "text/plain"]
        switch url.lastPathComponent {
        case "stable", "changed":
            headers["ETag"] = "\"v1\""
            if request.value(forHTTPHeaderField: "If-None-Match") == "\"v1\"" {
                if url.lastPathComponent == "stable" {
                    status = 304
                    body = Data()
                } else {
                    headers["ETag"] = "\"v2\""
                    body = Data("<!DOCTYPE html><html>new content</html>".utf8)
                }
            }
        case "page", "page.jpg":
            headers["Content-Type"] = "image/jpeg"
            body = Data("<!DOCTYPE html><html>not a picture</html>".utf8)
        case "broken.png":
            headers["Content-Type"] = "image/png"
            body = Data(body.prefix(32))
        case "declared-large":
            headers["Content-Length"] = "2048"
            body = Data([0])
        case "chunked":
            headers["Transfer-Encoding"] = "chunked"
        default: break
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client.urlProtocol(self, didLoad: body) }
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
