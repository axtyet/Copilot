//
//  XBSMediaContent.swift
//  mtsk
//
//  漫画、视频源的正文不是文字，是图片或媒体地址。格式以 StandarReader 二进制为准：
//
//  - 漫画 `-[ComicReadVC formatUrl:arrHeight:]`（`0x100043a10`）：
//    `{` 开头按 JSON 取 `urls`（数组或换行串），没有再取 `url`，`httpHeaders` 给全部图片；
//    `[` 开头按 JSON 数组；否则整串按 `\n` 切。空行也占一页。
//    语料里常见的写法：XPath 多结果（内核以 `\n` 相接）、`@js` 的 `join('\n')`、
//    `JSON.stringify({urls, httpHeaders})`。
//  - 视频 `-[VideoReadPlayerCon lpNetWorkDelegateQueryFinish:config:userInfo:]`（`0x1000250c8`）：
//    `{` 开头按 JSON 取 `url` 与 `httpHeaders`，否则整串就是地址；
//    `playUrl:cpIndex:httpHeaders:`（`0x100024580`）要求 `http` 前缀，先 URL 解码再编码后交给 `AVURLAsset`。
//
import Foundation

enum XBSMediaContent {
    enum Syntax {
        case nativeXBS
        case extended
    }

    /// StandarReader's fallback art. The internal reference also identifies old saved manifests.
    static let unavailableComicPage = "https://commonres.cdn.bcebos.com/normal/404.jpeg"
    static let unavailableComicReference = "about:blank#xbs-comic-unavailable"
    private static let unavailableItem = Item(url: unavailableComicPage, headers: [:], isUnavailablePage: true)

    /// 一张漫画图片或一个视频的请求。
    struct Item: Equatable {
        let url: String
        let headers: [String: String]
        var isUnavailablePage = false
    }

    /// 按页转换 JSParser 返回的对象，保留分页控制字段。只把媒体地址和该组请求头写入正文。
    static func chapterPage(_ value: Any?, type: String) -> Any? {
        guard type == "comic" || type == "audio" || type == "video", let value else { return value }
        var page = value as? [String: Any] ?? [:]
        let content = page["content"]
        let outerHeaders = stringHeaders(page["httpHeaders"] ?? page["headers"])
        var media: [String: Any] = [:]
        if let text = content as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if outerHeaders.isEmpty { return value }
            let first = text.first { !$0.isWhitespace }
            let parsed = first == "{" || first == "[" ? jsonObject(text) : nil
            if let wrapped = parsed as? [String: Any] {
                media = wrapped
            } else if type == "comic" {
                media["urls"] = parsed as? [Any] ?? lines(text)
            } else {
                guard playableURL(text) != nil else { return value }
                media["url"] = text
            }
        } else if let wrapped = content as? [String: Any] {
            media = wrapped
        } else if type == "comic", let list = (content ?? value) as? [Any] {
            media["urls"] = list
        } else {
            media = page
        }
        var payload: [String: Any] = [:]
        if type == "comic" {
            let urls = comicURLs(media)
            guard !urls.isEmpty else { return value }
            payload["urls"] = urls
        } else {
            guard let url = media["url"] as? String, !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return value }
            payload["url"] = url
        }
        let headers = mergedHeaders(outerHeaders, media)
        if !headers.isEmpty { payload["httpHeaders"] = headers }
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return value }
        page["content"] = String(decoding: data, as: UTF8.self)
        return page
    }

    // MARK: - 漫画

    static func comicImages(from content: String, host: String, syntax: Syntax) -> [Item] {
        let input = syntax == .nativeXBS ? content : content.trimmingCharacters(in: .whitespacesAndNewlines)
        func items(_ entries: [Any], headers: [String: String] = [:]) -> [Item] {
            entries.compactMap { entry -> Item? in
                let dict = entry as? [String: Any]
                guard let text = (dict?["url"] ?? entry) as? String,
                      let url = resolved(text, host: host, syntax: syntax) else {
                    return syntax == .nativeXBS ? unavailableItem : nil
                }
                return Item(url: url, headers: dict.map { mergedHeaders(headers, $0) } ?? headers)
            }
        }
        func group(_ text: String) -> [Item]? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.first == "{" || trimmed.first == "[" else { return nil }
            let json = jsonObject(trimmed)
            if let dict = json as? [String: Any] {
                return items(comicURLs(dict), headers: mergedHeaders([:], dict))
            }
            if let array = json as? [Any] { return items(array) }
            return nil
        }
        // 先识别跨行 JSON。分页合并后每行可以是独立的 JSON 对象、数组或直接地址。
        if let pages = group(input) { return pages }
        if syntax == .extended, input.range(of: "<img", options: .caseInsensitive) != nil,
           let images = extractedImageTagURLs(from: input), !images.isEmpty {
            return items(images)
        }
        let parts = input.components(separatedBy: "\n")
        guard input.contains("{") || input.contains("[") else { return items(parts) }
        return parts.flatMap { group($0) ?? items([$0]) }
    }

    /// 转成现有漫画清单认的 `<img>` 标签：请求头以 Legado 的 `url,{"headers":{…}}` 选项带上，
    /// 由 `ComicImageRequestBuilder` 解析。属性值用单引号包住，JSON 里的双引号不用转义。
    static func comicHTML(from content: String, host: String, syntax: Syntax) -> String? {
        let items = comicImages(from: content, host: host, syntax: syntax)
        return comicHTML(items: items)
    }

    /// Older native chapters cached the generated HTML and lost the source list. Keep its
    /// absolute image addresses (and page IDs) usable offline, without resolving new URLs.
    static func cachedComicHTML(_ html: String) -> String {
        guard case .success(let pages) = ComicImageListExtractor.extract(from: html, chapterURL: "") else { return "" }
        let items = pages.map { page -> Item in
            let reference = LegadoURLOptionSplitter.splitRawURLOptions(page.originalReference)
            guard let url = playableURL(reference.url) else { return unavailableItem }
            let options = reference.options.flatMap { jsonObject($0) as? [String: Any] }
            return Item(url: url.absoluteString, headers: stringHeaders(options?["headers"]))
        }
        if items.allSatisfy({ !$0.isUnavailablePage }) { return html }
        return comicHTML(items: items) ?? ""
    }

    private static func comicHTML(items: [Item]) -> String? {
        guard !items.isEmpty else { return nil }
        return items.map { item -> String in
            let reference = item.isUnavailablePage ? unavailableComicReference : item.url
            let src = reference.replacingOccurrences(of: "'", with: "%27")
            guard !item.headers.isEmpty,
                  let data = try? JSONSerialization.data(withJSONObject: ["headers": item.headers], options: [.sortedKeys]),
                  var json = String(data: data, encoding: .utf8) else {
                return "<img src='\(src)'>"
            }
            // 属性值里不能出现单引号和 `>`（清单正则在 `>` 处截断）。
            json = json.replacingOccurrences(of: "'", with: "\\u0027").replacingOccurrences(of: ">", with: "\\u003e")
            return "<img src='\(src),\(json)'>"
        }.joined(separator: "\n")
    }

    // MARK: - 视频

    static func video(from content: String, host: String, syntax: Syntax) -> Item? {
        var text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if syntax == .extended, text.hasPrefix("【刷新正文】播放") || text.hasPrefix("【右上角刷新】开启播放") {
            let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            if let label = lines.firstIndex(where: { $0 == "直链:" || $0 == "播放直链：" || $0 == "播放直链:" }),
               lines.indices.contains(label + 1) {
                text = lines[label + 1]
            }
        }
        var headers: [String: String] = [:]
        if text.hasPrefix("{"), let object = jsonObject(text) as? [String: Any] {
            headers = stringHeaders(object["httpHeaders"] ?? object["headers"])
            text = (object["url"] as? String) ?? ""
        } else if syntax == .extended, let (url, options) = legadoOptions(text) {
            // Legado 写法 `url,{"headers":{…}}`。
            text = url
            headers = stringHeaders(options["headers"] ?? options["httpHeaders"])
        }
        guard let url = resolved(text, host: host, syntax: syntax) else { return nil }
        return Item(url: url, headers: headers)
    }

    /// 保留服务端已编码的签名和嵌套地址，只给含空格等字符的旧格式地址补编码。
    static func playableURL(_ string: String) -> URL? {
        let url = URL(string: string) ?? string.addingPercentEncoding(withAllowedCharacters: urlAllowed).flatMap { URL(string: $0) }
        guard let url, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    // MARK: - 工具

    private static let urlAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.insert(charactersIn: "#%")
        return set
    }()

    private static let htmlImgSrcRegex = try! NSRegularExpression(
        pattern: #"(?is)<img\b[^>]*\b(?:data-src|src)\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s"'<>]+))"#
    )

    private static func extractedImageTagURLs(from html: String) -> [String]? {
        let ns = html as NSString
        let matches = htmlImgSrcRegex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return nil }
        return matches.compactMap { match -> String? in
            for group in 1...3 {
                let range = match.range(at: group)
                if range.location != NSNotFound {
                    let raw = ns.substring(with: range)
                        .replacingOccurrences(of: "&amp;", with: "&")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return raw.isEmpty ? nil : raw
                }
            }
            return nil
        }
    }

    private static func lines(_ text: String) -> [Any] {
        text.components(separatedBy: "\n")
    }

    private static func comicURLs(_ object: [String: Any]) -> [Any] {
        for key in ["urls", "url"] {
            if let list = object[key] as? [Any] { return list }
            if let text = object[key] as? String { return lines(text) }
        }
        return []
    }

    /// 只认 http(s)、`//`、站内相对路径；`data:`、`javascript:` 和说明文字（比如「获取」）都不算。
    private static func resolved(_ raw: String, host: String, syntax: Syntax) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return syntax == .nativeXBS ? playableURL(text)?.absoluteString : text
        }
        guard syntax == .extended else { return nil }
        guard text.hasPrefix("/") || text.hasPrefix("./") || text.hasPrefix("../"),
              !host.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        if text.hasPrefix("//") { return XBSURLResolver.fullURL(host: host, url: text) }
        if let base = URL(string: host), let url = URL(string: text, relativeTo: base)?.absoluteURL,
           url.scheme?.lowercased().hasPrefix("http") == true {
            return url.absoluteString
        }
        return XBSURLResolver.fullURL(host: host, url: text)
    }

    private static func jsonObject(_ text: String) -> Any? {
        text.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    private static func stringHeaders(_ value: Any?) -> [String: String] {
        value.map(XBSValue.headers) ?? [:]
    }

    private static func mergedHeaders(_ defaults: [String: String], _ item: [String: Any]) -> [String: String] {
        var result = defaults
        for (key, value) in stringHeaders(item["httpHeaders"] ?? item["headers"]) {
            if let old = result.keys.first(where: { $0.caseInsensitiveCompare(key) == .orderedSame }) {
                result.removeValue(forKey: old)
            }
            result[key] = value
        }
        return result
    }

    private static func legadoOptions(_ text: String) -> (String, [String: Any])? {
        guard let range = text.range(of: ",{"),
              let object = jsonObject(String(text[text.index(after: range.lowerBound)...])) as? [String: Any] else {
            return nil
        }
        return (String(text[..<range.lowerBound]), object)
    }
}
