import XCTest
@testable import mtsk

private actor ParagraphHTTP: XBSHTTPLoading {
    private(set) var requests: [String] = []
    private(set) var lastRequest: RequestDescriptor?
    func load(_ request: RequestDescriptor) async throws -> LoadedResponse {
        lastRequest = request
        requests.append(request.url)
        let payload = request.url.contains("/count")
            ? #"{"data":{"data":{"0":{"count":8},"1":{"count":0},"2":{"count":4}}}}"#
            : #"{"data":{"data_list":[{"comment":{"common":{"content":{"text":"好一场春雨"},"user_info":{"base_info":{"user_name":"阿青","user_avatar":"https://reader.example/a.png"}},"create_timestamp":1700000000},"stat":{"digg_count":9,"reply_count":3}}}]}}"#
        return LoadedResponse(finalURL: request.url, statusCode: 200, headers: ["Content-Type":"application/json"],
                              rawData: Data(payload.utf8), text: payload, runtimeEngine: .http)
    }
}

private struct ParagraphWebView: XBSWebViewLoading {
    @MainActor func load(_ request: XBSWebViewRequest) async throws -> XBSWebViewResponse {
        XCTAssertEqual(request.url, "https://reader.example/view?chapter=7345678901234567890&i=1")
        XCTAssertEqual(request.options.script, "(function(){return document.title})()")
        return XBSWebViewResponse(data: Data(#"{"rows":[{"text":"网页返回"}]}"#.utf8), finalURL: request.url)
    }
}

final class XBSParagraphReviewTests: XCTestCase {
    private let chapter = XBSParagraphChapter(
        url: "https://reader.example/item/7345678901234567890.html?from=1", title: "一", index: 0,
        book: ["bookName":"书名", "author":"春秋", "bookKey":"bk"], variables: [:]
    )

    private var fields: [String: Any] {
        [
            "actionID":"chapterContent", "parserID":"DOM", "validConfig":true,
            "requestInfo":"https://reader.example/text", "content":"$.original", "responseFormatType":"json",
            "段评·计数请求":"/count?id=%@chapterId",
            "段评·计数解析":"$.data.data | @js: var o=[]; for(var k in result){ if(result[k].count>0) o.push(k); } return o.join(',');",
            "段评·请求信息":"/reviews?chapter=%@chapterId&index=%@paragraph&key=%@bookKey&text=%@paraText",
            "段评·列表":"$.data.data_list", "段评·正文":"$.comment.common.content.text",
            "段评·昵称":"$.comment.common.user_info.base_info.user_name",
            "段评·头像":"$.comment.common.user_info.base_info.user_avatar",
            "段评·时间":"$.comment.common.create_timestamp", "段评·点赞数":"$.comment.stat.digg_count",
            "段评·回复数":"$.comment.stat.reply_count"
        ]
    }

    private func fixture(_ rules: [String: Any], type: String = "text") throws -> (XBSSource, NormalizedBookSource) {
        let object: [String: Any] = [
            "sourceName":"离线段评", "sourceUrl":"https://reader.example", "sourceType":type, "chapterContent":rules
        ]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        let source = try XCTUnwrap(XBSSource(rawJSON: json))
        let book = try LegadoSourceAdapter.decodeBookSource(from: XBSImportCompatibility.decodableCopy(of: object))
        return (source, SourceNormalizer().normalize(alias: "paragraph-fixture", source: book))
    }

    private func mediaChapter(_ type: String, maxPages: Int = 1, script: String) async throws -> ChapterContentModel {
        let (source, normalized) = try fixture([
            "actionID":"chapterContent", "parserID":"DOM", "validConfig":true,
            "requestInfo":"@js: return {response:{ok:true}};", "JSParser":script
        ], type: type)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let kernel = XBSKernelService(transport: XBSTransport(loader: ParagraphHTTP(),
            cache: XBSResponseCache(directory: root)), fileRoot: root)
        return try await kernel.chapterContent(source: source, normalized: normalized, inputURL: chapter.url,
            chapterTitle: chapter.title, maxPageCount: maxPages, book: chapter.book, chapterVariables: [:]).0
    }

    func testAudioParserReturnsDirectURLWithHeaders() async throws {
        let chapter = try await mediaChapter("audio", script: #"""
        return {url:"https://media.example/a.mp3?x=a%2Fb&y=3",httpHeaders:{Referer:"https://reader.example/"}};
        """#)
        let stream = try AudioBookPlayerViewModel.audioStream(from: chapter, chapterURL: "https://reader.example/c")
        XCTAssertTrue(SourceChapterResponse.isReadable(chapter, chapterURL: "https://reader.example/c", expectedKind: "audio"))
        XCTAssertEqual(stream.url.absoluteString, "https://media.example/a.mp3?x=a%2Fb&y=3")
        XCTAssertEqual(stream.headers["Referer"], "https://reader.example/")
    }

    func testVideoContentObjectAndProbeAgreeWithoutAcceptingInvalidSchemes() async throws {
        let content = try await mediaChapter("video", script: #"""
        return {content:{url:"https://media.example/s.m3u8",headers:{"User-Agent":"app"}}};
        """#)
        let stream = try ResolveVideoStreamUseCase.stream(content: content.rawContent, baseURL: chapter.url,
            sourceHeaders: [:], syntax: .nativeXBS, cookies: { _ in [] })
        XCTAssertEqual(stream.headers["User-Agent"], "app")
        XCTAssertTrue(SourceChapterResponse.isReadable(content, chapterURL: chapter.url, expectedKind: "video"))
        for raw in [#"{"url":"javascript:void(0)"}"#, "file:///invalid", "请先登录"] {
            let invalid = ChapterContentModel(sourceID: "test", title: nil, rawContent: raw, cleanContent: raw,
                nextPageUrl: nil, finalURL: nil)
            XCTAssertFalse(SourceChapterResponse.isReadable(invalid, chapterURL: chapter.url, expectedKind: "video"))
        }
    }

    func testComicParserReturnsArrayAndPreservesMissingPage() async throws {
        let chapter = try await mediaChapter("comic", script: #"""
        return ["https://media.example/a.png", "", "https://media.example/b.png"];
        """#)
        XCTAssertEqual(chapter.rawContent, XBSKernelService.comicManifestMarker
            + "<img src='https://media.example/a.png'>\n<img src='about:blank#xbs-comic-unavailable'>\n<img src='https://media.example/b.png'>")
    }

    func testComicParserKeepsLastPlainPageAndHeaderOverrides() async throws {
        let chapter = try await mediaChapter("comic", maxPages: 2, script: #"""
        if (params.pageIndex == 1) return {autoRequestMore:true, more:true,
          httpHeaders:{Referer:"group"},urls:[{url:"https://a.example/1",headers:{referer:"image"}}]};
        return "https://b.example/2";
        """#)
        XCTAssertTrue(chapter.rawContent.contains("https://a.example/1"))
        XCTAssertTrue(chapter.rawContent.contains(#""referer":"image""#))
        XCTAssertFalse(chapter.rawContent.contains("group"))
        XCTAssertTrue(chapter.rawContent.hasSuffix("<img src='https://b.example/2'>"))
    }

    func testComicHeadersStayWithTheirOwnPageGroup() {
        let lines = #"""
        {"urls":["https://a.example/1"],"httpHeaders":{"Referer":"one"}}
        {"url":"https://b.example/2","httpHeaders":{"Referer":"two"}}
        {"url":"https://c.example/3"}
        """#
        let images = XBSMediaContent.comicImages(from: lines, host: "", syntax: .nativeXBS)
        XCTAssertEqual(images.map { $0.headers["Referer"] }, ["one", "two", nil])
    }

    func testParagraphCountsAcceptDirectMapFromParser() async throws {
        var config = fields
        config["段评·计数请求"] = "@js: return {response:{ok:true}};"
        config["JSParser"] = #"return {"0":3,"1":0,"7":12};"#
        let (source, normalized) = try fixture(config)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let kernel = XBSKernelService(transport: XBSTransport(loader: ParagraphHTTP(),
            cache: XBSResponseCache(directory: root)), fileRoot: root)
        let counts = try await kernel.paragraphCounts(source: source, normalized: normalized, chapter: chapter)
        XCTAssertEqual(counts, [.init(index: 0, count: 3), .init(index: 7, count: 12)])
    }

    func testCountAndListCanReturnArraysFromParser() async throws {
        var config = fields
        config["段评·计数请求"] = "@js: return {response:{ok:true}};"
        config["段评·请求信息"] = "@js: return {response:{ok:true}};"
        config["JSParser"] = #"""
        if (config.actionID === "paraCount") return [{index:0,count:2},{index:1,count:0}];
        return [{content:"第一段的评论",fromUserName:"读者"}];
        """#
        let (source, normalized) = try fixture(config)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let kernel = XBSKernelService(transport: XBSTransport(loader: ParagraphHTTP(),
            cache: XBSResponseCache(directory: root)), fileRoot: root)
        let counts = try await kernel.paragraphCounts(source: source, normalized: normalized, chapter: chapter)
        XCTAssertEqual(counts, [.init(index: 0, count: 2)])
        let list = try await kernel.paragraphReviews(source: source, normalized: normalized, chapter: chapter,
                                                      index: 0, text: "第一段")
        XCTAssertEqual(list.first?.detail, "第一段的评论")
    }

    func testCountThenOneListFetchUsingDocumentedJSONPaths() async throws {
        let (source, normalized) = try fixture(fields)
        let loader = ParagraphHTTP()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let kernel = XBSKernelService(transport: XBSTransport(loader: loader, cache: XBSResponseCache(directory: root)), fileRoot: root)
        let indices = try await kernel.paragraphIndexes(source: source, normalized: normalized, chapter: chapter)
        XCTAssertEqual(indices, [0, 2])
        let counts = await loader.requests
        XCTAssertEqual(counts, ["https://reader.example/count?id=7345678901234567890"])
        let items = try await kernel.paragraphReviews(source: source, normalized: normalized, chapter: chapter,
                                                     index: 2, text: "甲&乙=1#?")
        let requests = await loader.requests
        XCTAssertEqual(requests.count, 2)
        let url = try XCTUnwrap(URLComponents(string: XCTUnwrap(requests.last)))
        XCTAssertEqual(url.path, "/reviews")
        XCTAssertEqual(url.queryItems?.map(\.value), ["7345678901234567890", "2", "bk", "甲&乙=1#?"])
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(item.detail, "好一场春雨")
        XCTAssertEqual(item.author, "阿青")
        XCTAssertEqual(item.avatar, "https://reader.example/a.png")
        XCTAssertEqual(item.time, "1700000000")
        XCTAssertEqual(item.score, "9")
        XCTAssertEqual(item.replyCount, "3")
        XCTAssertEqual(source.action(.chapterContent)?.rule("content"), "$.original")
        XCTAssertNil(source.action(.shupingList))
    }

    func testPOSTUsesCachedBookKeyAndLeavesURLAndBodyIntact() async throws {
        var config = fields
        config["段评·计数请求"] = #"""
        @js: return {url:'%@sourceUrl/count', method:'POST', httpHeaders:{'Content-Type':'application/json'},
            body: JSON.stringify({book:'%@bookKey', name:'%@bookName', author:'%@bookAuthor',
                                  chapter:'%@chapterName', position:'%@chapterIndex', id:'%@chapterId'})};
        """#
        let (source, normalized) = try fixture(config)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = ParagraphHTTP()
        let store = XBSBookInfoStore(directory: root)
        let url = "https://reader.example/book/7"
        store.remember(["bookKey": "bk-7"], alias: normalized.alias, detailURL: url)
        let kernel = XBSKernelService(transport: XBSTransport(loader: loader, cache: XBSResponseCache(directory: root)),
                                      bookInfo: store, fileRoot: root)
        let input = XBSParagraphChapter(url: chapter.url, title: "夏至", index: 4,
                                        book: ["bookUrl":url, "name":"夏天", "author":"李'白"], variables: [:])
        let indexes = try await kernel.paragraphIndexes(source: source, normalized: normalized, chapter: input)
        XCTAssertEqual(indexes, [0, 2])
        let sent = await loader.lastRequest
        let request = try XCTUnwrap(sent)
        XCTAssertEqual(request.url, "https://reader.example/count")
        XCTAssertEqual(request.method, .post)
        let body = try XCTUnwrap(request.bodyData)
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: body),
                       ["book":"bk-7", "name":"夏天", "author":"李'白", "chapter":"夏至",
                        "position":"4", "id":"7345678901234567890"])
    }

    func testCatalogIdentitySurvivesOpaqueAndSyntheticChapterURLs() throws {
        let (source, _) = try fixture(fields)
        let rules = try XCTUnwrap(source.paragraphRules)
        for (url, item, expected) in [
            ("https://reader.example/read/opaque", ["chapterId": "0052", "id": "row"], "0052"),
            ("xbs-chapter://abc123456/def987654", ["cid": "0078"], "0078"),
            ("opaque", ["id": "0045"], "0045")
        ] {
            let entry = XBSParagraphChapter(url: url, title: "夏至", index: 0, book: [:],
                                            variables: XBSKernelService.chapterVariables(item))
            let (config, params) = rules.action(source: source, chapter: entry, bookKey: "", index: nil, text: "")
            XCTAssertEqual(config.requestInfo, "/count?id=" + expected)
            XCTAssertEqual(params.dictionary["result"] as? String, expected)
            XCTAssertEqual(params.queryInfo["chapterId"] as? String, expected)
            XCTAssertEqual(params.queryInfo["id"] as? String, item["id"] ?? expected)
            XCTAssertEqual(params.queryInfo["url"] as? String, url)
        }
        XCTAssertEqual(XBSParagraphChapter.identifier("xbs-chapter://abc123456/def987654"), "")
        XCTAssertEqual(XBSParagraphChapter.identifier(#"{"chapterId":false,"id":"007"}"#), "007")
    }

    func testExplicitGETDoesNotReplayChapterPOSTBody() async throws {
        var config = fields
        config["moreKeys"] = ["POST": true, "httpParams": ["chapter":"only"]]
        config["段评·计数请求"] = "@js: return {url:'/count', method:'GET'};"
        let (source, normalized) = try fixture(config)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = ParagraphHTTP()
        let kernel = XBSKernelService(transport: XBSTransport(loader: loader, cache: XBSResponseCache(directory: root)), fileRoot: root)
        let indexes = try await kernel.paragraphIndexes(source: source, normalized: normalized, chapter: chapter)
        XCTAssertEqual(indexes, [0, 2])
        let sent = await loader.lastRequest
        let request = try XCTUnwrap(sent)
        XCTAssertEqual(request.method, .get)
        XCTAssertEqual(request.url, "https://reader.example/count")
        XCTAssertNil(request.bodyData)
    }

    func testMalformedRowsDoNotMasqueradeAsEmptyComments() async throws {
        var config = fields
        config["段评·请求信息"] = "@js: return {response:{data:{data_list:[{unexpected:'shape'}]}}};"
        let (source, normalized) = try fixture(config)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let kernel = XBSKernelService(transport: XBSTransport(loader: ParagraphHTTP(), cache: XBSResponseCache(directory: root)), fileRoot: root)
        do {
            _ = try await kernel.paragraphReviews(source: source, normalized: normalized, chapter: chapter, index: 0, text: "甲")
            XCTFail("有原始记录但没有可显示的评论时应可重试")
        } catch XBSActionError.invalidResponse {
            // 评论接口的字段可能已经更新。
        }
    }

    func testChapterIDAndInvalidIndexes() {
        XCTAssertEqual(XBSParagraphChapter.identifier("0027"), "0027")
        XCTAssertEqual(XBSParagraphChapter.identifier(#"{"chapterId":"12345678901234567890","id":"3"}"#), "12345678901234567890")
        XCTAssertEqual(XBSParagraphChapter.identifier(#"{"id":42}"#), "42")
        XCTAssertEqual(XBSParagraphChapter.identifier("/123456/999999.html?t=1"), "999999")
        XCTAssertEqual(XBSParagraphChapter.identifier("/abc?id=0000012345"), "0000012345")
        XCTAssertEqual(XBSParagraphChapter.identifier("/abc/123"), "")
        XCTAssertEqual(XBSParagraphChapter.indexes(" 0,0,1, -1, 3, 3.5,invalid,92233720368547758080"), [0,1,3])
    }

    func testEnglishKeysAndWebViewRequest() async throws {
        let (source, normalized) = try fixture([
            "responseFormatType": "json", "parserID":"DOM", "validConfig":true, "content":"$.body",
            "moreKeys":[
                "paraCountRequest":"/count",
                "paraCountParser":"$.index",
                "paraRequestInfo":#"""
                @js: return {url:config.host + '/view?chapter=%@chapterId&i=%@paragraph', webView:1,
                             webViewJs:'(function(){return document.title})()', cacheTime:0};
                """#,
                "paraList":"$.rows", "paraContent":"$.text"
            ]
        ])
        let loader = ParagraphHTTP()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = XBSTransport(loader: loader, cache: XBSResponseCache(directory: root), webView: ParagraphWebView())
        let kernel = XBSKernelService(transport: transport, fileRoot: root)
        let result = try await kernel.paragraphReviews(source: source, normalized: normalized, chapter: chapter, index: 1, text: "乙")
        XCTAssertEqual(result.first?.detail, "网页返回")
        let sent = await loader.requests
        XCTAssertTrue(sent.isEmpty)
    }

    func testMissingRulesAndOtherSourceTypesDoNotOptIn() throws {
        var incomplete = fields
        incomplete.removeValue(forKey: "段评·计数解析")
        XCTAssertNil(try fixture(incomplete).0.paragraphRules)
        var disabled = fields
        disabled.removeValue(forKey: "validConfig")
        XCTAssertNil(try fixture(disabled).0.paragraphRules)
        XCTAssertNil(try fixture(fields, type: "comic").0.paragraphRules)
        XCTAssertNil(try fixture(["content":"body"]).0.paragraphRules)
    }

    func testActionSwitchInJSParserAndEscaping() async throws {
        var config = fields
        config["段评·计数请求"] = #"@js: return {response:{data:{data:{"0":{count:2}}}}};"#
        config["段评·请求信息"] = #"""
        @js:
        var text = '%@paraText';
        if (String(params.result) !== '7345678901234567890' || '%@paragraph' !== '0') throw Error('params');
        if (params.queryInfo.url.indexOf('item/') < 0 || config.host !== 'https://reader.example') throw Error('chapter');
        return {response:{rawText:text}};
        """#
        config["JSParser"] = #"""
        if(config.actionID==='paraCount') return result.content;
        if(config.actionID==='shupingList') return {success:true,more:false,list:[{content:result.rawText,fromUserName:'乙'}]};
        throw Error('normal chapter parser should not run');
        """#
        let (source, normalized) = try fixture(config)
        let loader = ParagraphHTTP()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let kernel = XBSKernelService(transport: XBSTransport(loader: loader, cache: XBSResponseCache(directory: root)), fileRoot: root)
        let indexes = try await kernel.paragraphIndexes(source: source, normalized: normalized, chapter: chapter)
        XCTAssertEqual(indexes, [0])
        let text = "O'Reilly \"读书\" \\ %@bookName " + String(repeating: "文", count: 4500)
        let result = try await kernel.paragraphReviews(source: source, normalized: normalized, chapter: chapter,
                                                       index: 0, text: text)
        XCTAssertEqual(result.first?.detail, text)
        XCTAssertEqual(result.first?.author, "乙")
        let sent = await loader.requests
        XCTAssertTrue(sent.isEmpty)
    }

    func testIndexingKeepsOffsetsAcrossBlankLinesAndRepeatedText() throws {
        let text = "\n　春🌧️ \r\n\n\t\n春🌧️\n第三段\n"
        let marks = ReaderParagraphMark.make(in: text, indexes: [0,1,99])
        XCTAssertEqual(marks.map(\.index), [0,1])
        XCTAssertEqual(marks.map(\.text), ["春🌧️", "春🌧️"])
        let ns = text as NSString
        XCTAssertEqual(marks.first?.end, NSMaxRange(ns.range(of: "春🌧️")))
        XCTAssertEqual(marks.last?.end, NSMaxRange(ns.range(of: "春🌧️", options: .backwards)))
        XCTAssertTrue(ReaderParagraphMark.make(in: text, indexes: []).isEmpty)
    }

    @MainActor
    func testPageBoundaryExcludesMarkersForAdjacentPages() {
        let marks = ReaderParagraphMark.make(in: "甲\n乙\n丙", indexes: [0,1,2])
        let layer = ReaderParagraphLayer(chapterID: "chapter", sourceID: "source", marks: marks) { _ in }
        XCTAssertEqual(layer.visible(in: NSRange(location: 0, length: 1)).map(\.index), [0])
        XCTAssertEqual(layer.visible(in: NSRange(location: 1, length: 3)).map(\.index), [1])
        XCTAssertEqual(layer.visible(in: NSRange(location: 4, length: 1)).map(\.index), [2])
        XCTAssertTrue(layer.visible(in: NSRange(location: 0, length: 0)).isEmpty)
    }

    func testEmptyListIsNotAnErrorAndMissingRulesDoNotRequest() async throws {
        let loader = ParagraphHTTP()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let kernel = XBSKernelService(transport: XBSTransport(loader: loader, cache: XBSResponseCache(directory: root)), fileRoot: root)
        let (plain, base) = try fixture(["content":"body"])
        let noCount = try await kernel.paragraphIndexes(source: plain, normalized: base, chapter: chapter)
        XCTAssertTrue(noCount.isEmpty)
        var config = fields
        config["段评·请求信息"] = "@js: return {response:{data:{data_list:[]}}};"
        let (source, normalized) = try fixture(config)
        let items = try await kernel.paragraphReviews(source: source, normalized: normalized, chapter: chapter, index: 0, text: "甲")
        XCTAssertTrue(items.isEmpty)
        let sent = await loader.requests
        XCTAssertTrue(sent.isEmpty)
    }

    func testParagraphCountsRecoveredFromRawCountResponse() async throws {
        let (source, normalized) = try fixture(fields)
        let loader = ParagraphHTTP()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let kernel = XBSKernelService(transport: XBSTransport(loader: loader, cache: XBSResponseCache(directory: root)), fileRoot: root)
        let counts = try await kernel.paragraphCounts(source: source, normalized: normalized, chapter: chapter)
        XCTAssertEqual(counts, [XBSParagraphChapter.Count(index: 0, count: 8),
                                XBSParagraphChapter.Count(index: 2, count: 4)])
        let indexes = try await kernel.paragraphIndexes(source: source, normalized: normalized, chapter: chapter)
        XCTAssertEqual(indexes, [0, 2])
    }

    func testParagraphCountsFromExplicitRuleOutput() async throws {
        var config = fields
        config["段评·计数解析"] = "$.indices"
        config["段评·计数请求"] = "@js: return {response:{indices:'0:8,2:4,3:0'}};"
        let (source, normalized) = try fixture(config)
        let loader = ParagraphHTTP()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let kernel = XBSKernelService(transport: XBSTransport(loader: loader, cache: XBSResponseCache(directory: root)), fileRoot: root)
        let counts = try await kernel.paragraphCounts(source: source, normalized: normalized, chapter: chapter)
        XCTAssertEqual(counts, [XBSParagraphChapter.Count(index: 0, count: 8),
                                XBSParagraphChapter.Count(index: 2, count: 4)])
        XCTAssertEqual(XBSParagraphChapter.entries("{\"0\":3,\"2\":{\"count\":12}}"),
                       [XBSParagraphChapter.Count(index: 0, count: 3),
                        XBSParagraphChapter.Count(index: 2, count: 12)])
    }

    func testCountTokensIgnoreMissingIndexesAndKeepOneCountPerParagraph() {
        XCTAssertTrue(XBSParagraphChapter.entries(" ,=,:,=7,:3,  ").isEmpty)
        let items = XBSParagraphChapter.entries("2,0:4,2=7,0:9,0,0:1,4:0")
        XCTAssertEqual(items, [.init(index: 2, count: 7), .init(index: 0, count: 9)])
    }

    func testDuplicateJSONParagraphCountsAreSafeForReaderLookup() {
        let items = XBSParagraphChapter.entries(#"[1,{"index":1,"count":2},{"para":1,"num":8},3,3]"#)
        XCTAssertEqual(items, [.init(index: 1, count: 8), .init(index: 3, count: nil)])
        XCTAssertEqual(XBSParagraphChapter.entries(#"{"01":3,"1":4}"#), [.init(index: 1, count: 4)])
    }

    func testReaderParagraphMarkCarriesCounts() {
        let marks = ReaderParagraphMark.make(in: "甲\n乙\n丙", indexes: [0, 1, 2], counts: [0: 8, 2: 1200])
        XCTAssertEqual(marks.map(\.count), [8, nil, 1200])
    }

    func testParagraphPrefetchOnlyVisibleAndNextChapter() {
        // 连续阅读到第 10 章：只查可见章与下一章，不预查上一章和打开时的首章。
        XCTAssertEqual(
            ReaderParagraphPrefetchPolicy.targetChapterIndexes(
                visibleIndex: 10, currentIndex: 4, candidateIndexes: [3, 4, 5, 9, 10, 11]),
            [10, 11])
        // 下一可读章跳过卷下标。
        XCTAssertEqual(
            ReaderParagraphPrefetchPolicy.targetChapterIndexes(
                visibleIndex: 10, currentIndex: 10, candidateIndexes: [9, 10, 12]),
            [10, 12])
        // 目录跳章后可见状态还没更新：以当前章为准。
        XCTAssertEqual(
            ReaderParagraphPrefetchPolicy.targetChapterIndexes(
                visibleIndex: 10, currentIndex: 20, candidateIndexes: [19, 20, 21]),
            [20, 21])
        // 最后一章只有可见章。
        XCTAssertEqual(
            ReaderParagraphPrefetchPolicy.targetChapterIndexes(
                visibleIndex: 21, currentIndex: 4, candidateIndexes: [20, 21]),
            [21])
    }

    func testParagraphCacheKeepsRecentEightChapters() {
        let order = (1...8).map { "ch-\($0)" }
        let updated = ReaderParagraphPrefetchPolicy.updatedOrder(
            order, touching: ["ch-9", "ch-10"], keeping: ["ch-9", "ch-10"])
        XCTAssertEqual(updated, ["ch-3", "ch-4", "ch-5", "ch-6", "ch-7", "ch-8", "ch-9", "ch-10"])
        // 翻回旧章刷新其最近使用顺序，不被淘汰。
        let revisited = ReaderParagraphPrefetchPolicy.updatedOrder(
            updated, touching: ["ch-3", "ch-4"], keeping: ["ch-3", "ch-4"])
        XCTAssertEqual(revisited, ["ch-5", "ch-6", "ch-7", "ch-8", "ch-9", "ch-10", "ch-3", "ch-4"])
    }

    func testCommentBubbleCapsAt99Plus() {
        let big = ReaderInlineMedia.attachments(in: "<comment count=\"108891\" onpress=\"x\">").first
        XCTAssertEqual(big?.commentCount, "99+")
        let small = ReaderInlineMedia.attachments(in: "<comment count=\"42\" onpress=\"x\">").first
        XCTAssertEqual(small?.commentCount, "42")
    }

    func testParagraphRepliesLoadWhenReplyRulesConfigured() async throws {
        var config = fields
        config["段评·编号"] = "$.id"
        config["段评·回复请求"] = "/replies?chapter=%@chapterId&index=%@paragraph&review=%@reviewId"
        config["段评·回复列表"] = "$.data.data_list"
        config["段评·回复正文"] = "$.comment.common.content.text"
        config["段评·回复昵称"] = "$.comment.common.user_info.base_info.user_name"
        let (source, normalized) = try fixture(config)
        XCTAssertTrue(source.paragraphRules?.hasReplyRules == true)
        let loader = ParagraphHTTP()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let kernel = XBSKernelService(transport: XBSTransport(loader: loader, cache: XBSResponseCache(directory: root)), fileRoot: root)
        let review = XBSReview(id: "r-42", title: nil, detail: "段评正文", author: "甲", avatar: nil,
                               time: nil, score: nil, replyCount: "1")
        let replies = try await kernel.paragraphReplies(source: source, normalized: normalized,
                                                       chapter: chapter, index: 2, text: "甲&乙=1#?", review: review)
        XCTAssertEqual(replies.count, 1)
        XCTAssertEqual(replies.first?.detail, "好一场春雨")
        let sent = await loader.requests
        XCTAssertEqual(sent.last, "https://reader.example/replies?chapter=7345678901234567890&index=2&review=r-42")
    }

    @MainActor
    private func waitForReplyLoader(_ loader: ReaderParagraphReplyLoader, timeout: UInt64 = 1_000_000_000) async {
        let deadline = Date().addingTimeInterval(TimeInterval(timeout) / 1_000_000_000)
        while Date() < deadline {
            if !loader.isLoading { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @MainActor
    func testReplyLoaderRetryAfterFailureKeepsExpandedAndRefetches() async throws {
        var config = fields
        config["段评·编号"] = "$.id"
        config["段评·回复请求"] = "/replies?review=%@reviewId"
        config["段评·回复列表"] = "$.data.data_list"
        config["段评·回复正文"] = "$.comment.common.content.text"
        let (source, normalized) = try fixture(config)
        let loader = ReplyToggleHTTP()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let kernel = XBSKernelService(transport: XBSTransport(loader: loader, cache: XBSResponseCache(directory: root)), fileRoot: root)
        let context = XBSCommunityContext(source: source, normalized: normalized, kernel: kernel)
        let review = XBSReview(id: "r-42", title: nil, detail: "段评正文", author: "甲", avatar: nil,
                               time: nil, score: nil, replyCount: "2")
        let mark = ReaderParagraphMark(index: 2, end: 3, text: "甲", count: 9)
        let state = ReaderParagraphReplyLoader()

        await loader.setFailNext(true)
        state.toggle(review, context: context, chapter: chapter, mark: mark)
        await waitForReplyLoader(state)
        XCTAssertTrue(state.isExpanded(review))
        XCTAssertTrue(state.failed)
        XCTAssertNil(state.replies)
        XCTAssertEqual(state.requestCount, 1)

        state.retry(review, context: context, chapter: chapter, mark: mark)
        await waitForReplyLoader(state)
        XCTAssertTrue(state.isExpanded(review))
        XCTAssertFalse(state.failed)
        XCTAssertEqual(state.replies?.count, 1)
        XCTAssertEqual(state.replies?.first?.detail, "回复2")
        XCTAssertEqual(state.requestCount, 2)
    }

    @MainActor
    func testReplyLoaderGenerationBlocksStaleResults() async throws {
        var config = fields
        config["段评·编号"] = "$.id"
        config["段评·回复请求"] = "/replies?review=%@reviewId"
        config["段评·回复列表"] = "$.data.data_list"
        config["段评·回复正文"] = "$.comment.common.content.text"
        let (source, normalized) = try fixture(config)
        let loader = ReplyToggleHTTP()
        await loader.setHoldFirst(true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let kernel = XBSKernelService(transport: XBSTransport(loader: loader, cache: XBSResponseCache(directory: root)), fileRoot: root)
        let context = XBSCommunityContext(source: source, normalized: normalized, kernel: kernel)
        let review = XBSReview(id: "r-42", title: nil, detail: "段评正文", author: "甲", avatar: nil,
                               time: nil, score: nil, replyCount: "2")
        let mark = ReaderParagraphMark(index: 2, end: 3, text: "甲", count: 9)
        let state = ReaderParagraphReplyLoader()

        state.toggle(review, context: context, chapter: chapter, mark: mark)
        // 等 fixture 确认第一请求已真正进入网络层，再收起/重开，确保旧结果确实在途。
        await loader.waitForFirstStart()
        state.collapse()
        state.toggle(review, context: context, chapter: chapter, mark: mark)
        await waitForReplyLoader(state)
        XCTAssertEqual(state.replies?.first?.detail, "回复2")
        let beforeRelease = await loader.requests.count
        XCTAssertEqual(beforeRelease, 2)
        XCTAssertEqual(state.requestCount, 2)

        // 释放第一请求的迟到响应，确认它被代次拦截、不覆盖新结果。
        await loader.releaseFirst()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(state.replies?.first?.detail, "回复2")
        XCTAssertTrue(state.isExpanded(review))
        let afterRelease = await loader.requests.count
        XCTAssertEqual(afterRelease, 2)
    }
}

private actor ReplyToggleHTTP: XBSHTTPLoading {
    private(set) var requests: [String] = []
    private var failNext = false
    private var holdFirst = false
    private var firstStarted = false
    private var firstStartedWaiters: [CheckedContinuation<Void, Never>] = []
    private var firstReleaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var firstReleased = false

    func setFailNext(_ value: Bool) { failNext = value }
    func setHoldFirst(_ value: Bool) { holdFirst = value }

    func waitForFirstStart() async {
        if firstStarted { return }
        await withCheckedContinuation { firstStartedWaiters.append($0) }
    }

    func releaseFirst() {
        firstReleased = true
        let waiters = firstReleaseWaiters
        firstReleaseWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    func load(_ request: RequestDescriptor) async throws -> LoadedResponse {
        let index = requests.count + 1
        requests.append(request.url)
        let shouldFail = failNext
        failNext = false
        let shouldHold = index == 1 && holdFirst
        if index == 1 {
            firstStarted = true
            let waiters = firstStartedWaiters
            firstStartedWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }
        if shouldHold, !firstReleased {
            await withCheckedContinuation { firstReleaseWaiters.append($0) }
        }
        if shouldFail {
            let data = try JSONSerialization.data(withJSONObject: ["detail": "boom"])
            return LoadedResponse(finalURL: request.url, statusCode: 500, headers: ["Content-Type": "application/json"],
                                  rawData: data, text: String(decoding: data, as: UTF8.self), runtimeEngine: .http)
        }
        let data = try JSONSerialization.data(withJSONObject: [
            "data": ["data_list": [["comment": ["common": ["content": ["text": "回复\(index)"]]]]]]
        ])
        return LoadedResponse(finalURL: request.url, statusCode: 200, headers: ["Content-Type": "application/json"],
                              rawData: data, text: String(decoding: data, as: UTF8.self), runtimeEngine: .http)
    }
}
