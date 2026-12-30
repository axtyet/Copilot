import Foundation
import Testing
@testable import mtsk

@Suite("CoverStore proxy fallback", .serialized)
struct CoverStoreProxyFallbackTests {

    private struct StubResponse {
        var status: Int
        var headers: [String: String]
        var body: Data
        var delay: TimeInterval = 0
    }

    private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
        private static let lock = NSLock()
        private static var handler: (@Sendable (URLRequest) -> StubResponse)?
        private static var recorded: [(url: URL, headers: [String: String])] = []
        private var workItem: DispatchWorkItem?

        static func reset(_ handler: @escaping @Sendable (URLRequest) -> StubResponse) {
            lock.withLock {
                self.handler = handler
                recorded = []
            }
        }

        static func requests() -> [(url: URL, headers: [String: String])] {
            lock.withLock { recorded }
        }

        static func header(_ name: String, in headers: [String: String]) -> String? {
            headers.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame })?.value
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let headers = request.allHTTPHeaderFields ?? [:]
            let stub = Self.lock.withLock { () -> StubResponse? in
                Self.recorded.append((url, headers))
                return Self.handler?(request)
            }
            guard let stub else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            let work = DispatchWorkItem { [weak self] in
                guard let self, !(self.workItem?.isCancelled ?? true) else { return }
                guard let response = HTTPURLResponse(
                    url: url,
                    statusCode: stub.status,
                    httpVersion: "HTTP/1.1",
                    headerFields: stub.headers
                ) else {
                    self.client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                    return
                }
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: stub.body)
                self.client?.urlProtocolDidFinishLoading(self)
            }
            workItem = work
            if stub.delay > 0 {
                DispatchQueue.global().asyncAfter(deadline: .now() + stub.delay, execute: work)
            } else {
                work.perform()
            }
        }

        override func stopLoading() {
            workItem?.cancel()
        }
    }

    private static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]) + Data(count: 32)
    private static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(count: 32)
    private static let proxyURL = "https://images.weserv.nl/?url=https%3A%2F%2Fwww.alicesw.homes%2Fapi%2Fv1%2Fmedia%2Fabc&output=jpg&w=400"
    private static let directURL = "https://www.alicesw.homes/api/v1/media/abc"

    private func makeStore(
        maxDiskBytes: Int64 = CoverCachePolicy.maxDiskBytes,
        maxDownloadBytes: Int = CoverCachePolicy.maxDownloadBytes
    ) -> (CoverStore, URL) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cover-store-test-\(UUID().uuidString)", isDirectory: true)
        return (CoverStore(
            directoryURL: dir, session: URLSession(configuration: config),
            maxDiskBytes: maxDiskBytes, maxDownloadBytes: maxDownloadBytes
        ), dir)
    }

    @Test func proxyFailureFallsBackToDirectAndKeepsImageSniffAndCacheKey() async throws {
        let (store, dir) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let jpeg = Self.jpeg
        StubURLProtocol.reset { request in
            switch request.url?.host {
            case "images.weserv.nl":
                return StubResponse(status: 400, headers: ["Content-Type": "text/plain"], body: Data(repeating: 0x78, count: 73))
            case "www.alicesw.homes":
                // 非标准 MIME：CoverStore 必须靠文件头放行 JPEG。
                return StubResponse(status: 200, headers: ["Content-Type": "application/octet-stream"], body: jpeg)
            default:
                return StubResponse(status: 404, headers: [:], body: Data())
            }
        }
        let headers = [
            "Authorization": "Bearer secret",
            "Cookie": "sid=1",
            "Referer": "https://www.alicesw.homes/",
            "User-Agent": "Mozilla"
        ]
        let path = await store.cacheCoverIfNeeded(remoteURLString: Self.proxyURL, requestHeaders: headers)
        let storedPath = try #require(path)
        #expect(try Data(contentsOf: URL(fileURLWithPath: storedPath)) == jpeg)

        let requests = StubURLProtocol.requests()
        #expect(requests.count == 2)
        #expect(requests[0].url.host == "images.weserv.nl")
        #expect(StubURLProtocol.header("Authorization", in: requests[0].headers) == nil)
        #expect(StubURLProtocol.header("Cookie", in: requests[0].headers) == nil)
        #expect(StubURLProtocol.header("Referer", in: requests[0].headers) == nil)
        #expect(StubURLProtocol.header("User-Agent", in: requests[0].headers) == "Mozilla")

        #expect(requests[1].url.host == "www.alicesw.homes")
        #expect(StubURLProtocol.header("Authorization", in: requests[1].headers) == "Bearer secret")
        #expect(StubURLProtocol.header("Referer", in: requests[1].headers) == "https://www.alicesw.homes/")

        // 缓存键仍是原始代理 URL；直连地址不单独占缓存键；第二次直接命中缓存不再发请求。
        #expect(await store.cachedPath(forRemoteURL: Self.proxyURL) == storedPath)
        #expect(await store.cachedPath(forRemoteURL: Self.directURL) == nil)
        let cached = await store.cacheCoverIfNeeded(remoteURLString: Self.proxyURL, requestHeaders: headers)
        #expect(cached == storedPath)
        #expect(StubURLProtocol.requests().count == 2)
    }

    @Test func nonStandardMIMEPngIsAcceptedAndHTMLBodyIsRejected() async throws {
        let (store, dir) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = Self.png
        StubURLProtocol.reset { request in
            if request.url?.path.hasSuffix("ok") == true {
                return StubResponse(status: 200, headers: ["Content-Type": "binary/octet-stream"], body: png)
            }
            return StubResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data("<html>403</html>".utf8))
        }
        let okURL = "https://cdn.example.test/cover-ok"
        let okPath = await store.cacheCoverIfNeeded(remoteURLString: okURL)
        let storedPath = try #require(okPath)
        #expect(try Data(contentsOf: URL(fileURLWithPath: storedPath)) == png)

        let badURL = "https://cdn.example.test/cover-bad"
        let badPath = await store.cacheCoverIfNeeded(remoteURLString: badURL)
        #expect(badPath == nil)
        #expect(await store.cachedPath(forRemoteURL: badURL) == nil)
    }

    @Test func proxyAndDirectBothFailingReturnsNilAndCachesFailureTTL() async throws {
        let (store, dir) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        StubURLProtocol.reset { request in
            if request.url?.host == "images.weserv.nl" {
                return StubResponse(status: 400, headers: ["Content-Type": "text/plain"], body: Data(repeating: 0x78, count: 73))
            }
            return StubResponse(status: 500, headers: ["Content-Type": "text/plain"], body: Data("error".utf8))
        }
        let path = await store.cacheCoverIfNeeded(remoteURLString: Self.proxyURL)
        #expect(path == nil)
        #expect(StubURLProtocol.requests().count == 2)
        #expect(await store.cachedPath(forRemoteURL: Self.proxyURL) == nil)

        // 失败 TTL 内不再重试网络。
        let again = await store.cacheCoverIfNeeded(remoteURLString: Self.proxyURL)
        #expect(again == nil)
        #expect(StubURLProtocol.requests().count == 2)
    }

    @Test func cancelledDownloadReturnsNilWithoutCaching() async throws {
        let (store, dir) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        StubURLProtocol.reset { _ in
            StubResponse(
                status: 200,
                headers: ["Content-Type": "image/jpeg"],
                body: Self.jpeg,
                delay: 1.0
            )
        }
        let download = Task { await store.cacheCoverIfNeeded(remoteURLString: Self.directURL) }
        try await Task.sleep(nanoseconds: 60_000_000)
        download.cancel()
        let result = await download.value
        #expect(result == nil)
        #expect(await store.cachedPath(forRemoteURL: Self.directURL) == nil)
    }

    @Test func cancellingOneWaiterDoesNotFailSharedDownload() async throws {
        let (store, dir) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let jpeg = Self.jpeg
        StubURLProtocol.reset { _ in
            StubResponse(
                status: 200,
                headers: ["Content-Type": "image/jpeg"],
                body: jpeg,
                delay: 0.6
            )
        }
        let a = Task { await store.cacheCoverIfNeeded(remoteURLString: Self.directURL) }
        try await Task.sleep(nanoseconds: 80_000_000)
        let b = Task { await store.cacheCoverIfNeeded(remoteURLString: Self.directURL) }
        try await Task.sleep(nanoseconds: 80_000_000)
        // B 取消只移除 B 自己，不能取消 A 仍在等待的共享下载。
        b.cancel()
        let bResult = await b.value
        #expect(bResult == nil)
        let aResult = await a.value
        let storedPath = try #require(aResult)
        #expect(try Data(contentsOf: URL(fileURLWithPath: storedPath)) == jpeg)
        #expect(await store.cachedPath(forRemoteURL: Self.directURL) == storedPath)
        #expect(StubURLProtocol.requests().count == 1)

        // 第三次调用直接命中缓存，不再发起请求。
        let cached = await store.cacheCoverIfNeeded(remoteURLString: Self.directURL)
        #expect(cached == storedPath)
        #expect(StubURLProtocol.requests().count == 1)
    }

    @Test func cancellingAllWaitersCancelsSharedDownloadWithoutFailureTTL() async throws {
        let (store, dir) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let jpeg = Self.jpeg
        StubURLProtocol.reset { _ in
            StubResponse(
                status: 200,
                headers: ["Content-Type": "image/jpeg"],
                body: jpeg,
                delay: 0.6
            )
        }
        let a = Task { await store.cacheCoverIfNeeded(remoteURLString: Self.directURL) }
        // 先等请求真的进入 URLProtocol 再取消：若请求还没 startLoading 就被取消，
        // 它可能在后面的 reset 之后才补记一条，重试后的请求数会被误算成 2。
        var waitTicks = 0
        while StubURLProtocol.requests().isEmpty && waitTicks < 100 {
            try await Task.sleep(nanoseconds: 10_000_000)
            waitTicks += 1
        }
        #expect(StubURLProtocol.requests().count == 1)
        a.cancel()
        #expect(await a.value == nil)
        #expect(await store.cachedPath(forRemoteURL: Self.directURL) == nil)

        // 取消不计入失败 TTL：下一次调用立即重新发起并成功。
        StubURLProtocol.reset { _ in
            StubResponse(status: 200, headers: ["Content-Type": "image/jpeg"], body: jpeg)
        }
        let retried = await store.cacheCoverIfNeeded(remoteURLString: Self.directURL)
        #expect(retried != nil)
        #expect(StubURLProtocol.requests().count == 1)
    }

    @Test func directImageURLResolvesProxyTargetAndRejectsNonProxy() {
        #expect(CoverRequestReference.directImageURL(from: Self.proxyURL) == Self.directURL)
        #expect(
            CoverRequestReference.directImageURL(from: "https://wsrv.nl/?url=https%3A%2F%2Fwww.alicesw.homes%2Fapi%2Fv1%2Fmedia%2Fabc&w=400")
                == Self.directURL
        )
        #expect(CoverRequestReference.directImageURL(from: "https://example.com/a.jpg") == nil)
        #expect(CoverRequestReference.directImageURL(from: "https://images.weserv.nl/?w=400") == nil)
        #expect(CoverRequestReference.directImageURL(from: "https://images.weserv.nl/?url=javascript%3Aalert(1)") == nil)
    }
    @Test func oversizedDownloadIsRejectedAndNegativeCached() async throws {
        let (store, dir) = makeStore(maxDownloadBytes: 64)
        defer { try? FileManager.default.removeItem(at: dir) }
        let big = Self.jpeg + Data(count: 256)
        StubURLProtocol.reset { _ in
            StubResponse(status: 200, headers: ["Content-Type": "image/jpeg"], body: big)
        }
        let path = await store.cacheCoverIfNeeded(remoteURLString: Self.directURL)
        #expect(path == nil, "超体积上限拒绝落盘")
        #expect(await store.cachedPath(forRemoteURL: Self.directURL) == nil)
        #expect(await store.cacheFileCount() == 0)
        // 永久失败负缓存：TTL 内不重下同一大图。
        let again = await store.cacheCoverIfNeeded(remoteURLString: Self.directURL)
        #expect(again == nil)
        #expect(StubURLProtocol.requests().count == 1)
    }

    @Test func discardUndecodableDeletesFileAndBlocksRedownload() async throws {
        let (store, dir) = makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        StubURLProtocol.reset { _ in
            StubResponse(status: 200, headers: ["Content-Type": "image/jpeg"], body: Self.jpeg)
        }
        let path = try #require(await store.cacheCoverIfNeeded(remoteURLString: Self.directURL))
        await store.discardUndecodableCover(atPath: path)
        #expect(!FileManager.default.fileExists(atPath: path), "坏文件删除")
        #expect(await store.cachedPath(forRemoteURL: Self.directURL) == nil)
        // 负缓存期内不重下；非缓存目录路径永不删除。
        let again = await store.cacheCoverIfNeeded(remoteURLString: Self.directURL)
        #expect(again == nil)
        #expect(StubURLProtocol.requests().count == 1)
        let outside = dir.deletingLastPathComponent()
            .appendingPathComponent("outside-\(UUID().uuidString).jpg")
        try Self.jpeg.write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        await store.discardUndecodableCover(atPath: outside.path)
        #expect(FileManager.default.fileExists(atPath: outside.path))
    }

    @Test func pruneEvictsLeastRecentlyUsedOverDiskCap() async throws {
        let (store, dir) = makeStore(maxDiskBytes: 100)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // a 最旧且最大，b/c 较新；总量 170 > 上限 100，淘汰 a 后 70 ≤ 90 停。
        let files: [(String, Int, TimeInterval)] = [
            ("a.img", 100, -10 * 86_400), ("b.img", 60, -5 * 86_400), ("c.img", 10, -86_400)
        ]
        for (name, size, age) in files {
            let url = dir.appendingPathComponent(name)
            try Data(count: size).write(to: url)
            let date = Date().addingTimeInterval(age)
            try FileManager.default.setAttributes(
                [.modificationDate: date], ofItemAtPath: url.path)
            var values = URLResourceValues()
            values.contentAccessDate = date
            var mutableURL = url
            try? mutableURL.setResourceValues(values)
        }
        await store.pruneCacheNow()
        #expect(!FileManager.default.fileExists(
            atPath: dir.appendingPathComponent("a.img").path))
        #expect(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent("b.img").path))
        #expect(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent("c.img").path))
        #expect(await store.cacheSizeInBytes() == 70)
    }
}
