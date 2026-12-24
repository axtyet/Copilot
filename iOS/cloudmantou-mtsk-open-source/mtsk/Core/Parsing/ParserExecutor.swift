//
//  ParserExecutor.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Foundation
import libxml2
import OSLog

struct ParserExecutor {
    let htmlXPathParser: HTMLXPathParser
    let jsonPathParser: JSONPathParser
    let javaScriptRuntime: JSRuntime

    // MARK: - Static compiled regex
    private static let chapterURLRegex = try! NSRegularExpression(pattern: #"/(\d+)(?:_\d+)?\.(?:html|htm)(?:\?|$)"#)
    private static let categoryNameRegex = try! NSRegularExpression(pattern: "^[\\u4e00-\\u9fff]{1,4}小说$")
    private static let inlineJSSplitRegex = try! NSRegularExpression(pattern: #"(?i)\|\|\s*@js:"#)
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "mtsk", category: "parser")

    private func debugLog(_ message: String) {
        Self.logger.debug("\(message, privacy: .public)")
    }

    func parseRecords(
        response: LoadedResponse,
        action: NormalizedSourceAction,
        runtimeParams: RuleRuntimeParams? = nil
    ) throws -> [[String: String]] {
        let parsingResponse = try resolveFilePathResponseIfNeeded(response, action: action)
        let mode = parserMode(for: action, response: parsingResponse)
        debugLog("parseRecords actionID=\(action.actionID), mode=\(mode), list=\(action.list?.prefix(80) ?? "nil"), textLen=\(parsingResponse.text?.count ?? 0)")

        if let jsRecords = try parseActionJSRecordsIfNeeded(
            response: parsingResponse,
            action: action,
            runtimeParams: runtimeParams
        ), !jsRecords.isEmpty {
            debugLog("parseRecords JS returned \(jsRecords.count) records")
            return jsRecords
        }

        if isJSListRule(action.list) {
            let records = try parseJSListRecords(response: parsingResponse, action: action, runtimeParams: runtimeParams)
            debugLog("parseRecords JSList returned \(records.count) records")
            return records
        }
        let preferredMode = mode
        let strictJSON = enforcesAPIFirstJSON(action, runtimeParams: runtimeParams)
        do {
            switch preferredMode {
            case .json:
                let records = try parseJSONRecords(response: parsingResponse, action: action, runtimeParams: runtimeParams)
                debugLog("parseRecords JSON matched \(records.count) records")
                return records
            case .html:
                let records = try parseHTMLRecords(response: parsingResponse, action: action, runtimeParams: runtimeParams)
                debugLog("parseRecords HTML matched \(records.count) records")
                return records
            }
        } catch let preferredError {
            debugLog("parseRecords \(preferredMode) failed: \(preferredError.localizedDescription), trying fallback")
            switch preferredMode {
            case .json:
                if strictJSON {
                    throw preferredError
                }
                // 兼容混合规则：优先按 JSON 解析失败时，回退按 HTML 再尝试一次。
                if let htmlRecords = try? parseHTMLRecords(response: parsingResponse, action: action, runtimeParams: runtimeParams),
                   !htmlRecords.isEmpty {
                    debugLog("parseRecords fallback HTML matched \(htmlRecords.count) records")
                    return htmlRecords
                }
            case .html:
                // 兼容混合规则：优先按 HTML 解析失败时，若响应像 JSON 再按 JSON 尝试。
                if responseLooksLikeJSON(parsingResponse),
                   let jsonRecords = try? parseJSONRecords(response: parsingResponse, action: action, runtimeParams: runtimeParams),
                   !jsonRecords.isEmpty {
                    debugLog("parseRecords fallback JSON matched \(jsonRecords.count) records")
                    return jsonRecords
                }
            }
            debugLog("parseRecords all fallbacks failed, rethrowing")
            throw preferredError
        }
    }

    func parseFields(
        response: LoadedResponse,
        action: NormalizedSourceAction,
        runtimeParams: RuleRuntimeParams? = nil
    ) throws -> [String: String] {
        let parsingResponse = try resolveFilePathResponseIfNeeded(response, action: action)
        let mode = parserMode(for: action, response: parsingResponse)
        debugLog("parseFields actionID=\(action.actionID), mode=\(mode), textLen=\(parsingResponse.text?.count ?? 0)")

        if let scriptFields = try parseActionJSFieldsIfNeeded(
            response: parsingResponse,
            action: action,
            runtimeParams: runtimeParams
        ) {
            debugLog("parseFields JS returned \(scriptFields.count) fields: \(Array(scriptFields.keys))")
            let fallbackFields: [String: String]
            switch mode {
            case .json:
                fallbackFields = (try? parseJSONFields(response: parsingResponse, action: action, runtimeParams: runtimeParams)) ?? [:]
            case .html:
                fallbackFields = (try? parseHTMLFields(response: parsingResponse, action: action, runtimeParams: runtimeParams)) ?? [:]
            }

            var merged = mergeFields(primary: scriptFields, fallback: fallbackFields)
            if merged["title"]?.isEmpty != false, let fallbackTitle = fallbackFields["title"], !fallbackTitle.isEmpty {
                merged["title"] = fallbackTitle
            }
            if merged["bookName"]?.isEmpty != false, let fallbackName = fallbackFields["bookName"], !fallbackName.isEmpty {
                merged["bookName"] = fallbackName
            }
            if merged["detailUrl"]?.isEmpty != false, let fallbackURL = fallbackFields["detailUrl"], !fallbackURL.isEmpty {
                merged["detailUrl"] = fallbackURL
            }
            if merged["url"]?.isEmpty != false, let fallbackURL = fallbackFields["url"], !fallbackURL.isEmpty {
                merged["url"] = fallbackURL
            }
            return try validated(fields: merged, actionID: action.actionID)
        }

        let preferredMode = mode
        let strictJSON = enforcesAPIFirstJSON(action, runtimeParams: runtimeParams)
        do {
            switch preferredMode {
            case .json:
                let fields = try parseJSONFields(response: parsingResponse, action: action, runtimeParams: runtimeParams)
                debugLog("parseFields JSON matched \(fields.count) fields: \(Array(fields.keys))")
                return fields
            case .html:
                let fields = try parseHTMLFields(response: parsingResponse, action: action, runtimeParams: runtimeParams)
                debugLog("parseFields HTML matched \(fields.count) fields: \(Array(fields.keys))")
                return fields
            }
        } catch let preferredError {
            debugLog("parseFields \(preferredMode) failed: \(preferredError.localizedDescription), trying fallback")
            switch preferredMode {
            case .json:
                if strictJSON {
                    throw preferredError
                }
                if let htmlFields = try? parseHTMLFields(response: parsingResponse, action: action, runtimeParams: runtimeParams),
                   !htmlFields.isEmpty {
                    debugLog("parseFields fallback HTML matched \(htmlFields.count) fields")
                    return try validated(fields: htmlFields, actionID: action.actionID)
                }
            case .html:
                if responseLooksLikeJSON(parsingResponse),
                   let jsonFields = try? parseJSONFields(response: parsingResponse, action: action, runtimeParams: runtimeParams),
                   !jsonFields.isEmpty {
                    debugLog("parseFields fallback JSON matched \(jsonFields.count) fields")
                    return try validated(fields: jsonFields, actionID: action.actionID)
                }
            }
            debugLog("parseFields all fallbacks failed, rethrowing")
            throw preferredError
        }
    }

    private func parseJSONRecords(
        response: LoadedResponse,
        action: NormalizedSourceAction,
        runtimeParams: RuleRuntimeParams?
    ) throws -> [[String: String]] {
        let json = try decodeJSONRoot(response: response, action: action)
        let listPath = action.list ?? ""
        guard !listPath.isEmpty else {
            throw ReaderError.parserFailure("解析规则不匹配：list 不能为空")
        }
        let records = resolveJSONList(listPath, in: json)
        if records.isEmpty {
            if action.actionID == "chapterList",
               let fallback = fallbackJSONChapterListRecords(from: json),
               !fallback.isEmpty {
                return fallback
            }
            throw ReaderError.parserFailure("解析规则不匹配：list 未匹配到任何结果")
        }
        return records.map { record in
            var fields = action.fieldMappings.reduce(into: [String: String]()) { partial, entry in
                guard entry.key != "list" else { return }
                if let value = resolveJSONFieldValue(
                    rule: entry.value,
                    fieldKey: entry.key,
                    json: record,
                    response: response,
                    runtimeParams: runtimeParams
                ), !value.isEmpty {
                    partial[entry.key] = value
                } else {
                    return
                }
            }
            fillJSONRecordFallbacks(fields: &fields, record: record)
            return fields
        }
    }

    private func parseJSONFields(
        response: LoadedResponse,
        action: NormalizedSourceAction,
        runtimeParams: RuleRuntimeParams?
    ) throws -> [String: String] {
        let json = try decodeJSONRoot(response: response, action: action)

        var fields = action.fieldMappings.reduce(into: [String: String]()) { partial, entry in
            guard entry.key != "list" else { return }
            if let value = resolveJSONFieldValue(
                rule: entry.value,
                fieldKey: entry.key,
                json: json,
                response: response,
                runtimeParams: runtimeParams
            ), !value.isEmpty {
                partial[entry.key] = value
            } else {
                return
            }
        }

        if action.actionID == "chapterContent", (fields["content"] ?? "").isEmpty {
            if let content = fallbackJSONString(
                for: ["content", "chapterContent", "body", "txt", "text", "html", "cpContent", "article"],
                in: json
            ), !content.isEmpty {
                fields["content"] = content
            }
            if fields["title"]?.isEmpty != false,
               let title = fallbackJSONString(for: ["title", "chapterTitle", "name"], in: json),
               !title.isEmpty {
                fields["title"] = title
            }
        }

        return try validated(fields: fields, actionID: action.actionID)
    }

    private func parseHTMLRecords(
        response: LoadedResponse,
        action: NormalizedSourceAction,
        runtimeParams: RuleRuntimeParams?
    ) throws -> [[String: String]] {
        guard let html = response.text else {
            throw ReaderError.parserFailure("HTML 响应为空")
        }
        let document = try htmlXPathParser.document(html: html)
        guard let list = action.list, !list.isEmpty else {
            throw ReaderError.parserFailure("解析规则不匹配：list 不能为空")
        }
        let nodes = try resolveHTMLNodes(
            listRule: list,
            actionID: action.actionID,
            in: document,
            response: response,
            runtimeParams: runtimeParams
        )
        if nodes.isEmpty {
            if action.actionID == "chapterList",
               let fallback = fallbackHTMLChapterListRecords(
                   response: response,
                   document: document
               ),
               !fallback.isEmpty {
                debugLog("parseHTMLRecords chapterList primary XPath empty, fallback found \(fallback.count) records")
                return fallback
            }
            throw ReaderError.parserFailure("解析规则不匹配：list 未匹配到任何结果")
        }
        var records: [[String: String]] = []
        for node in nodes {
            var fieldValues: [String: [String]] = [:]
            var maxValueCount = 1

            for (fieldKey, rule) in action.fieldMappings where fieldKey != "list" {
                let values = try resolveHTMLFieldValues(
                    rule: rule,
                    fieldKey: fieldKey,
                    response: response,
                    document: document,
                    node: node,
                    runtimeParams: runtimeParams
                )
                guard !values.isEmpty else { continue }
                fieldValues[fieldKey] = values
                if values.count > maxValueCount {
                    maxValueCount = values.count
                }
            }

            if maxValueCount <= 1 {
                var fields: [String: String] = [:]
                for (fieldKey, values) in fieldValues {
                    if let first = values.first, !first.isEmpty {
                        fields[fieldKey] = first
                    }
                }
                fillRecordFallbacks(fields: &fields, response: response, document: document, node: node)
                records.append(fields)
                continue
            }

            // 一些书源的 list 指向容器节点（如 ul/div），字段规则指向 li 子节点。
            // 此时需要按字段数组下标展开成多条记录，而不是只取第一条。
            for index in 0 ..< maxValueCount {
                var fields: [String: String] = [:]
                for (fieldKey, values) in fieldValues {
                    if values.count == 1 {
                        fields[fieldKey] = values[0]
                    } else if index < values.count {
                        fields[fieldKey] = values[index]
                    }
                }
                fillRecordFallbacks(fields: &fields, response: response, document: document, node: node)
                if !fields.isEmpty {
                    records.append(fields)
                }
            }
        }

        // 目录兜底：当主规则命中了节点但解析出的记录看起来不像章节链接
        // （例如匹配到了导航菜单/分类列表），则尝试通用兜底 XPath。
        if action.actionID == "chapterList", !records.isEmpty {
            let chapterLikeCount = records.filter { rec in
                let title = rec["title"] ?? rec["bookName"] ?? rec["name"] ?? rec["text"] ?? ""
                let href = rec["url"] ?? rec["detailUrl"] ?? rec["href"] ?? ""
                return isLikelyChapterLink(title: title, href: href)
            }.count
            let ratio = Double(chapterLikeCount) / Double(records.count)
            debugLog("chapterList validation: \(chapterLikeCount)/\(records.count) look like chapters (ratio=\(String(format: "%.2f", ratio)))")
            if ratio < 0.3 {
                // 大部分记录不像章节：先尝试从 list 命中的节点直接按通用章节锚点重提取，
                // 避免全页兜底把“最新章节/推荐链接”等混进目录。
                if let nodeRecovered = fallbackHTMLChapterListRecordsFromListNodes(
                    response: response,
                    document: document,
                    nodes: nodes
                ), !nodeRecovered.isEmpty {
                    debugLog("chapterList recovered from primary list nodes (\(nodeRecovered.count) records)")
                    return nodeRecovered
                }
                // 节点恢复仍失败，再退回到全页兜底。
                if let fallback = fallbackHTMLChapterListRecords(
                    response: response,
                    document: document
                ), !fallback.isEmpty {
                    debugLog("chapterList primary results look like navigation, using fallback (\(fallback.count) records)")
                    return fallback
                }
                debugLog("chapterList primary results look like navigation but no fallback found, returning original")
            }
        }

        return records
    }

    private func fallbackHTMLChapterListRecordsFromListNodes(
        response: LoadedResponse,
        document: HTMLXPathDocument,
        nodes: [xmlNodePtr]
    ) -> [[String: String]]? {
        guard !nodes.isEmpty else { return nil }
        var records: [[String: String]] = []
        var seenURLs = Set<String>()
        let expectedBookID = chapterBookID(from: response.finalURL)

        for node in nodes {
            let title = firstNonEmptyHTMLString(
                rules: [
                    ".//a[1]/text()",
                    ".//a/text()",
                    "./a/text()",
                    "text()"
                ],
                document: document,
                node: node
            )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawURL = firstNonEmptyHTMLString(
                rules: [
                    ".//a[1]/@href",
                    ".//a/@href",
                    "./a/@href",
                    "@href"
                ],
                document: document,
                node: node
            )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            guard !title.isEmpty,
                  !rawURL.isEmpty,
                  let absoluteURL = urlNormalizerAbsoluteOptional(base: response.finalURL, path: rawURL) else {
                continue
            }
            guard isLikelyChapterLink(title: title, href: absoluteURL) else {
                continue
            }
            if let expectedBookID,
               let linkBookID = chapterBookID(from: absoluteURL),
               linkBookID != expectedBookID {
                continue
            }
            guard seenURLs.insert(absoluteURL).inserted else {
                continue
            }
            records.append([
                "title": title,
                "url": absoluteURL,
                "detailUrl": absoluteURL
            ])
        }

        guard !records.isEmpty else { return nil }
        let chapterLikeCount = records.filter { record in
            isLikelyChapterLink(title: record["title"] ?? "", href: record["url"] ?? "")
        }.count
        let ratio = Double(chapterLikeCount) / Double(records.count)
        guard ratio >= 0.6 else { return nil }
        return records
    }

    private func fallbackHTMLChapterListRecords(
        response: LoadedResponse,
        document: HTMLXPathDocument
    ) -> [[String: String]]? {
        // 兼容目录规则失效：从常见目录容器里扫描章节锚点。
        // 尝试所有候选 XPath，选择命中章节链接最多的结果。
        let anchorRules = [
            "//*[@id='list']//a[@href]",
            "//*[@id='chapterlist']//a[@href]",
            "//*[contains(@id,'chapter') or contains(@class,'chapter')]//a[@href]",
            "//*[contains(@id,'catalog') or contains(@class,'catalog')]//a[@href]",
            "//*[contains(@class,'listmain')]//a[@href]",
            "//*[contains(@class,'novel') and contains(@class,'list')]//a[@href]",
            "//*[contains(@id,'list') and not(contains(@id,'blacklist'))]//a[@href]",
            "//dl//dd//a[@href]",
            "//ul//li//a[@href]",
            "//ol//li//a[@href]"
        ]

        let expectedBookID = chapterBookID(from: response.finalURL)
        var bestRecords: [[String: String]]? = nil
        var bestScore = Int.min

        for rule in anchorRules {
            guard let matched = try? htmlXPathParser.nodes(for: rule, in: document), !matched.isEmpty else {
                continue
            }

            var records: [[String: String]] = []
            var seenURLs = Set<String>()
            for node in matched {
                let title = firstNonEmptyHTMLString(
                    rules: [".//text()", "@title", "@alt", "text()"],
                    document: document,
                    node: node
                )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let rawURL = firstNonEmptyHTMLString(
                    rules: ["@href", ".//@href", "//@href"],
                    document: document,
                    node: node
                )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !title.isEmpty,
                      !rawURL.isEmpty,
                      let absoluteURL = urlNormalizerAbsoluteOptional(base: response.finalURL, path: rawURL) else {
                    continue
                }
                guard isLikelyChapterLink(title: title, href: absoluteURL) else {
                    continue
                }
                if let expectedBookID,
                   let linkBookID = chapterBookID(from: absoluteURL),
                   linkBookID != expectedBookID {
                    continue
                }
                guard seenURLs.insert(absoluteURL).inserted else {
                    continue
                }
                records.append([
                    "title": title,
                    "url": absoluteURL,
                    "detailUrl": absoluteURL
                ])
            }

            if !records.isEmpty {
                let score = chapterListContainerScore(records: records, expectedBookID: expectedBookID)
                if score > bestScore {
                    debugLog("fallback rule '\(rule.prefix(60))' found \(records.count) chapter links, score=\(score)")
                    bestScore = score
                    bestRecords = records
                }
            }
        }

        return bestRecords
    }

    private func chapterListContainerScore(records: [[String: String]], expectedBookID: String?) -> Int {
        var score = records.count * 10
        var contentURLCount = 0
        var sameBookCount = 0
        var sortableNumbers: [Int] = []
        for record in records {
            let url = (record["url"] ?? record["detailUrl"] ?? "").lowercased()
            if isLikelyChapterContentHref(url) {
                contentURLCount += 1
            }
            if let expectedBookID,
               chapterBookID(from: url) == expectedBookID {
                sameBookCount += 1
            }
            if let number = chapterNumber(from: url) {
                sortableNumbers.append(number)
            }
        }
        score += contentURLCount * 4
        score += sameBookCount * 8
        if hasMostlySequentialChapterURLs(sortableNumbers) {
            score += 40
        }
        return score
    }

    private func hasMostlySequentialChapterURLs(_ numbers: [Int]) -> Bool {
        guard numbers.count >= 3 else { return false }
        var adjacent = 0
        for index in 1 ..< numbers.count {
            if abs(numbers[index] - numbers[index - 1]) == 1 {
                adjacent += 1
            }
        }
        return adjacent >= max(2, numbers.count / 3)
    }

    private func chapterNumber(from rawURL: String) -> Int? {
        let lower = rawURL.lowercased()
        if let match = Self.chapterURLRegex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           let range = Range(match.range(at: 1), in: lower) {
            return Int(lower[range])
        }
        guard let components = URLComponents(string: rawURL) else { return nil }
        let keys = Set(["chapterid", "chapter_id", "cid", "chapter", "readid"])
        for item in components.queryItems ?? [] {
            if keys.contains(item.name.lowercased()),
               let value = item.value,
               let number = Int(value) {
                return number
            }
        }
        return nil
    }

    private func chapterBookID(from rawURL: String) -> String? {
        guard let components = URLComponents(string: rawURL) else {
            return nil
        }
        let parts = components.path
            .split(separator: "/")
            .map(String.init)
        if let first = parts.first, first.allSatisfy(\.isNumber) {
            return first
        }
        if parts.count >= 2,
           ["book", "novel"].contains(parts[0].lowercased()),
           parts[1].allSatisfy(\.isNumber) {
            return parts[1]
        }
        let keys = Set(["bookid", "book_id", "bid", "book"])
        for item in components.queryItems ?? [] {
            if keys.contains(item.name.lowercased()),
               let value = item.value?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty,
               value.allSatisfy(\.isNumber) {
                return value
            }
        }
        return nil
    }

    private func fallbackJSONChapterListRecords(from json: Any) -> [[String: String]]? {
        var candidates: [[String: Any]] = []
        collectJSONObjectCandidates(json, into: &candidates, depth: 0)
        guard !candidates.isEmpty else { return nil }

        var records: [[String: String]] = []
        var seen = Set<String>()
        for candidate in candidates {
            let title = firstJSONString(
                candidate,
                keys: ["title", "name", "chapterName", "chapter_title", "chapterTitle", "chapter", "text"]
            ) ?? ""
            let rawURL = firstJSONString(
                candidate,
                keys: ["url", "href", "link", "chapterUrl", "chapter_url", "detailUrl", "path"]
            ) ?? ""
            guard !title.isEmpty, !rawURL.isEmpty else { continue }
            let key = "\(title)|\(rawURL)"
            guard seen.insert(key).inserted else { continue }
            records.append([
                "title": title,
                "url": rawURL,
                "detailUrl": rawURL
            ])
        }
        return records.isEmpty ? nil : records
    }

    private func collectJSONObjectCandidates(
        _ value: Any,
        into candidates: inout [[String: Any]],
        depth: Int
    ) {
        guard depth <= 8 else { return }

        if let object = value as? [String: Any] {
            let title = firstJSONString(
                object,
                keys: ["title", "name", "chapterName", "chapter_title", "chapterTitle", "chapter", "text"]
            )
            let url = firstJSONString(
                object,
                keys: ["url", "href", "link", "chapterUrl", "chapter_url", "detailUrl", "path"]
            )
            if title?.isEmpty == false && url?.isEmpty == false {
                candidates.append(object)
            }
            for nested in object.values {
                collectJSONObjectCandidates(nested, into: &candidates, depth: depth + 1)
            }
            return
        }

        if let array = value as? [Any] {
            for nested in array {
                collectJSONObjectCandidates(nested, into: &candidates, depth: depth + 1)
            }
        }
    }

    private func firstJSONString(_ object: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let raw = object[key] {
                let text = stringifyJSONValue(raw).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    return text
                }
            }
        }
        return nil
    }

    private func isLikelyChapterLink(title: String, href: String) -> Bool {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerHref = href.lowercased()
        let lowerTitle = trimmedTitle.lowercased()
        if lowerHref.hasPrefix("javascript:") || lowerHref == "#" || lowerHref.hasPrefix("#") {
            return false
        }

        let hasChapterOrdinalPrefix = titleHasChapterOrdinalPrefix(trimmedTitle)
        let hrefLooksLikeContent = isLikelyChapterContentHref(lowerHref)
        if hasChapterOrdinalPrefix, hrefLooksLikeContent {
            return true
        }

        // 明确排除导航/分类链接，但不要用“返回/目录”等子串否掉真实章节标题。
        let exactNavigationTitles: Set<String> = [
            "首页", "分类", "排行", "完本", "书架", "登录", "注册", "设置", "关于",
            "帮助", "反馈", "联系", "下载",
            "上一页", "下一页", "上页", "下页", "上一章", "下一章",
            "上一节", "下一节", "返回", "目录", "章节目录", "章节列表", "全部章节",
            "尾页", "末页",
            "home", "category", "ranking", "login", "prev", "next", "back"
        ]
        if exactNavigationTitles.contains(lowerTitle) {
            return false
        }
        let fuzzyNavigationTokens = [
            "上一页", "下一页", "上页", "下页", "上一章", "下一章",
            "上一节", "下一节", "章节目录", "章节列表", "全部章节",
            "返回列表", "返回目录", "加入书签",
            "prev", "next", "back", "home"
        ]
        if !hrefLooksLikeContent,
           fuzzyNavigationTokens.contains(where: { lowerTitle.contains($0) }) {
            return false
        }
        if trimmedTitle.range(of: #"^(第)?\d{1,4}页$"#, options: .regularExpression) != nil {
            return false
        }
        if trimmedTitle.range(of: #"^\[?\d{1,4}\]?$"#, options: .regularExpression) != nil {
            return false
        }
        // 排除明显指向首页或索引的链接
        if lowerHref.contains("/index") || lowerHref.hasSuffix("/index.html") || lowerHref.hasSuffix("/index.htm") || lowerHref == "index.html" || lowerHref == "index.htm" {
            return false
        }
        // 排除纯分类名 "XX小说" 但保留含 "小说" 的章节标题（如 "第一章 小说家的日常"）
        if Self.categoryNameRegex.firstMatch(in: trimmedTitle, range: NSRange(trimmedTitle.startIndex..., in: trimmedTitle)) != nil {
            return false
        }

        let chapterTokens = ["第", "章", "节", "回", "卷", "话", "集", "序", "楔子", "番外", "终章", "尾声", "完结",
                             "part", "chapter", "prologue", "epilogue"]
        if chapterTokens.contains(where: { lowerTitle.contains($0.lowercased()) }) {
            return true
        }

        // 标题以数字开头的可能是章节（如 "001", "1.", "1 "）
        if let first = trimmedTitle.first, first.isNumber {
            return true
        }

        // 优先识别“章节内容页”URL 形态，避免把书籍详情页误判为章节。
        if hrefLooksLikeContent {
            return true
        }

        return false
    }

    private func titleHasChapterOrdinalPrefix(_ title: String) -> Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).range(
            of: #"^第\s*[零〇一二三四五六七八九十百千万两\d]+\s*[章节回卷话集部篇]"#,
            options: .regularExpression
        ) != nil
    }

    private func isLikelyChapterContentHref(_ lowerHref: String) -> Bool {
        if lowerHref.range(of: #"/\d+/\d+(?:_\d+)?\.(?:html|htm)(?:\?|$)"#, options: .regularExpression) != nil {
            return true
        }
        if lowerHref.range(of: #"/\d+(?:_\d+)?\.(?:html|htm)(?:\?|$)"#, options: .regularExpression) != nil {
            return true
        }
        if lowerHref.contains("/chapter") || lowerHref.contains("/read/") {
            return true
        }
        return lowerHref.contains("chapterid=")
            || lowerHref.contains("chapter_id=")
            || lowerHref.contains("cid=")
            || lowerHref.contains("readid=")
    }

    private func parseHTMLFields(
        response: LoadedResponse,
        action: NormalizedSourceAction,
        runtimeParams: RuleRuntimeParams?
    ) throws -> [String: String] {
        guard let html = response.text else {
            throw ReaderError.parserFailure("HTML 响应为空")
        }
        let document = try htmlXPathParser.document(html: html)
        var fields = try action.fieldMappings.reduce(into: [String: String]()) { partial, entry in
            guard entry.key != "list" else { return }
            if let value = try resolveHTMLFieldValue(
                rule: entry.value,
                fieldKey: entry.key,
                response: response,
                document: document,
                node: nil,
                runtimeParams: runtimeParams
            ), !value.isEmpty {
                partial[entry.key] = value
            }
        }
        fillFieldFallbacksForSingleObject(
            fields: &fields,
            actionID: action.actionID,
            action: action,
            document: document
        )
        fields["__rawHTML"] = html
        return try validated(fields: fields, actionID: action.actionID)
    }

    private func resolveHTMLFieldValue(
        rule: String,
        fieldKey: String,
        response: LoadedResponse,
        document: HTMLXPathDocument,
        node: xmlNodePtr?,
        runtimeParams: RuleRuntimeParams?
    ) throws -> String? {
        let trimmedRule = normalizeRule(rule)
        if let chained = splitHTMLRuleForInlineJS(trimmedRule) {
            let previous = try resolveHTMLFieldValue(
                rule: chained.prefixRule,
                fieldKey: fieldKey,
                response: response,
                document: document,
                node: node,
                runtimeParams: runtimeParams
            )
            let jsInput: String
            if let previous, !previous.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                jsInput = previous
            } else if fieldKey == "content" {
                // Do not feed a whole HTML document into chained content JS when
                // the source DSL selector missed. Let validated() pick a direct
                // content container fallback instead.
                return nil
            } else {
                jsInput = ""
            }
            return resolveInlineJS(rule: chained.jsRule, response: response, result: jsInput, runtimeParams: runtimeParams)
        }

        if trimmedRule.lowercased().hasPrefix("@js:") {
            let defaultInput = fieldKey == "content" ? (response.text ?? "") : ""
            return resolveInlineJS(rule: trimmedRule, response: response, result: defaultInput, runtimeParams: runtimeParams)
        }

        let xpathRules = splitXPathAlternatives(trimmedRule)
        do {
            let preferHTML = fieldKey == "content"
            for xpath in xpathRules {
                for scopedXPath in scopedXPathCandidates(xpath: xpath, node: node) {
                    if fieldKey == "content" {
                        if let value = try htmlXPathParser.string(for: scopedXPath, in: document, node: node, preferHTML: true),
                           !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            return value
                        }
                        continue
                    }
                    if let value = try htmlXPathParser.firstString(for: scopedXPath, in: document, node: node, preferHTML: preferHTML),
                       !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return value
                    }
                }
            }
            return nil
        } catch {
            // 单字段规则失败不应阻断整条记录，避免某个可选字段导致整页不可用。
            return nil
        }
    }

    private func resolveHTMLFieldValues(
        rule: String,
        fieldKey: String,
        response: LoadedResponse,
        document: HTMLXPathDocument,
        node: xmlNodePtr?,
        runtimeParams: RuleRuntimeParams?
    ) throws -> [String] {
        let trimmedRule = normalizeRule(rule)
        if let chained = splitHTMLRuleForInlineJS(trimmedRule) {
            let previousValues = try resolveHTMLFieldValues(
                rule: chained.prefixRule,
                fieldKey: fieldKey,
                response: response,
                document: document,
                node: node,
                runtimeParams: runtimeParams
            )
            let previous = previousValues.first ?? ""
            let jsInput: String
            if !previous.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                jsInput = previous
            } else if fieldKey == "content" {
                // A chained content rule must start from its XPath/list scope.
                // Whole-page HTML here hides bad selectors and makes the cleaner
                // rescue the parser after the fact.
                return []
            } else {
                jsInput = ""
            }
            if let resolved = resolveInlineJS(rule: chained.jsRule, response: response, result: jsInput, runtimeParams: runtimeParams)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !resolved.isEmpty {
                return [resolved]
            }
            return []
        }

        if trimmedRule.lowercased().hasPrefix("@js:") {
            let defaultInput = fieldKey == "content" ? (response.text ?? "") : ""
            if let resolved = resolveInlineJS(rule: trimmedRule, response: response, result: defaultInput, runtimeParams: runtimeParams)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !resolved.isEmpty {
                return [resolved]
            }
            return []
        }

        let xpathRules = splitXPathAlternatives(trimmedRule)
        let preferHTML = fieldKey == "content"
        for xpath in xpathRules {
            for scopedXPath in scopedXPathCandidates(xpath: xpath, node: node) {
                do {
                    if fieldKey == "content" {
                        if let value = try htmlXPathParser.string(for: scopedXPath, in: document, node: node, preferHTML: true)?
                            .trimmingCharacters(in: .whitespacesAndNewlines),
                           !value.isEmpty {
                            return [value]
                        }
                        continue
                    }

                    let values = try htmlXPathParser.strings(
                        for: scopedXPath,
                        in: document,
                        node: node,
                        preferHTML: preferHTML
                    )
                    let nonEmpty = values
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    if !nonEmpty.isEmpty {
                        return nonEmpty
                    }

                    if let single = try htmlXPathParser.firstString(
                        for: scopedXPath,
                        in: document,
                        node: node,
                        preferHTML: preferHTML
                    )?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !single.isEmpty {
                        return [single]
                    }
                } catch {
                    // Ignore evaluation errors for this alternative and try next
                    continue
                }
            }
        }
        return []
    }

    private func scopedXPathCandidates(xpath: String, node: xmlNodePtr?) -> [String] {
        let trimmed = xpath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard node != nil else { return [trimmed] }

        var candidates: [String] = []
        if trimmed.hasPrefix("//") || trimmed.hasPrefix("/") {
            candidates.append("." + trimmed)
        }
        if !candidates.contains(trimmed) {
            candidates.append(trimmed)
        }
        return candidates
    }

    private func resolveInlineJS(rule: String, response: LoadedResponse, result: String, runtimeParams: RuleRuntimeParams?) -> String? {
        // 常见书源写法：@js:return params.requestInfo; / @js:return params.queryInfo.url;
        // 对于详情和列表页，我们统一回退为当前响应 URL。
        let lower = rule.lowercased()
        if lower.contains("params.requestinfo") || lower.contains("params.queryinfo.url") || lower.contains("responseurl") {
            return response.finalURL
        }
        if isSimpleReturnResultRule(rule) {
            return result.isEmpty ? response.finalURL : result
        }
        if lower.contains("document.documentelement.outerhtml") || lower.contains("document.body.innerhtml") {
            return response.text
        }

        var params = runtimeParams?.dictionaryValue ?? [:]
        params["requestInfo"] = params["requestInfo"] ?? response.finalURL
        params["responseUrl"] = params["responseUrl"] ?? response.finalURL
        params["pageIndex"] = params["pageIndex"] ?? (runtimeParams?.pageIndex ?? 1)
        if let query = params["queryInfo"] as? [String: Any] {
            var mergedQuery = query
            mergedQuery["url"] = mergedQuery["url"] ?? runtimeParams?.queryInfo?.url ?? response.finalURL
            params["queryInfo"] = mergedQuery
        } else {
            params["queryInfo"] = ["url": runtimeParams?.queryInfo?.url ?? response.finalURL]
        }
        let config: [String: Any] = [:]
        if let output = try? javaScriptRuntime.evaluateSync(script: rule, config: config, params: params, result: result) {
            if let text = output as? String {
                return text
            }
            if let number = output as? NSNumber {
                return number.stringValue
            }
            if output is NSNull {
                return nil
            }
            return String(describing: output)
        }
        return nil
    }

    private func isSimpleReturnResultRule(_ rule: String) -> Bool {
        var body = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.lowercased().hasPrefix("@js:") {
            body = String(body.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        while body.hasSuffix(";") {
            body.removeLast()
            body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let normalized = body
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .lowercased()
        return normalized == "return result" || normalized == "return params.result"
    }

    private func resolveJSONFieldValue(
        rule: String,
        fieldKey: String,
        json: Any,
        response: LoadedResponse,
        runtimeParams: RuleRuntimeParams?
    ) -> String? {
        let trimmedRule = normalizeRule(rule)
        guard !trimmedRule.isEmpty else { return nil }

        let split = splitJSONRule(trimmedRule)
        let pathRule = split.pathRule
        let jsRule = split.jsRule

        var baseValue = ""
        if !pathRule.isEmpty {
            for pathCandidate in splitJSONListAlternatives(pathRule) {
                if let raw = jsonPathParser.value(at: pathCandidate, in: json) {
                    let candidate = stringifyJSONValue(raw)
                    if !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        baseValue = candidate
                        break
                    }
                }
            }
        } else if let text = response.text {
            baseValue = text
        }

        if let jsRule {
            return resolveInlineJS(rule: jsRule, response: response, result: baseValue, runtimeParams: runtimeParams)
        }
        return baseValue
    }

    private func splitJSONRule(_ rule: String) -> (pathRule: String, jsRule: String?) {
        let normalized = normalizeRule(rule)
        if let range = normalized.range(of: "||@js:", options: .caseInsensitive) {
            let path = String(normalized[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let js = "@js:" + String(normalized[range.upperBound...])
            return (path, js)
        }
        if let range = normalized.range(of: "|@js:", options: .caseInsensitive) {
            let path = String(normalized[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let js = "@js:" + String(normalized[range.upperBound...])
            return (path, js)
        }
        if let range = normalized.range(of: "| @js:", options: .caseInsensitive) {
            let path = String(normalized[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let js = "@js:" + String(normalized[range.upperBound...])
            return (path, js)
        }
        if normalized.lowercased().hasPrefix("@js:") {
            return ("", normalized)
        }
        return (normalized, nil)
    }

    private func stringifyJSONValue(_ value: Any) -> String {
        switch value {
        case let string as String:
            return string
        case let number as NSNumber:
            return number.stringValue
        case let bool as Bool:
            return bool ? "true" : "false"
        case let array as [Any]:
            return array.map(stringifyJSONValue).joined(separator: "\n")
        case let object as [String: Any]:
            if let data = JSONSafeValue.data(from: object, options: []),
               let text = String(data: data, encoding: .utf8) {
                return text
            }
            return ""
        default:
            return String(describing: value)
        }
    }

    private func parseJSListRecords(
        response: LoadedResponse,
        action: NormalizedSourceAction,
        runtimeParams: RuleRuntimeParams?
    ) throws -> [[String: String]] {
        guard let rawRule = action.list else {
            throw ReaderError.parserFailure("解析规则不匹配：list 不能为空")
        }
        let rule = normalizeRule(rawRule)
        guard !rule.isEmpty else {
            throw ReaderError.parserFailure("解析规则不匹配：list 不能为空")
        }
        guard let html = response.text else {
            throw ReaderError.parserFailure("HTML 响应为空")
        }

        var params = runtimeParams?.dictionaryValue ?? [:]
        params["requestInfo"] = params["requestInfo"] ?? response.finalURL
        params["responseUrl"] = params["responseUrl"] ?? response.finalURL
        params["pageIndex"] = params["pageIndex"] ?? (runtimeParams?.pageIndex ?? 1)
        params["queryInfo"] = params["queryInfo"] ?? ["url": runtimeParams?.queryInfo?.url ?? response.finalURL]

        let jsOutput: Any
        do {
            jsOutput = try javaScriptRuntime.evaluateSync(
                script: rule,
                config: ["actionID": action.actionID, "parserID": action.parserID],
                params: params,
                result: html
            )
        } catch {
            throw ReaderError.parserFailure("list 脚本执行失败：\(error.localizedDescription)")
        }

        guard let rawRecords = normalizeJSListOutput(jsOutput) else {
            throw ReaderError.parserFailure("list 脚本未返回可解析列表")
        }
        if rawRecords.isEmpty {
            throw ReaderError.parserFailure("解析规则不匹配：list 未匹配到任何结果")
        }

        return rawRecords.compactMap { rawRecord in
            var fields = convertToStringDictionary(rawRecord)
            if fields.isEmpty,
               let snippet = rawRecord as? String,
               snippet.contains("<"),
               let snippetDocument = try? htmlXPathParser.document(html: snippet) {
                for (fieldKey, rule) in action.fieldMappings where fieldKey != "list" {
                    let resolved = try? resolveHTMLFieldValue(
                        rule: rule,
                        fieldKey: fieldKey,
                        response: response,
                        document: snippetDocument,
                        node: nil,
                        runtimeParams: runtimeParams
                    )
                    if let candidate = resolved,
                       !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        fields[fieldKey] = candidate
                    }
                }
            }
            for (fieldKey, rule) in action.fieldMappings where fieldKey != "list" {
                if fields[fieldKey]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                    continue
                }
                let trimmedRule = normalizeRule(rule)
                if trimmedRule.isEmpty { continue }
                if trimmedRule.lowercased().hasPrefix("@js:"),
                   let inline = resolveInlineJS(rule: trimmedRule, response: response, result: stringifyJSONValue(rawRecord), runtimeParams: runtimeParams),
                   !inline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    fields[fieldKey] = inline
                    continue
                }
                if let dictionary = rawRecord as? [String: Any] {
                    if trimmedRule.hasPrefix("$.") || trimmedRule.hasPrefix("$[") || trimmedRule == "$" {
                        if let resolved = jsonPathParser.value(at: trimmedRule, in: dictionary) {
                            let value = stringifyJSONValue(resolved).trimmingCharacters(in: .whitespacesAndNewlines)
                            if !value.isEmpty {
                                fields[fieldKey] = value
                                continue
                            }
                        }
                    }
                    if let direct = dictionary[trimmedRule] {
                        let value = stringifyJSONValue(direct).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !value.isEmpty {
                            fields[fieldKey] = value
                        }
                    }
                } else if let dictionary = rawRecord as? NSDictionary,
                          let direct = dictionary[trimmedRule] {
                    let value = stringifyJSONValue(direct).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty {
                        fields[fieldKey] = value
                    }
                }
            }
            if fields.isEmpty {
                return nil
            }
            if fields["bookName"]?.isEmpty != false, let title = fields["title"], !title.isEmpty {
                fields["bookName"] = title
            }
            if fields["title"]?.isEmpty != false, let name = fields["bookName"], !name.isEmpty {
                fields["title"] = name
            }
            if fields["detailUrl"]?.isEmpty != false, let url = fields["url"], !url.isEmpty {
                fields["detailUrl"] = url
            }
            if fields["url"]?.isEmpty != false, let detail = fields["detailUrl"], !detail.isEmpty {
                fields["url"] = detail
            }
            return fields
        }
    }

    private func normalizeJSListOutput(_ output: Any) -> [Any]? {
        if let array = output as? [Any] {
            return array
        }
        if let object = output as? [String: Any] {
            if let list = object["list"] as? [Any] {
                return list
            }
            return [object]
        }
        if let object = output as? NSDictionary {
            if let list = object["list"] as? [Any] {
                return list
            }
            return [object]
        }
        if let string = output as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  (trimmed.hasPrefix("[") || trimmed.hasPrefix("{")),
                  let data = trimmed.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) else {
                return nil
            }
            return normalizeJSListOutput(json)
        }
        return nil
    }

    private func convertToStringDictionary(_ raw: Any) -> [String: String] {
        if let dictionary = raw as? [String: Any] {
            return dictionary.reduce(into: [String: String]()) { partial, entry in
                partial[entry.key] = stringifyJSONValue(entry.value).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if let dictionary = raw as? NSDictionary {
            return dictionary.reduce(into: [String: String]()) { partial, pair in
                let key = String(describing: pair.key)
                partial[key] = stringifyJSONValue(pair.value).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return [:]
    }

    private func parseActionJSRecordsIfNeeded(
        response: LoadedResponse,
        action: NormalizedSourceAction,
        runtimeParams: RuleRuntimeParams?
    ) throws -> [[String: String]]? {
        guard action.jsParser?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            return nil
        }

        let output: Any
        do {
            output = try evaluateActionJSParser(response: response, action: action, runtimeParams: runtimeParams)
        } catch {
            if action.list?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                throw ReaderError.parserFailure("脚本执行失败：\(error.localizedDescription)")
            }
            return nil
        }

        guard let records = normalizeActionJSResultToRecords(output), !records.isEmpty else {
            return nil
        }
        return records
    }

    private func parseActionJSFieldsIfNeeded(
        response: LoadedResponse,
        action: NormalizedSourceAction,
        runtimeParams: RuleRuntimeParams?
    ) throws -> [String: String]? {
        guard action.jsParser?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            return nil
        }

        let output: Any
        do {
            output = try evaluateActionJSParser(response: response, action: action, runtimeParams: runtimeParams)
        } catch {
            return nil
        }

        return normalizeActionJSResultToFields(output, actionID: action.actionID)
    }

    private func evaluateActionJSParser(
        response: LoadedResponse,
        action: NormalizedSourceAction,
        runtimeParams: RuleRuntimeParams?
    ) throws -> Any {
        guard let rawScript = action.jsParser?.trimmingCharacters(in: .whitespacesAndNewlines), !rawScript.isEmpty else {
            return NSNull()
        }

        let executableScript: String
        if rawScript.lowercased().hasPrefix("@js:") {
            executableScript = rawScript
        } else {
            executableScript = """
            @js:
            \(rawScript)
            if (typeof functionName === 'function') { return functionName(config, params, result); }
            if (typeof responseFunction === 'function') { return responseFunction(config, params, result); }
            if (typeof responseJavascript === 'function') { return responseJavascript(config, params, result); }
            return (typeof result !== 'undefined') ? result : null;
            """
        }

        var params = runtimeParams?.dictionaryValue ?? [:]
        params["requestInfo"] = params["requestInfo"] ?? response.finalURL
        params["responseUrl"] = params["responseUrl"] ?? response.finalURL
        params["pageIndex"] = params["pageIndex"] ?? (runtimeParams?.pageIndex ?? 1)

        if let query = params["queryInfo"] as? [String: Any] {
            var mergedQuery = query
            mergedQuery["url"] = mergedQuery["url"] ?? runtimeParams?.queryInfo?.url ?? response.finalURL
            params["queryInfo"] = mergedQuery
        } else {
            params["queryInfo"] = ["url": runtimeParams?.queryInfo?.url ?? response.finalURL]
        }

        let config: [String: Any] = [
            "actionID": action.actionID,
            "parserID": action.parserID,
            "host": action.host,
            "httpHeaders": action.httpHeaders
        ]
        return try javaScriptRuntime.evaluateSync(
            script: executableScript,
            config: config,
            params: params,
            result: response.text ?? ""
        )
    }

    private func normalizeActionJSResultToRecords(_ output: Any) -> [[String: String]]? {
        if output is NSNull {
            return nil
        }

        var payload: Any = output
        if let dictionary = output as? [String: Any], let list = dictionary["list"] {
            payload = list
        } else if let dictionary = output as? NSDictionary, let list = dictionary["list"] {
            payload = list
        }

        let rawRecords: [Any]
        if let array = payload as? [Any] {
            rawRecords = array
        } else if let dictionary = payload as? [String: Any] {
            rawRecords = [dictionary]
        } else if let dictionary = payload as? NSDictionary {
            rawRecords = [dictionary]
        } else {
            return nil
        }

        let mapped = rawRecords.compactMap { raw -> [String: String]? in
            var record = convertToStringDictionary(raw)
            if record.isEmpty, let text = raw as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                record["content"] = trimmed
            }
            if record["bookName"]?.isEmpty != false, let title = record["title"], !title.isEmpty {
                record["bookName"] = title
            }
            if record["title"]?.isEmpty != false, let bookName = record["bookName"], !bookName.isEmpty {
                record["title"] = bookName
            }
            if record["detailUrl"]?.isEmpty != false, let url = record["url"], !url.isEmpty {
                record["detailUrl"] = url
            }
            if record["url"]?.isEmpty != false, let detailURL = record["detailUrl"], !detailURL.isEmpty {
                record["url"] = detailURL
            }
            if record["lastChapterTitle"]?.isEmpty != false, let typo = record["lastChpaterTitle"], !typo.isEmpty {
                record["lastChapterTitle"] = typo
            }
            return record.isEmpty ? nil : record
        }
        return mapped.isEmpty ? nil : mapped
    }

    private func normalizeActionJSResultToFields(_ output: Any, actionID: String) -> [String: String]? {
        if output is NSNull {
            return nil
        }

        if let text = output as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if actionID == "chapterContent" {
                return ["content": trimmed]
            }
            return ["result": trimmed]
        }

        var fields = convertToStringDictionary(output)
        if fields.isEmpty,
           let dict = output as? [String: Any],
           let list = dict["list"] as? [Any],
           let first = list.first {
            fields = convertToStringDictionary(first)
        }

        if fields["bookName"]?.isEmpty != false, let title = fields["title"], !title.isEmpty {
            fields["bookName"] = title
        }
        if fields["title"]?.isEmpty != false, let name = fields["bookName"], !name.isEmpty {
            fields["title"] = name
        }
        if fields["detailUrl"]?.isEmpty != false, let url = fields["url"], !url.isEmpty {
            fields["detailUrl"] = url
        }
        if fields["url"]?.isEmpty != false, let detail = fields["detailUrl"], !detail.isEmpty {
            fields["url"] = detail
        }
        if fields["lastChapterTitle"]?.isEmpty != false, let typo = fields["lastChpaterTitle"], !typo.isEmpty {
            fields["lastChapterTitle"] = typo
        }

        return fields.isEmpty ? nil : fields
    }

    private func mergeFields(primary: [String: String], fallback: [String: String]) -> [String: String] {
        var merged = fallback
        for (key, value) in primary where !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged[key] = value
        }
        return merged
    }

    private enum ParserMode {
        case html
        case json
    }

    private func parserMode(for action: NormalizedSourceAction, response: LoadedResponse) -> ParserMode {
        let formatType = normalizedResponseFormatType(action.responseFormatType)
        if formatType == "json" || formatType == "2" || formatType == "base64str" {
            return .json
        }
        if formatType == "html" || formatType == "xml" {
            if actionContainsJSONPaths(action), responseLooksLikeJSON(response, responseFormatType: formatType) {
                return .json
            }
            return .html
        }
        if actionContainsJSONPaths(action) {
            return .json
        }
        if responseLooksLikeJSON(response, responseFormatType: formatType),
           formatType == "data" || formatType == "text" || formatType.isEmpty {
            return .json
        }
        return .html
    }

    private func actionContainsJSONPaths(_ action: NormalizedSourceAction) -> Bool {
        let rules = [action.list] + Array(action.fieldMappings.values)
        return rules.contains { rule in
            guard let rule else { return false }
            let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("$.") || trimmed.hasPrefix("$[") || trimmed == "$" {
                return true
            }
            if let firstSegment = trimmed.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: true).first {
                let segment = String(firstSegment).trimmingCharacters(in: .whitespacesAndNewlines)
                return segment.hasPrefix("$.") || segment.hasPrefix("$[") || segment == "$"
            }
            return false
        }
    }

    private func responseLooksLikeJSON(_ response: LoadedResponse, responseFormatType: String = "") -> Bool {
        guard let text = response.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return false
        }
        if text.first == "{" || text.first == "[" {
            return true
        }
        // Only attempt expensive base64-decode-and-check for format types that wrap
        // JSON in base64. Skip it for HTML/text responses to avoid wasteful allocations.
        guard ["base64str", "data", "2"].contains(responseFormatType) else {
            return false
        }
        if let decoded = Data(base64Encoded: text),
           let decodedText = String(data: decoded, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           let first = decodedText.first,
           first == "{" || first == "[" {
            return true
        }
        return false
    }

    private func isJSListRule(_ listRule: String?) -> Bool {
        guard let listRule else { return false }
        return normalizeRule(listRule).lowercased().hasPrefix("@js:")
    }

    private func resolveJSONList(_ rule: String, in json: Any) -> [Any] {
        let candidates = splitJSONListAlternatives(rule)
        for path in candidates {
            if let list = jsonPathParser.array(at: path, in: json), !list.isEmpty {
                return list
            }
        }
        return []
    }

    private func splitJSONListAlternatives(_ rule: String) -> [String] {
        let trimmed = normalizeRule(rule)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.lowercased().hasPrefix("@js:") {
            return [trimmed]
        }
        return trimmed
            .components(separatedBy: "||")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func resolveHTMLNodes(
        listRule: String,
        actionID: String,
        in document: HTMLXPathDocument,
        response: LoadedResponse,
        runtimeParams: RuleRuntimeParams?
    ) throws -> [xmlNodePtr] {
        let candidates = prioritizedXPathAlternatives(rule: listRule, actionID: actionID)
        for candidate in candidates {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("@js:") {
                if let dynamicRule = resolveInlineJS(
                    rule: trimmed,
                    response: response,
                    result: response.text ?? "",
                    runtimeParams: runtimeParams
                )?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !dynamicRule.isEmpty,
                   !dynamicRule.lowercased().hasPrefix("http://"),
                   !dynamicRule.lowercased().hasPrefix("https://"),
                   !dynamicRule.lowercased().hasPrefix("javascript:"),
                   Self.looksLikeXPathExpression(dynamicRule),
                   let nodes = try? htmlXPathParser.nodes(for: Self.normalizedXPathExpression(dynamicRule), in: document),
                   !nodes.isEmpty {
                    return nodes
                }
                continue
            }

            if let nodes = try? htmlXPathParser.nodes(for: Self.normalizedXPathExpression(candidate), in: document), !nodes.isEmpty {
                return nodes
            }
        }
        return []
    }

    /// 判断字符串是否像合法 XPath 表达式，避免将 JS 返回值（URL 数组、JSON 等）误送入 libxml2。
    static func looksLikeXPathExpression(_ candidate: String) -> Bool {
        let s = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return false }
        if s.lowercased().hasSuffix("@@xpath") {
            return true
        }
        if looksLikeJSReturnedRelativeURLPath(s) {
            return false
        }
        // 合法 XPath 通常以 / . ( @ ' " 或轴名称(ancestor/descendant/self等) 开头
        let xpathStarters: Set<Character> = ["/", ".", "(", "@", "'", "\""]
        let axisPrefixes = ["ancestor", "descendant", "following", "preceding", "self", "child", "parent", "attribute", "namespace"]
        let firstChar = s.first!
        if xpathStarters.contains(firstChar) { return true }
        let lowerS = s.lowercased()
        return axisPrefixes.contains { lowerS.hasPrefix($0) }
    }

    private static func normalizedXPathExpression(_ candidate: String) -> String {
        let s = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.lowercased().hasSuffix("@@xpath") else { return candidate }
        return String(s.dropLast(7)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func looksLikeJSReturnedRelativeURLPath(_ candidate: String) -> Bool {
        guard candidate.hasPrefix("/"), !candidate.hasPrefix("//") else {
            return false
        }
        let xpathFeatureTokens = ["[", "]", "@", "(", ")", "::", "|"]
        guard !xpathFeatureTokens.contains(where: { candidate.contains($0) }) else {
            return false
        }
        guard candidate.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return false
        }
        let pathOnly = candidate
            .split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            .first?
            .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            .first ?? ""
        let segments = pathOnly
            .split(separator: "/", omittingEmptySubsequences: true)
        guard let firstSegment = segments.first?.lowercased() else {
            return candidate.contains("?")
        }
        if segments.count >= 2 {
            return true
        }
        return ["api", "bookapi", "ajax", "content", "chapter"].contains(String(firstSegment))
    }

    private func prioritizedXPathAlternatives(rule: String, actionID: String) -> [String] {
        let base = splitXPathAlternatives(rule)
        guard actionID == "chapterList" else {
            return base
        }

        let hasWeakSelector = base.contains { isWeakChapterListSelector($0) }
        guard hasWeakSelector else {
            return base
        }

        var ordered: [String] = [
            "//ul[2][contains(@class,'chapter')]/li",
            "//ul[contains(@class,'chapter')]/li",
            "//*[@id='chapterlist']//li",
            "//*[@id='list']//li",
            "//*[contains(@class,'chapter')]//li"
        ]
        ordered.append(contentsOf: base)
        var seen = Set<String>()
        return ordered.filter { candidate in
            let normalized = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty else { return false }
            return seen.insert(normalized).inserted
        }
    }

    private func isWeakChapterListSelector(_ rule: String) -> Bool {
        let normalized = rule
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
        guard !normalized.isEmpty else { return false }

        if ["//li", "//ul//li", "(//ul)[1]//li", "(//ul)[2]//li", "(//ul)[3]//li"].contains(normalized) {
            return true
        }
        if normalized.contains("(//ul)[") && normalized.contains("//li") {
            return true
        }
        if normalized.hasPrefix("//ul") && normalized.hasSuffix("//li") && !normalized.contains("@class") && !normalized.contains("@id") {
            return true
        }
        return false
    }

    private func splitXPathAlternatives(_ rule: String) -> [String] {
        let trimmed = normalizeRule(rule)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.lowercased().hasPrefix("@js:") {
            return [trimmed]
        }
        return trimmed
            .components(separatedBy: "||")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func splitHTMLRuleForInlineJS(_ rule: String) -> (prefixRule: String, jsRule: String)? {
        let normalized = normalizeRule(rule)
        let regex = Self.inlineJSSplitRegex
        let nsRule = normalized as NSString
        let range = NSRange(location: 0, length: nsRule.length)
        guard let match = regex.firstMatch(in: normalized, range: range) else {
            return nil
        }
        let prefix = nsRule.substring(to: match.range.location).trimmingCharacters(in: .whitespacesAndNewlines)
        let suffixStart = match.range.location + match.range.length
        let jsBody = nsRule.substring(from: suffixStart)
        return (prefix, "@js:" + jsBody)
    }

    private func decodeJSONRoot(response: LoadedResponse, action: NormalizedSourceAction? = nil) throws -> Any {
        guard let text = response.text else {
            throw ReaderError.parserFailure("JSON 响应为空")
        }
        let formatType = normalizedResponseFormatType(action?.responseFormatType ?? "")
        let candidates = jsonCandidates(from: text, responseFormatType: formatType)
        for candidate in candidates {
            guard let data = candidate.data(using: .utf8) else { continue }
            if let json = try? JSONSerialization.jsonObject(with: data) {
                return json
            }
        }
        throw ReaderError.parserFailure("JSON 响应无法解析")
    }

    private func jsonCandidates(from text: String, responseFormatType: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var candidates: [String] = [trimmed]

        if let start = trimmed.firstIndex(where: { $0 == "{" || $0 == "[" }),
           let end = trimmed.lastIndex(where: { $0 == "}" || $0 == "]" }),
           start <= end {
            let slice = String(trimmed[start...end])
            if !slice.isEmpty, slice != trimmed {
                candidates.append(slice)
            }
        }

        if ["base64str", "data", "2"].contains(responseFormatType),
           let decoded = Data(base64Encoded: trimmed),
           let decodedText = String(data: decoded, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !decodedText.isEmpty {
            candidates.append(decodedText)
            if let start = decodedText.firstIndex(where: { $0 == "{" || $0 == "[" }),
               let end = decodedText.lastIndex(where: { $0 == "}" || $0 == "]" }),
               start <= end {
                let slice = String(decodedText[start...end])
                if !slice.isEmpty, slice != decodedText {
                    candidates.append(slice)
                }
            }
        }
        var seen = Set<String>()
        return candidates.filter { seen.insert($0).inserted }
    }

    private func normalizedResponseFormatType(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func resolveFilePathResponseIfNeeded(
        _ response: LoadedResponse,
        action: NormalizedSourceAction
    ) throws -> LoadedResponse {
        let formatType = normalizedResponseFormatType(action.responseFormatType)
        guard formatType == "filepath" else {
            return response
        }
        guard let text = response.text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            throw ReaderError.parserFailure("filePath 响应为空")
        }

        let path = unwrapQuotedPath(text)
        guard let fileURL = fileURL(from: path) else {
            throw ReaderError.parserFailure("filePath 无效：\(path)")
        }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw ReaderError.parserFailure("filePath 不存在：\(fileURL.path)")
        }

        let fileData: Data
        do {
            fileData = try Data(contentsOf: fileURL)
        } catch {
            throw ReaderError.parserFailure("读取 filePath 失败：\(error.localizedDescription)")
        }
        guard let fileText = LoadedResponse.decodeText(from: fileData) else {
            throw ReaderError.parserFailure("filePath 内容无法解码为文本")
        }

        return LoadedResponse(
            finalURL: response.finalURL,
            statusCode: response.statusCode,
            headers: response.headers,
            rawData: fileData,
            text: fileText,
            runtimeEngine: response.runtimeEngine
        )
    }

    private func fileURL(from rawPath: String) -> URL? {
        let url: URL
        if rawPath.lowercased().hasPrefix("file://") {
            guard let parsedURL = URL(string: rawPath), parsedURL.isFileURL else {
                return nil
            }
            url = parsedURL
        } else if rawPath.hasPrefix("/") {
            url = URL(fileURLWithPath: rawPath)
        } else {
            url = URL(fileURLWithPath: rawPath, relativeTo: FileManager.default.temporaryDirectory)
        }

        let standardizedURL = url.standardizedFileURL.resolvingSymlinksInPath()
        guard isAllowedFileURL(standardizedURL) else {
            return nil
        }
        return standardizedURL
    }

    private func isAllowedFileURL(_ url: URL) -> Bool {
        let fileManager = FileManager.default
        let allowedRoots = [
            fileManager.temporaryDirectory,
            fileManager.urls(for: .documentDirectory, in: .userDomainMask).first,
            fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first,
            fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ]
            .compactMap { $0?.standardizedFileURL.resolvingSymlinksInPath().path }

        let path = url.path
        return allowedRoots.contains { root in
            path == root || path.hasPrefix(root + "/")
        }
    }

    private func unwrapQuotedPath(_ path: String) -> String {
        guard path.count >= 2 else { return path }
        if (path.hasPrefix("\"") && path.hasSuffix("\""))
            || (path.hasPrefix("'") && path.hasSuffix("'")) {
            return String(path.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return path
    }

    private func enforcesAPIFirstJSON(_ action: NormalizedSourceAction, runtimeParams: RuleRuntimeParams?) -> Bool {
        let formatType = normalizedResponseFormatType(action.responseFormatType)
        // When the source explicitly declares "json", respect it unconditionally —
        // falling back to HTML parsing for a JSON response is wasted work.
        if formatType == "json" {
            return true
        }
        guard ["2", "base64str", "data"].contains(formatType) else {
            return false
        }
        let lowerRequest = action.requestInfo.lowercased()
        if lowerRequest.contains("/api/") {
            return true
        }
        if runtimeParams?.queryInfo?.url?.lowercased().contains("/api/") == true {
            return true
        }
        let lowerHost = action.host.lowercased()
        return lowerHost.contains("/api/")
    }

    private func validated(fields: [String: String], actionID: String) throws -> [String: String] {
        switch actionID {
        case "chapterContent":
            if (fields["content"] ?? "").isEmpty {
                // 兼容老书源：content 规则缺失或失效时做一轮常见正文节点兜底提取。
                if let fallbackContent = fallbackHTMLContent(from: fields["__rawHTML"]), !fallbackContent.isEmpty {
                    var patched = fields
                    patched["content"] = fallbackContent
                    return patched
                }
                throw ReaderError.parserFailure("解析规则不匹配：缺少 content")
            }
        default:
            break
        }
        return fields
    }

    private func fallbackHTMLContent(from rawHTML: String?) -> String? {
        guard let rawHTML, !rawHTML.isEmpty else { return nil }
        guard let document = try? htmlXPathParser.document(html: rawHTML) else { return nil }

        let candidates: [(expression: String, weight: Int)] = [
            ("//*[@id='content']", 120),
            ("//*[@id='nr_content']", 120),
            ("//*[@id='chaptercontent']", 115),
            ("//*[@id='articlecontent']", 115),
            ("//*[@id='nr1']", 110),
            ("//*[@id='nr']", 95),
            ("//*[@id='txt']", 90),
            ("//*[@id='article']", 90),
            ("//*[contains(@id,'content') and not(contains(@id,'comment'))]", 95),
            ("//*[contains(@id,'nr_')]", 90),
            ("//*[contains(@class,'chapter-content')]", 95),
            ("//*[contains(@class,'read-content')]", 95),
            ("//*[contains(@class,'content') and not(contains(@class,'comment'))]", 85),
            ("//*[contains(@class,'article')]", 75),
            ("//*[contains(@class,'txt')]", 70),
            ("//*[contains(@class,'text')]", 65),
            ("//*[contains(@class,'nr')]", 65),
            ("//*[contains(@class,'read') and contains(@class,'con')]", 65),
            ("//article", 55),
            ("//main", 25)
        ]

        var bestHTML: String?
        var bestScore = Int.min
        for candidate in candidates {
            guard let nodes = try? htmlXPathParser.nodes(for: candidate.expression, in: document), !nodes.isEmpty else {
                continue
            }
            for node in nodes.prefix(8) {
                guard let rawValue = try? htmlXPathParser.firstString(for: ".", in: document, node: node, preferHTML: true)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                    !rawValue.isEmpty else {
                    continue
                }
                let textValue = (try? htmlXPathParser.firstString(for: "string(.)", in: document, node: node))?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let score = contentContainerScore(rawHTML: rawValue, text: textValue, baseWeight: candidate.weight)
                if score > bestScore {
                    bestScore = score
                    bestHTML = rawValue
                }
            }
        }
        guard bestScore >= 60 else { return nil }
        return bestHTML
    }

    private func contentContainerScore(rawHTML: String, text: String, baseWeight: Int) -> Int {
        let trimmedHTML = rawHTML.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHTML.isEmpty, !trimmedText.isEmpty else { return Int.min }
        guard !looksLikeWholeHTMLDocument(trimmedHTML) else { return Int.min }
        guard trimmedText.count >= 20 else { return Int.min }

        var score = baseWeight
        score += min(trimmedText.count / 20, 180)
        let cjkCount = trimmedText.unicodeScalars.filter {
            (0x4E00 ... 0x9FFF).contains(Int($0.value))
        }.count
        score += min(cjkCount / 8, 80)

        let lowerHTML = trimmedHTML.lowercased()
        let linkCount = max(lowerHTML.components(separatedBy: "<a ").count - 1, 0)
        score -= min(linkCount * 12, 160)
        let scriptCount = max(lowerHTML.components(separatedBy: "<script").count - 1, 0)
        score -= min(scriptCount * 25, 150)

        let navigationTokens = ["上一章", "下一章", "章节目录", "加入书签", "返回列表", "网站地图", "copyright"]
        for token in navigationTokens where lowerHTML.contains(token.lowercased()) {
            score -= 20
        }
        if lowerHTML.contains("id=\"nr_content\"") || lowerHTML.contains("id='nr_content'") {
            score += 35
        }
        if lowerHTML.contains("id=\"content\"") || lowerHTML.contains("id='content'") {
            score += 25
        }
        return score
    }

    private func looksLikeWholeHTMLDocument(_ html: String) -> Bool {
        let lower = html
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(120)
            .lowercased()
        return lower.contains("<!doctype") || lower.contains("<html")
    }

    private func normalizeRule(_ rule: String) -> String {
        var trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            return trimmed
        }
        let first = trimmed.first
        let last = trimmed.last
        let wrapped = (first == "'" && last == "'")
            || (first == "\"" && last == "\"")
            || (first == "`" && last == "`")
        if wrapped {
            trimmed.removeFirst()
            trimmed.removeLast()
            trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    private func fillRecordFallbacks(
        fields: inout [String: String],
        response: LoadedResponse,
        document: HTMLXPathDocument,
        node: xmlNodePtr?
    ) {
        if fields["bookName"]?.isEmpty != false && fields["title"]?.isEmpty != false {
            if let text = firstNonEmptyHTMLString(
                rules: ["//h1/text()", "//h2/text()", "//h3/text()", "//a/text()"],
                document: document,
                node: node
            ) {
                fields["bookName"] = text
            }
        }

        if fields["detailUrl"]?.isEmpty != false && fields["url"]?.isEmpty != false {
            if let href = firstNonEmptyHTMLString(rules: ["//a/@href"], document: document, node: node) {
                fields["detailUrl"] = href
            }
        }

        if fields["cover"]?.isEmpty != false {
            if let cover = firstNonEmptyHTMLString(rules: ["//img/@src", "//img/@data-original"], document: document, node: node) {
                fields["cover"] = cover
            }
        }

        if fields["url"]?.isEmpty != false, let detail = fields["detailUrl"] {
            fields["url"] = detail
        }

        if fields["detailUrl"]?.isEmpty != false,
           let url = fields["url"],
           !url.isEmpty {
            fields["detailUrl"] = url
        }

        if let detail = fields["detailUrl"], !detail.isEmpty {
            fields["detailUrl"] = urlNormalizerAbsolute(base: response.finalURL, path: detail)
        }
        if let url = fields["url"], !url.isEmpty {
            fields["url"] = urlNormalizerAbsolute(base: response.finalURL, path: url)
        }
        if let cover = fields["cover"], !cover.isEmpty {
            fields["cover"] = urlNormalizerAbsolute(base: response.finalURL, path: cover)
        }
    }

    private func fillJSONRecordFallbacks(fields: inout [String: String], record: Any) {
        guard let object = record as? [String: Any] ?? (record as? NSDictionary as? [String: Any]) else {
            return
        }

        func take(_ keys: [String]) -> String? {
            for key in keys {
                if let value = object[key] {
                    let text = stringifyJSONValue(value).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        return text
                    }
                }
            }
            return nil
        }

        if fields["bookName"]?.isEmpty != false {
            fields["bookName"] = take(["bookName", "title", "name", "book_name"])
        }
        if fields["title"]?.isEmpty != false {
            fields["title"] = fields["bookName"] ?? take(["title", "name", "book_name"])
        }
        if fields["detailUrl"]?.isEmpty != false {
            fields["detailUrl"] = take(["detailUrl", "url", "href", "link", "book_url"])
        }
        if fields["url"]?.isEmpty != false {
            fields["url"] = fields["detailUrl"] ?? take(["url", "detailUrl", "href", "link", "book_url"])
        }
        if fields["author"]?.isEmpty != false {
            fields["author"] = take(["author", "writer", "book_author", "authorName"])
        }
        if fields["cover"]?.isEmpty != false {
            fields["cover"] = take(["cover", "img", "image", "bookCover", "cover_url", "book_cover"])
        }
        if fields["desc"]?.isEmpty != false {
            fields["desc"] = take(["desc", "intro", "summary", "brief", "content", "book_intro"])
        }
        if fields["cat"]?.isEmpty != false {
            fields["cat"] = take(["cat", "category", "kind", "type"])
        }
        if fields["status"]?.isEmpty != false {
            fields["status"] = take(["status", "state", "bookStatus"])
        }
    }

    private func fillFieldFallbacksForSingleObject(
        fields: inout [String: String],
        actionID: String,
        action: NormalizedSourceAction,
        document: HTMLXPathDocument
    ) {
        if fields["title"]?.isEmpty != false, let name = fields["bookName"], !name.isEmpty {
            fields["title"] = name
        }
        if fields["bookName"]?.isEmpty != false, let title = fields["title"], !title.isEmpty {
            fields["bookName"] = title
        }

        if fields["title"]?.isEmpty != false {
            fields["title"] = firstNonEmptyHTMLString(
                rules: ["//h1/text()", "//h2/text()", "//meta[@property='og:title']/@content", "//title/text()"],
                document: document,
                node: nil
            )
        }
        if fields["bookName"]?.isEmpty != false {
            fields["bookName"] = fields["title"]
        }

        switch actionID {
        case "bookDetail":
            if fields["chapterListUrl"]?.isEmpty != false {
                fields["chapterListUrl"] = firstNonEmptyHTMLString(
                    rules: [
                        "//a[contains(@href,'catalog')]/@href",
                        "//a[contains(@href,'chapter')]/@href",
                        "//a[contains(@href,'list')]/@href",
                        "//meta[@property='og:novel:read_url']/@content",
                        "//link[@rel='canonical']/@href"
                    ],
                    document: document,
                    node: nil
                )
            }
            if fields["url"]?.isEmpty != false {
                fields["url"] = firstNonEmptyHTMLString(
                    rules: ["//link[@rel='canonical']/@href", "//meta[@property='og:url']/@content"],
                    document: document,
                    node: nil
                )
            }
        case "chapterList":
            // chapterList 的 nextPageUrl 只能在书源显式声明了 nextPageUrl 规则时才做兜底。
            // 否则很容易把正文页/导航页的“下一页”误当成目录分页，导致目录循环请求。
            if action.fieldMappings["nextPageUrl"] != nil,
               fields["nextPageUrl"]?.isEmpty != false {
                fields["nextPageUrl"] = firstNonEmptyHTMLString(
                    rules: [
                        "//link[@rel='next']/@href",
                        "//a[contains(@class,'next')]/@href",
                        "//a[contains(text(),'下一页')]/@href",
                        "//a[contains(text(),'下页')]/@href",
                        "//a[contains(translate(text(),'NEXT','next'),'next')]/@href",
                        "//*[@id='next']/@href"
                    ],
                    document: document,
                    node: nil
                )
            }
        case "chapterContent":
            if fields["title"]?.isEmpty != false {
                fields["title"] = firstNonEmptyHTMLString(
                    rules: [
                        "//h1/text()",
                        "//h2/text()",
                        "//h3/text()",
                        "//meta[@property='og:novel:chapter_name']/@content"
                    ],
                    document: document,
                    node: nil
                )
            }
            // 与 chapterList 保持一致：仅当书源显式提供了 nextPageUrl 规则时才兜底。
            // 否则容易把“下一章/目录”误判成正文续页，造成串章或乱序拼接。
            if action.fieldMappings["nextPageUrl"] != nil,
               fields["nextPageUrl"]?.isEmpty != false {
                fields["nextPageUrl"] = firstNonEmptyHTMLString(
                    rules: [
                        "//link[@rel='next']/@href",
                        "//a[contains(@class,'next')]/@href",
                        "//a[contains(text(),'下一页')]/@href",
                        "//a[contains(text(),'下页')]/@href",
                        "//a[contains(translate(text(),'NEXT','next'),'next')]/@href",
                        "//*[@id='next']/@href",
                        "//*[contains(@class,'prenext')]//a[last()]/@href"
                    ],
                    document: document,
                    node: nil
                )
            }
        default:
            break
        }
    }

    private func firstNonEmptyHTMLString(
        rules: [String],
        document: HTMLXPathDocument,
        node: xmlNodePtr?
    ) -> String? {
        for rule in rules {
            if let value = try? htmlXPathParser.firstString(for: rule, in: document, node: node),
               !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    private func urlNormalizerAbsolute(base: String, path: String) -> String {
        if path.hasPrefix("http://") || path.hasPrefix("https://") {
            return path
        }
        if path.hasPrefix("//") {
            return "https:" + path
        }
        if let url = URL(string: base),
           let absolute = URL(string: path, relativeTo: url)?.absoluteURL.absoluteString {
            return absolute
        }
        return path
    }

    private func urlNormalizerAbsoluteOptional(base: String, path: String?) -> String? {
        guard let path = path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else {
            return nil
        }
        return urlNormalizerAbsolute(base: base, path: path)
    }

    private func fallbackJSONString(for keys: [String], in json: Any, depth: Int = 0) -> String? {
        guard depth <= 8 else { return nil }

        if let object = json as? [String: Any] {
            for key in keys {
                if let value = object[key] {
                    let text = stringifyJSONValue(value).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        return text
                    }
                }
            }

            for value in object.values {
                if let nested = fallbackJSONString(for: keys, in: value, depth: depth + 1) {
                    return nested
                }
            }
            return nil
        }

        if let array = json as? [Any] {
            for value in array {
                if let nested = fallbackJSONString(for: keys, in: value, depth: depth + 1) {
                    return nested
                }
            }
            return nil
        }

        return nil
    }
}
