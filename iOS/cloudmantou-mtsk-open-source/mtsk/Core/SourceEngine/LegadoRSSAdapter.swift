//
//  LegadoRSSAdapter.swift
//  mtsk
//
//  Created by Codex on 2026/5/8.
//

import Foundation

enum LegadoRSSEntryKind {
    case article
    case book
    case media
}

struct LegadoRSSEntry: Identifiable, Sendable {
    let id: String
    let title: String
    let link: String?
    let description: String?
    let content: String?
    let pubDate: Date?
    let imageURL: String?
    let enclosureURL: String?
    let enclosureType: String?
    let author: String?
    let categories: [String]
    let kind: LegadoRSSEntryKind
}

struct LegadoRSSFeedInfo: Sendable {
    let title: String
    let description: String?
    let link: String?
    let imageURL: String?
    let lastBuildDate: Date?
    let entries: [LegadoRSSEntry]
}

enum LegadoRSSAdapterError: Error, LocalizedError {
    case invalidFeed(String)
    case noItems
    case networkError(Error)
    case parseError(String)

    var errorDescription: String? {
        switch self {
        case .invalidFeed(let message): return "无效 RSS/ATOM 格式：\(message)"
        case .noItems: return "Feed 中没有条目"
        case .networkError(let error): return "网络错误：\(error.localizedDescription)"
        case .parseError(let message): return "解析错误：\(message)"
        }
    }
}

final class LegadoRSSAdapter {
    enum RSSType {
        case rss2
        case atom
    }

    static func parse(xmlData: Data) throws -> LegadoRSSFeedInfo {
        guard !xmlData.isEmpty else { throw LegadoRSSAdapterError.invalidFeed("数据为空") }
        let root = try RSSXMLTreeParser.parse(data: xmlData)
        switch normalizedName(root.name) {
        case "rss":
            return try parseRSS2(root)
        case "feed":
            return try parseATOM(root)
        case "rdf", "rdf:rdf":
            return try parseRSS1(root)
        default:
            throw LegadoRSSAdapterError.invalidFeed("未知根元素: \(root.name)")
        }
    }

    static func load(from url: URL) async throws -> LegadoRSSFeedInfo {
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            return try parse(xmlData: data)
        } catch let error as LegadoRSSAdapterError {
            throw error
        } catch {
            throw LegadoRSSAdapterError.networkError(error)
        }
    }

    static func detectFormat(xmlData: Data) -> RSSType? {
        guard let text = String(data: xmlData, encoding: .utf8)?.lowercased() else { return nil }
        if text.contains("<rss") || text.contains("<rdf:rdf") { return .rss2 }
        if text.contains("<feed") { return .atom }
        return nil
    }

    private static func parseRSS2(_ rssRoot: RSSXMLNode) throws -> LegadoRSSFeedInfo {
        guard let channel = rssRoot.elements(forName: "channel").first else {
            throw LegadoRSSAdapterError.noItems
        }
        return LegadoRSSFeedInfo(
            title: textValue(channel, key: "title") ?? "Untitled",
            description: textValue(channel, key: "description"),
            link: textValue(channel, key: "link"),
            imageURL: extractImageURL(channel),
            lastBuildDate: parseDate(textValue(channel, key: "lastBuildDate")),
            entries: parseItems(channel.elements(forName: "item"))
        )
    }

    private static func parseRSS1(_ rdfRoot: RSSXMLNode) throws -> LegadoRSSFeedInfo {
        LegadoRSSFeedInfo(
            title: textValue(rdfRoot, key: "channel/title") ?? textValue(rdfRoot, key: "title") ?? "Untitled",
            description: textValue(rdfRoot, key: "channel/description"),
            link: textValue(rdfRoot, key: "channel/link"),
            imageURL: extractImageURL(rdfRoot),
            lastBuildDate: nil,
            entries: parseItems(rdfRoot.elements(forName: "item"))
        )
    }

    private static func parseATOM(_ feedRoot: RSSXMLNode) throws -> LegadoRSSFeedInfo {
        LegadoRSSFeedInfo(
            title: textValue(feedRoot, key: "title") ?? "Untitled",
            description: textValue(feedRoot, key: "subtitle") ?? textValue(feedRoot, key: "tagline"),
            link: findAlternateLink(feedRoot),
            imageURL: textValue(feedRoot, key: "logo") ?? textValue(feedRoot, key: "icon"),
            lastBuildDate: parseDate(textValue(feedRoot, key: "updated")),
            entries: parseAtomEntries(feedRoot.elements(forName: "entry"))
        )
    }

    private static func parseItems(_ items: [RSSXMLNode]) -> [LegadoRSSEntry] {
        items.map { item in
            let link = resolveLink(item)
            let guid = textValue(item, key: "guid") ?? link ?? UUID().uuidString
            let enclosureType = attributeValue(item, childKey: "enclosure", attr: "type")
            let kind: LegadoRSSEntryKind = (enclosureType?.hasPrefix("audio/") == true
                || enclosureType?.hasPrefix("video/") == true
                || hasEnclosure(item)) ? .media : .article
            return LegadoRSSEntry(
                id: guid,
                title: stripCDATA(textValue(item, key: "title") ?? ""),
                link: link,
                description: extractDescription(item),
                content: textValue(item, key: "content:encoded") ?? textValue(item, key: "content"),
                pubDate: parseDate(textValue(item, key: "pubDate")),
                imageURL: extractItemImages(item).first,
                enclosureURL: attributeValue(item, childKey: "enclosure", attr: "url"),
                enclosureType: enclosureType,
                author: textValue(item, key: "dc:creator") ?? textValue(item, key: "author"),
                categories: item.elements(forName: "category").compactMap { $0.text.nonBlank },
                kind: kind
            )
        }
    }

    private static func parseAtomEntries(_ entries: [RSSXMLNode]) -> [LegadoRSSEntry] {
        entries.map { entry in
            let enclosureType = attributeValue(entry, childKey: "link", attr: "type", filterRel: "enclosure")
            let kind: LegadoRSSEntryKind = (enclosureType?.hasPrefix("audio/") == true
                || enclosureType?.hasPrefix("video/") == true) ? .media : .article
            return LegadoRSSEntry(
                id: textValue(entry, key: "id") ?? UUID().uuidString,
                title: stripCDATA(textValue(entry, key: "title") ?? ""),
                link: findEntryLink(entry),
                description: textValue(entry, key: "summary"),
                content: textValue(entry, key: "content"),
                pubDate: parseDate(textValue(entry, key: "updated") ?? textValue(entry, key: "published")),
                imageURL: extractItemImages(entry).first,
                enclosureURL: findEnclosureLink(entry),
                enclosureType: enclosureType,
                author: textValue(entry, key: "author/name") ?? textValue(entry, key: "author"),
                categories: entry.elements(forName: "category").compactMap { attributeValue($0, attr: "term") },
                kind: kind
            )
        }
    }

    private static func textValue(_ element: RSSXMLNode, key: String) -> String? {
        if key.contains("/") {
            let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
            guard let first = parts.first,
                  let child = element.elements(forName: first).first else { return nil }
            return parts.count > 1 ? textValue(child, key: parts[1]) : child.text.nonBlank
        }
        return element.elements(forName: key).first?.text.nonBlank
    }

    private static func attributeValue(
        _ element: RSSXMLNode,
        childKey: String? = nil,
        attr: String,
        filterRel: String? = nil
    ) -> String? {
        let targets = childKey.map { element.elements(forName: $0) } ?? [element]
        for target in targets {
            if let filterRel {
                let rel = target.attribute("rel")?.lowercased()
                if rel == filterRel { return target.attribute(attr) }
            } else if let value = target.attribute(attr) {
                return value
            }
        }
        return nil
    }

    private static func resolveLink(_ item: RSSXMLNode) -> String? {
        if let guid = item.elements(forName: "guid").first,
           guid.attribute("isPermaLink")?.lowercased() == "true",
           let value = guid.text.nonBlank {
            return value
        }
        return textValue(item, key: "link")
    }

    private static func findAlternateLink(_ element: RSSXMLNode) -> String? {
        for link in element.elements(forName: "link") {
            let rel = link.attribute("rel")?.lowercased() ?? "alternate"
            if rel == "alternate" || rel.isEmpty { return link.attribute("href") ?? link.text.nonBlank }
        }
        return element.attribute("href")
    }

    private static func findEntryLink(_ entry: RSSXMLNode) -> String? {
        for link in entry.elements(forName: "link") {
            let rel = link.attribute("rel")?.lowercased() ?? "alternate"
            if rel == "alternate" || rel == "edit" || rel.isEmpty { return link.attribute("href") ?? link.text.nonBlank }
        }
        return nil
    }

    private static func findEnclosureLink(_ entry: RSSXMLNode) -> String? {
        entry.elements(forName: "link").first { $0.attribute("rel")?.lowercased() == "enclosure" }?.attribute("href")
    }

    private static func hasEnclosure(_ item: RSSXMLNode) -> Bool {
        item.elements(forName: "enclosure").contains { $0.attribute("url")?.isEmpty == false }
    }

    private static func extractDescription(_ item: RSSXMLNode) -> String? {
        if let description = textValue(item, key: "description") { return stripCDATA(description) }
        return textValue(item, key: "summary")
    }

    private static func extractImageURL(_ parent: RSSXMLNode) -> String? {
        if let image = parent.elements(forName: "image").first,
           let url = textValue(image, key: "url") {
            return url
        }
        if let image = parent.elements(forName: "itunes:image").first,
           let href = image.attribute("href") {
            return href
        }
        if let thumbnail = parent.elements(forName: "media:thumbnail").first,
           let url = thumbnail.attribute("url") {
            return url
        }
        return nil
    }

    private static func extractItemImages(_ item: RSSXMLNode) -> [String] {
        var urls: [String] = []
        if let type = attributeValue(item, childKey: "enclosure", attr: "type"),
           type.hasPrefix("image/"),
           let url = attributeValue(item, childKey: "enclosure", attr: "url") {
            urls.append(url)
        }
        let mediaNodes = item.elements(forName: "media:thumbnail") + item.elements(forName: "media:content")
        for media in mediaNodes {
            if let url = media.attribute("url") {
                urls.append(url)
            }
        }
        return urls
    }

    private static func parseDate(_ raw: String?) -> Date? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: value) { return date }
        let patterns = [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "yyyy-MM-dd'T'HH:mm:ssZ",
            "yyyy-MM-dd'T'HH:mm:ss.SSSZ",
            "yyyy-MM-dd HH:mm:ss"
        ]
        for pattern in patterns {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = pattern
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }

    private static func stripCDATA(_ value: String) -> String {
        var result = value
        if result.hasPrefix("<![CDATA[") && result.hasSuffix("]]>") {
            result = String(result.dropFirst(9).dropLast(3))
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

private final class RSSXMLNode {
    let name: String
    let attributes: [String: String]
    var text: String = ""
    var children: [RSSXMLNode] = []

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    func elements(forName requestedName: String) -> [RSSXMLNode] {
        let target = requestedName.lowercased()
        return children.filter { node in
            let current = node.name.lowercased()
            return current == target || current.split(separator: ":").last.map(String.init) == target
        }
    }

    func attribute(_ key: String) -> String? {
        attributes.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
    }
}

private final class RSSXMLTreeParser: NSObject, XMLParserDelegate {
    private var stack: [RSSXMLNode] = []
    private var root: RSSXMLNode?
    private var parseError: Error?

    static func parse(data: Data) throws -> RSSXMLNode {
        let delegate = RSSXMLTreeParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), let root = delegate.root else {
            if let error = parser.parserError ?? delegate.parseError {
                throw LegadoRSSAdapterError.parseError(error.localizedDescription)
            }
            throw LegadoRSSAdapterError.invalidFeed("解析失败")
        }
        return root
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let node = RSSXMLNode(name: qName ?? elementName, attributes: attributeDict)
        if let parent = stack.last {
            parent.children.append(node)
        } else {
            root = node
        }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.text += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if let last = stack.last {
            last.text = last.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        _ = stack.popLast()
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        self.parseError = parseError
    }
}

private extension String {
    var nonBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
