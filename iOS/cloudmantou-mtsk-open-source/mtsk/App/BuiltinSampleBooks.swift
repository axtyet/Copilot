import Foundation
import ImageIO

/// Public, offline examples use the same source, bookshelf and reader paths as other books.
/// Completion is tracked per book: deleting an installed example does not resurrect it on launch.
@MainActor
final class BuiltinSampleBooks {
    private let importer: ImportSourcesUseCase
    private let sources: SourceRepositoryProtocol
    private let extras: BookExtraRepositoryProtocol
    private let promote: PromoteBookToBookshelfUseCase
    private let defaults: UserDefaults
    private let resources = BuiltinSampleResources()
    private var installation: Task<Void, Error>?

    init(importer: ImportSourcesUseCase, sources: SourceRepositoryProtocol,
         extras: BookExtraRepositoryProtocol, promote: PromoteBookToBookshelfUseCase,
         defaults: UserDefaults = .standard) {
        self.importer = importer
        self.sources = sources
        self.extras = extras
        self.promote = promote
        self.defaults = defaults
    }

    func installIfNeeded() async throws { try await install(force: false) }
    func restore() async throws { try await install(force: true) }

    private func install(force: Bool) async throws {
        // Serialize startup and explicit restoration, including across actor suspension points.
        while let pending = installation { try await pending.value }
        let pending = Task { @MainActor in
            defer { installation = nil }
            for kind in BuiltinSampleKind.allCases {
                let marker = "builtin-sample.installed.v1.\(kind.rawValue)"
                let sourceMarker = "builtin-sample.source.v3.\(kind.rawValue)"
                if !force, defaults.bool(forKey: marker) {
                    // 已装过的用户：v1 书源在香色内核下会去联网、永远打不开。只换一次书源，
                    // 不重新加回书架（用户删掉的示例不复活）；书源已被删或被别的书源占用就不动。
                    if !defaults.bool(forKey: sourceMarker) {
                        if let existing = try await sources.fetchSource(alias: kind.alias),
                           existing.source.sourceUrl == kind.sourceURL {
                            // 导入器对单个书源的失败只记在报告里不抛：失败时不写标记，下次启动再试。
                            let report = try await importer.execute(rawJSON: try await resources.prepare(kind).sourceJSON)
                            guard report.failedCount == 0 else { continue }
                        }
                        defaults.set(true, forKey: sourceMarker)
                    }
                    continue
                }
                let sample = try await resources.prepare(kind)
                if let existing = try await sources.fetchSource(alias: kind.alias),
                   existing.source.sourceUrl != kind.sourceURL {
                    throw ReaderError.invalidSource("内置示例书源标识已被其他书源占用")
                }
                let report = try await importer.execute(rawJSON: sample.sourceJSON)
                guard report.failedCount == 0,
                      let imported = try await sources.fetchSource(alias: kind.alias),
                      imported.source.sourceUrl == kind.sourceURL else {
                    throw ReaderError.invalidSource("内置示例安装失败：\(report.reports.flatMap(\.errors).joined(separator: "；"))")
                }
                // Metadata goes first; a failure leaves the per-book marker unset for retry.
                if try await extras.fetch(bookID: kind.bookID) == nil {
                    try await extras.save(BookExtraEntry(
                        bookID: kind.bookID, totalChapterNum: 3,
                        customTag: "内置示例"
                    ))
                }
                try await promote.execute(
                    bookID: kind.bookID, bookTitle: kind.title, author: "红笺开发团队",
                    coverURL: sample.coverURL, coverLocalPath: sample.coverLocalPath,
                    listenChapterURL: kind.chapterURL(0), listenChapterTitle: kind.chapterTitles[0]
                )
                defaults.set(true, forKey: marker)
                defaults.set(true, forKey: sourceMarker)
            }
        }
        installation = pending
        try await pending.value
    }
}

enum BuiltinSampleKind: String, CaseIterable, Sendable {
    case novel, comic

    var alias: String { "builtin-sample-\(rawValue)-v1" }
    var sourceURL: String { "https://\(rawValue).samples.redjian.invalid" }
    // Detail loading uses the shared Legado path, which reads the input URL directly.
    // Keep this small and deterministic; chapter IDs remain short virtual URLs.
    var detailHTML: String {
        "<html><h1>\(title)</h1><span class=\"author\">红笺开发团队</span><div id=\"intro\">内置原创示例，三章内容全部随包保存，可离线阅读。</div><a id=\"toc\" href=\"\(catalogURL)\">目录</a></html>"
    }
    var detailURL: String { "data:text/html;base64," + Data(detailHTML.utf8).base64EncodedString() }
    var catalogURL: String { sourceURL + "/catalog" }
    var bookID: String { alias + "::" + detailURL }
    var title: String { self == .novel ? "红笺阅读示例" : "红笺小日记" }
    var chapterTitles: [String] {
        self == .novel
            ? ["第一章 清晨的书桌", "第二章 路上的声音", "第三章 夜晚的灯"]
            : ["第一话 清晨", "第二话 路上的声音", "第三话 夜晚的灯"]
    }
    func chapterURL(_ index: Int) -> String { sourceURL + "/chapter/part-\(index + 1).html" }
}

struct PreparedBuiltinSample: Sendable {
    let sourceJSON: String
    let coverURL: String
    let coverLocalPath: String?
}

/// File I/O and base64/HTML construction stay off the main actor.
actor BuiltinSampleResources {
    func prepare(_ kind: BuiltinSampleKind) throws -> PreparedBuiltinSample {
        var pages: [String: String] = [:]
        var coverURL = ""
        let bodies: [String]
        if kind == .novel {
            let text = try String(contentsOf: resource("builtin-novel", extension: "txt"), encoding: .utf8)
            bodies = try kind.chapterTitles.enumerated().map { index, title in
                guard let start = text.range(of: title) else { throw ReaderError.invalidSource("示例小说章节缺失") }
                let end = index + 1 < kind.chapterTitles.count
                    ? text.range(of: kind.chapterTitles[index + 1], range: start.upperBound..<text.endIndex)?.lowerBound
                    : text.endIndex
                guard let end else { throw ReaderError.invalidSource("示例小说章节缺失") }
                return text[start.upperBound..<end].components(separatedBy: "\n\n")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }.map { "<p>\(escape($0))</p>" }.joined()
            }
        } else {
            let images = try (1...3).map { try Data(contentsOf: resource("builtin-comic-\($0)", extension: "jpg")) }
            bodies = images.map { "<img src=\"data:image/jpeg;base64,\($0.base64EncodedString())\">" }
            // A small inline cover survives app/container relocation and avoids external requests.
            coverURL = "data:image/jpeg;base64," + (try thumbnail(images[0])).base64EncodedString()
        }
        for index in bodies.indices {
            pages[kind.chapterURL(index)] = "<html><h1>\(escape(kind.chapterTitles[index]))</h1><div id=\"content\">\(bodies[index])</div></html>"
        }
        let catalog = "<ul>" + kind.chapterTitles.enumerated().map {
            "<li><a href=\"\(kind.chapterURL($0.offset))\">\(escape($0.element))</a></li>"
        }.joined() + "</ul>"
        let listing = "<ul><li><a href=\"\(kind.detailURL)\">\(kind.title)</a><span>红笺开发团队</span><img src=\"\(escape(coverURL))\"></li></ul>"
        let search = action("searchBook", script: try respond(with: listing),
            fields: ["list": "//li", "bookName": "//a/text()", "detailUrl": "//a/@href", "author": "//span/text()", "cover": "//img/@src"], kind: kind)
        let source: [String: Any] = [
            "sourceName": "红笺内置\(kind == .novel ? "小说" : "漫画")示例", "sourceUrl": kind.sourceURL,
            "sourceType": kind == .novel ? "text" : "comic", "enable": 1, "weight": "1",
            "searchBook": search,
            "bookDetail": action("bookDetail", script: try request([kind.detailURL: kind.detailHTML]),
                fields: ["title": "//h1/text()", "author": "//span[@class='author']/text()", "desc": "//div[@id='intro']/text()", "cover": "//img[@class='cover']/@src", "chapterListUrl": "//a[@id='toc']/@href"], kind: kind),
            "chapterList": action("chapterList", script: try request([kind.catalogURL: catalog, kind.detailURL: catalog]),
                fields: ["list": "//li", "title": "//a/text()", "url": "//a/@href"], kind: kind),
            "chapterContent": action("chapterContent", script: try request(pages),
                fields: ["title": "//h1/text()", "content": "//div[@id='content']"], kind: kind,
                // 漫画页是内嵌的 data: 图片：保留 <img> 标签原样交给漫画阅读器，不能被去 HTML 剥成空正文。
                keepsHTML: kind == .comic ? ["content"] : [])
        ]
        let json = try JSONSerialization.data(withJSONObject: [kind.alias: source], options: [.sortedKeys, .withoutEscapingSlashes])
        return PreparedBuiltinSample(sourceJSON: String(decoding: json, as: UTF8.self), coverURL: coverURL, coverLocalPath: nil)
    }

    private func thumbnail(_ data: Data) throws -> Data {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 384, kCGImageSourceCreateThumbnailWithTransform: true]
        let output = NSMutableData()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else {
            throw ReaderError.invalidSource("示例漫画封面无法解码")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ReaderError.invalidSource("示例漫画封面无法保存") }
        return output as Data
    }

    private func resource(_ name: String, extension ext: String) throws -> URL {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext)
            ?? Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "BuiltinSamples") else {
            throw ReaderError.invalidSource("缺少内置示例资源：\(name).\(ext)")
        }
        return url
    }

    private func action(_ id: String, script: String, fields: [String: String], kind: BuiltinSampleKind,
                        keepsHTML: [String] = []) -> [String: Any] {
        var value: [String: Any] = ["actionID": id, "validConfig": "", "parserID": "DOM", "host": kind.sourceURL,
                                  "requestInfo": script, "responseFormatType": "html"]
        for (key, field) in fields { value[key] = field }
        if !keepsHTML.isEmpty { value["moreKeys"] = ["removeHtmlKeys": keepsHTML.joined(separator: "\n")] }
        return value
    }

    /// 按地址直接给出页面：脚本返回 `{response: html}`，内核不发请求（`XBSRequest.prepare` 的 response 直出）。
    /// 不能返回 `data:` 地址——香色内核只把 http 开头的当完整地址，`data:` 会被拼到 host 后面真的去联网。
    private func request(_ pages: [String: String]) throws -> String {
        let payloads = Dictionary(uniqueKeysWithValues: pages.map { key, value in
            (key.hasPrefix("data:") ? String(key.dropFirst(5)) : key, value)
        })
        let data = try JSONSerialization.data(withJSONObject: payloads, options: [.sortedKeys, .withoutEscapingSlashes])
        return """
        @js:
        var pages = \(Self.withoutDataScheme(String(decoding: data, as: UTF8.self)));
        var url = (params.queryInfo && params.queryInfo.url) || (typeof result === 'string' ? result : '');
        if (url.indexOf('data') === 0 && url.charAt(4) === ':') { url = url.substring(5); }
        if (!Object.prototype.hasOwnProperty.call(pages, url)) { throw new Error('内置示例地址无效'); }
        return {response: pages[url]};
        """
    }

    /// 与地址无关的固定页面（搜索结果列表）。
    private func respond(with html: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: [html], options: [.withoutEscapingSlashes])
        return "@js:\nreturn {response: \(Self.withoutDataScheme(String(decoding: data, as: UTF8.self)))[0]};"
    }

    /// 导入校验拒绝 requestInfo 里出现字面量 `data:`（香色把它留给传输配置）。
    /// 嵌入的 JSON 字符串里把冒号写成 `\u003a`，脚本运行时还原成同一个字符串。
    /// 只会命中字符串内部：JSON 结构里的冒号前面是引号，不会构成 `data:`。
    private static func withoutDataScheme(_ json: String) -> String {
        json.replacingOccurrences(of: "data:", with: "data\\u003a")
    }
    private func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
