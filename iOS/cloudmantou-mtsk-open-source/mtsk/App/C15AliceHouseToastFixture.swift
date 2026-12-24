//
//  C15AliceHouseToastFixture.swift
//  mtsk
//
//  Batch D 016 的本地 toast UI fixture：静态 data URL 返回空正文，
//  正文规则走“未获取到文本，正在重试”分支，不访问 Alice House 站点。
//

#if DEBUG
import Foundation

enum C15AliceHouseToastFixture {
    static let argument = "-ui-test-alice-house-toast-fixture"
    static let alias = "real-batch-d-016-toast"
    static let sourceName = "®️爱丽丝书屋"
    static let sourceURL = "爱丽丝书屋"
    static let bookTitle = "016 空正文重试提示验证"
    static let author = "本地 UI Fixture"
    static let chapterTitle = "第一章 空正文"

    static let retryText = "正在重试"

    static var sourceJSON: String {
        let source: [String: Any] = [
            "bookSourceName": sourceName,
            "bookSourceUrl": sourceURL,
            "bookSourceType": 0,
            "enabled": true,
            "weight": 0,
            "searchUrl": searchURL,
            "ruleSearch": [
                "bookList": "//li",
                "name": "//a/text()",
                "author": "//span[@class='author']/text()",
                "bookUrl": "//a/@href"
            ],
            "ruleBookInfo": [
                "name": "//h1/text()",
                "author": "//span[@class='author']/text()",
                "intro": "//div[@id='intro']/text()",
                "tocUrl": "//a[@id='toc']/@href"
            ],
            "ruleToc": [
                "chapterList": "//li",
                "chapterName": "//a/text()",
                "chapterUrl": "//a/@href"
            ],
            "ruleContent": [
                "title": "//h1/text()",
                "content": retryRule
            ]
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: [alias: source],
            options: [.sortedKeys]
        ) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static let retryRule = #"""
    @js:
    const html = String(result || "");
    const contentIsEmpty = /<div class="content_txt">\s*<\/div>/.test(html);
    if (contentIsEmpty) {
        const retryCount = 1;
        const maxRetries = 3;
        java.toast(`\n未获取到文本，正在重试...\n（当前第${retryCount} / ${maxRetries}次重试）`);
        result = "本地空正文已触发爱丽丝书屋 016 的重试分支。";
    } else {
        result = "Fixture expected an empty .content_txt response.";
    }
    result;
    """#

    private static var searchURL: String {
        let body = """
        <ul>
          <li>
            <a href="\(detailURL)">\(bookTitle)</a>
            <span class="author">\(author)</span>
          </li>
        </ul>
        """
        return dataURL(mediaType: "text/html", body: body)
    }

    private static var detailURL: String {
        let body = """
        <html>
          <h1>\(bookTitle)</h1>
          <span class="author">\(author)</span>
          <div id="intro">本地返回空正文，用于验证书源脚本重试提示。</div>
          <a id="toc" href="\(chapterListURL)">目录</a>
        </html>
        """
        return dataURL(mediaType: "text/html", body: body)
    }

    private static var chapterListURL: String {
        let body = """
        <ul><li><a href="\(chapterURL)">\(chapterTitle)</a></li></ul>
        """
        return dataURL(mediaType: "text/html", body: body)
    }

    private static var chapterURL: String {
        let body = """
        <article>
          <h1>\(chapterTitle)</h1>
          <div class="content_txt"></div>
        </article>
        """
        return dataURL(mediaType: "text/html", body: body)
    }

    private static func dataURL(mediaType: String, body: String) -> String {
        "data:\(mediaType);base64,\(Data(body.utf8).base64EncodedString())"
    }
}
#endif
