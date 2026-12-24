//
//  C15ComicReaderFixture.swift
//  mtsk
//
//  确定性漫画书源 fixture：本地 `data:` 网址承载全部响应与图片，
//  不依赖公网、不依赖时间戳，供 UI 测试证明
//  「书架点漫画 → 进漫画阅读器 → 图片真的渲染出来」这条链。
//
//  与 `C15ReadingFlowFixture` 的区别：
//  - `sourceType = comic`（走漫画阅读器分流）
//  - **详情页与目录页是两个不同地址**：详情规则里的 `tocUrl` 才是目录页。
//    书架路径只带 detailURL，正好用来回归「详情地址 ≠ 目录地址」那条修复。
//  - 正文提取夹具的完整 HTTPS 图片地址，DEBUG 的 UI 夹具传输从内嵌 PNG 返回图片。
//

#if DEBUG
import Foundation

enum C15ComicReaderFixture {
    static let argument = "-ui-test-comic-fixture"
    static let alias = "c15-comic-flow"
    static let sourceName = "C15 漫画闭环书源"
    static let sourceURL = "https://c15-comic-flow.example"
    static let bookTitle = "C15 确定性漫画书"
    static let author = "C15 漫画作者"
    /// 换源 E2E 用第二漫画源：同作者，书名只多一个括号注释（换源候选去掉括号注释后要求全等，
    /// 对标 Legado；以前用「…第二源」靠互相包含，那条分支已删）。
    /// 详情/目录/章节地址全部不同，换源映射走标题匹配而非 URL 命中。
    static let aliasB = "c15-comic-flow-b"
    static let sourceNameB = "C15 漫画第二书源"
    static let sourceURLB = "https://c15-comic-flow-b.example"
    static let bookTitleB = "C15 确定性漫画书（第二源）"
    /// 类型预过滤的反例：同名文字源，漫画换源候选里绝不能出现它。
    static let aliasC = "c15-text-decoy"
    static let sourceNameC = "C15 文字诱饵书源"
    static let sourceURLC = "https://c15-text-decoy.example"
    static let bookTitleC = "C15 确定性漫画书（文字版）"
    static let firstChapterTitle = "第 1 话 起点"
    static let secondChapterTitle = "第 2 话 继续"
    static let thirdChapterTitle = "第 3 话 终局"

    /// 1×1 透明 PNG：内容不重要，重要的是管线真的解出了一张图。
    private static let imageDataURL =
        "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="

    static var sourceJSON: String {
        let sources: [String: Any] = [
            alias: comicSource(
                sourceName: sourceName,
                sourceURL: sourceURL,
                bookTitle: bookTitle,
                detailURL: detailURL,
                catalogURL: chapterListURL
            ),
            aliasB: comicSource(
                sourceName: sourceNameB,
                sourceURL: sourceURLB,
                bookTitle: bookTitleB,
                detailURL: detailURLB,
                catalogURL: chapterListURLB
            ),
            aliasC: textSource()
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: sources,
            options: [.sortedKeys]
        ) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func comicSource(
        sourceName: String,
        sourceURL: String,
        bookTitle: String,
        detailURL: String,
        catalogURL: String
    ) -> [String: Any] {
        let listBody = """
        <ul>
          <li>
            <a href="\(detailURL)">\(bookTitle)</a>
            <span>\(author)</span>
          </li>
        </ul>
        """
        return [
            "sourceName": sourceName,
            "sourceUrl": sourceURL,
            "sourceType": "comic",
            "enable": 1,
            "weight": "100",
            "searchBook": action(
                actionID: "searchBook",
                requestInfo: dataURLRequestScript(mediaType: "text/html", body: listBody),
                list: "//li",
                bookName: "//a/text()",
                detailUrl: "//a/@href",
                author: "//span/text()"
            ),
            "bookDetail": action(
                actionID: "bookDetail",
                requestInfo: dynamicURLScript,
                title: "//h1/text()",
                author: "//span[@class='author']/text()",
                desc: "//div[@id='intro']/text()",
                chapterListUrl: "//a[@id='toc']/@href"
            ),
            "chapterList": action(
                actionID: "chapterList",
                requestInfo: ProcessInfo.processInfo.arguments.contains("-ui-test-parity-fixture")
                    ? parityCatalogScript(catalogURL) : tocScript,
                list: "//li",
                title: "//a/text()",
                url: "//a/@href"
            ),
            "chapterContent": action(
                actionID: "chapterContent",
                requestInfo: dynamicURLScript,
                title: "//h1/text()",
                content: "//div[@id='content']/img/@src"
            )
        ]
    }

    /// 文字诱饵源：只参与搜索，验证漫画换源的类型预过滤。
    private static func textSource() -> [String: Any] {
        let searchBody = """
        <ul>
          <li>
            <a href="\(detailURLC)">\(bookTitleC)</a>
            <span>\(author)</span>
          </li>
        </ul>
        """
        return [
            "sourceName": sourceNameC,
            "sourceUrl": sourceURLC,
            "sourceType": "text",
            "enable": 1,
            "weight": "100",
            "searchBook": action(
                actionID: "searchBook",
                requestInfo: dataURLRequestScript(mediaType: "text/html", body: searchBody),
                list: "//li",
                bookName: "//a/text()",
                detailUrl: "//a/@href",
                author: "//span/text()"
            ),
            "bookDetail": action(
                actionID: "bookDetail",
                requestInfo: dynamicURLScript,
                title: "//h1/text()",
                author: "//span[@class='author']/text()",
                desc: "//div[@id='intro']/text()",
                chapterListUrl: "//a[@id='toc']/@href"
            ),
            "chapterList": action(
                actionID: "chapterList",
                requestInfo: dynamicURLScript,
                list: "//li",
                title: "//a/text()",
                url: "//a/@href"
            ),
            "chapterContent": action(
                actionID: "chapterContent",
                requestInfo: dynamicURLScript,
                title: "//h1/text()",
                content: "//div[@id='content']"
            )
        ]
    }

    /// 香色原生内核只把 http 开头的当完整地址，`data:` 会被拼到 host 后面真的去联网（目录为空）。
    /// 脚本自己解出 data: 页面（纯 JS base64 + UTF-8），用 `{response}` 直接交给解析，不发请求。
    /// 脚本里不能出现字面量 `data:`（导入校验会拒绝）。
    private static let fixturePageFunction = #"""
    function fixturePage(b) {
      var k = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/', s = b.replace(/[^A-Za-z0-9+\/]/g, ''), o = '', i = 0;
      while (i < s.length) {
        var n = [0, 1, 2, 3].map(function (j) { return i + j < s.length ? k.indexOf(s.charAt(i + j)) : -1; });
        i += 4;
        o += String.fromCharCode((n[0] << 2) | (n[1] >> 4));
        if (n[2] >= 0) { o += String.fromCharCode(((n[1] & 15) << 4) | (n[2] >> 2)); }
        if (n[3] >= 0) { o += String.fromCharCode(((n[2] & 3) << 6) | n[3]); }
      }
      return {response: decodeURIComponent(escape(o))};
    }
    """#

    /// 香色内核的目录动作拿到的是详情页地址（`upstreamResult` 用 detailUrl）：
    /// 先解出详情页，再跟着 `#toc` 链接解出真正的目录页——目录只能从详情页的 #toc 得到，这正是夹具要守的回归点。
    private static let tocScript = """
    @js:
    \(fixturePageFunction)
    var url = typeof result === 'string' ? result : (params.queryInfo ? params.queryInfo.url : '');
    if (url.indexOf('data') === 0 && url.charAt(4) === ':') {
      var page = fixturePage(url.substring(url.indexOf(',') + 1)).response;
      var toc = page.match(/id="toc" href="data\\x3a[^,]*,([^"]+)"/);
      return toc ? fixturePage(toc[1]) : {response: page};
    }
    return url;
    """

    private static let dynamicURLScript = """
    @js:
    \(fixturePageFunction)
    var url = typeof result === 'string' ? result : (params.queryInfo ? params.queryInfo.url : '');
    if (url.indexOf('data') === 0 && url.charAt(4) === ':') { return fixturePage(url.substring(url.indexOf(',') + 1)); }
    return url;
    """

    /// 详情页：只有这里才给出真正的目录地址（`#toc`），
    /// 直接拿详情地址当 TOC 是解析不出章节的 —— 这正是回归点。
    private static var detailURL: String {
        dataURL(
            mediaType: "text/html",
            body: """
            <html>
              <h1>\(bookTitle)</h1>
              <span class="author">\(author)</span>
              <div id="intro">这是 C15 的确定性漫画简介。</div>
              <a id="toc" href="\(chapterListURL)">目录</a>
            </html>
            """
        )
    }

    private static var chapterListURL: String {
        dataURL(
            mediaType: "text/html",
            body: """
            <ul>
              <li><a href="\(firstChapterURL)">\(firstChapterTitle)</a></li>
              <li><a href="\(secondChapterURL)">\(secondChapterTitle)</a></li>
              <li><a href="\(thirdChapterURL)">\(thirdChapterTitle)</a></li>
            </ul>
            """
        )
    }

    private static var firstChapterURL: String {
        chapterPage(title: firstChapterTitle, pages: 3)
    }

    /// B 源地址链：章节标题与 A 完全一致（换源映射走标题匹配），
    /// 正文多一行注释使 data: URL 与 A 不同（排除 URL 命中）。
    private static var detailURLB: String {
        dataURL(
            mediaType: "text/html",
            body: """
            <html>
              <h1>\(bookTitleB)</h1>
              <span class="author">\(author)</span>
              <div id="intro">这是 C15 第二书源的简介。</div>
              <a id="toc" href="\(chapterListURLB)">目录</a>
            </html>
            """
        )
    }

    private static var chapterListURLB: String {
        dataURL(
            mediaType: "text/html",
            body: """
            <ul>
              <li><a href="\(firstChapterURLB)">\(firstChapterTitle)</a></li>
              <li><a href="\(secondChapterURLB)">\(secondChapterTitle)</a></li>
              <li><a href="\(thirdChapterURLB)">\(thirdChapterTitle)</a></li>
            </ul>
            """
        )
    }

    private static var firstChapterURLB: String {
        chapterPage(title: firstChapterTitle, pages: 3, marker: "B")
    }

    private static var secondChapterURLB: String {
        chapterPage(title: secondChapterTitle, pages: 2, marker: "B")
    }

    private static var thirdChapterURLB: String {
        chapterPage(title: thirdChapterTitle, pages: 2, marker: "B")
    }

    /// C 源（文字诱饵）地址链：只用于搜索命中，验证类型预过滤。
    private static var detailURLC: String {
        dataURL(
            mediaType: "text/html",
            body: """
            <html>
              <h1>\(bookTitleC)</h1>
              <span class="author">\(author)</span>
              <div id="intro">这是 C15 文字诱饵简介。</div>
              <a id="toc" href="\(chapterListURLC)">目录</a>
            </html>
            """
        )
    }

    private static var chapterListURLC: String {
        dataURL(
            mediaType: "text/html",
            body: """
            <ul>
              <li><a href="\(chapterURLC)">正文</a></li>
            </ul>
            """
        )
    }

    private static var chapterURLC: String {
        dataURL(
            mediaType: "text/html",
            body: """
            <html>
              <h1>正文</h1>
              <div id="content">这是诱饵正文。</div>
            </html>
            """
        )
    }

    private static var secondChapterURL: String {
        chapterPage(title: secondChapterTitle, pages: 2)
    }

    private static var thirdChapterURL: String {
        chapterPage(title: thirdChapterTitle, pages: 2)
    }

    private static func chapterPage(title: String, pages: Int, marker: String = "") -> String {
        let imageURL = (marker == "B" ? sourceURLB : sourceURL) + "/" + imageDataURL
        let images = (0..<pages)
            .map { _ in "<img src=\"\(imageURL)\">" }
            .joined(separator: "\n")
        let comment = marker.isEmpty ? "" : "<!--\(marker)-->\n"
        return dataURL(
            mediaType: "text/html",
            body: """
            <html>
              \(comment)<h1>\(title)</h1>
              <div id="content">
            \(images)
              </div>
            </html>
            """
        )
    }

    private static func action(
        actionID: String,
        requestInfo: String,
        list: String? = nil,
        bookName: String? = nil,
        title: String? = nil,
        detailUrl: String? = nil,
        url: String? = nil,
        author: String? = nil,
        desc: String? = nil,
        chapterListUrl: String? = nil,
        content: String? = nil
    ) -> [String: Any] {
        var value: [String: Any] = [
            "actionID": actionID,
            "validConfig": true,
            "parserID": "DOM",
            "host": sourceURL,
            "requestInfo": requestInfo,
            "responseFormatType": "html"
        ]
        value["list"] = list
        value["bookName"] = bookName
        value["title"] = title
        value["detailUrl"] = detailUrl
        value["url"] = url
        value["author"] = author
        value["desc"] = desc
        value["chapterListUrl"] = chapterListUrl
        value["content"] = content
        return value.compactMapValues { $0 }
    }

    private static func dataURL(mediaType: String, body: String) -> String {
        let encoded = Data(body.utf8).base64EncodedString()
        return "data:\(mediaType);base64,\(encoded)"
    }

    private static func dataURLRequestScript(mediaType: String, body: String) -> String {
        let encoded = Data(body.utf8).base64EncodedString()
        return """
        @js:
        \(fixturePageFunction)
        return fixturePage('\(encoded)');
        """
    }

    /// parity 夹具：目录直接给出（不经详情页），内容与目录地址里的页面相同。
    private static func parityCatalogScript(_ catalogDataURL: String) -> String {
        let payload = catalogDataURL.split(separator: ",", maxSplits: 1).last.map(String.init) ?? ""
        let body = String(decoding: Data(base64Encoded: payload) ?? Data(), as: UTF8.self)
        return dataURLRequestScript(mediaType: "text/html", body: body)
    }
}
#endif
