//
//  HTMLXPathParser.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Foundation
import libxml2
import OSLog
import SwiftSoup

/// Tracks whether a markup value still needs backend-specific detection or
/// already belongs to a parsed HTML/XML tree. Android keeps parser identity on
/// DOM objects, while strings returned by JavaScript are parsed afresh.
enum LegadoMarkupMode: Equatable {
    case auto
    case html
    case xml

    var isXML: Bool { self == .xml }

    func resolved(for text: String, detection: LegadoMarkupDetection) -> LegadoMarkupMode {
        guard self == .auto else { return self }
        return detection.detectXML(in: text) ? .xml : .html
    }
}

enum LegadoMarkupDetection {
    case jsoup
    case xpath

    func detectXML(in text: String) -> Bool {
        let candidate: String
        switch self {
        case .jsoup:
            // AnalyzeByJSoup checks the original string without trimming.
            candidate = text
        case .xpath:
            // AnalyzeByXPath trims before checking the XML declaration.
            candidate = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return candidate.lowercased().hasPrefix("<?xml")
    }
}

enum LegadoSelectedElementBackend: String {
    case css
    case xpath
}

struct HTMLSelectedElement {
    let html: String
    let innerHTML: String
    let backend: LegadoSelectedElementBackend
    /// The parser mode used to produce this fragment. XML fragments must be
    /// reparsed with the XML tree builder for chained output tokens.
    let markupMode: LegadoMarkupMode
    var isXML: Bool { markupMode == .xml }
    let text: String
    let attributes: [String: String]
    /// Android Jsoup exposes these as separate output tokens. They are kept
    /// alongside the serialized HTML so legacy selectors using the libxml2
    /// fallback retain the same metadata as standard CSS selectors.
    let ownText: String
    let textNodes: [String]
    let didDetectMalformedInlineNesting: Bool

    init(
        html: String,
        innerHTML: String? = nil,
        backend: LegadoSelectedElementBackend = .css,
        markupMode: LegadoMarkupMode = .html,
        isXML: Bool? = nil,
        text: String,
        attributes: [String: String],
        ownText: String = "",
        textNodes: [String] = [],
        didDetectMalformedInlineNesting: Bool = false
    ) {
        self.html = html
        self.innerHTML = innerHTML ?? html
        self.backend = backend
        self.markupMode = isXML.map { $0 ? .xml : .html } ?? markupMode
        self.text = text
        self.attributes = attributes
        self.ownText = ownText
        self.textNodes = textNodes
        self.didDetectMalformedInlineNesting = didDetectMalformedInlineNesting
    }
}

final class HTMLXPathDocument {
    fileprivate let documentPointer: htmlDocPtr
    fileprivate let sourceHTML: String
    let markupMode: LegadoMarkupMode
    let didDetectMalformedInlineNesting: Bool
    var isXML: Bool { markupMode == .xml }

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.mtsk.app",
        category: "LegadoHTMLParser"
    )

    init(
        html: String,
        markupMode: LegadoMarkupMode = .auto,
        detection: LegadoMarkupDetection = .xpath
    ) throws {
        self.sourceHTML = html
        let resolvedMarkupMode = markupMode.resolved(for: html, detection: detection)
        self.markupMode = resolvedMarkupMode
        let xmlDocument = resolvedMarkupMode.isXML
        let didDetectMalformedInlineNesting: Bool
        if !xmlDocument, case .jsoup = detection {
            didDetectMalformedInlineNesting = HTML5InlineNestingDetector.requiresRepair(html)
        } else {
            didDetectMalformedInlineNesting = false
        }
        self.didDetectMalformedInlineNesting = didDetectMalformedInlineNesting
        if didDetectMalformedInlineNesting {
            Self.logger.debug("Detected malformed inline nesting in Jsoup-mode HTML; retaining the legacy XPath tree")
        }
        xmlInitParser()
        let pointer: htmlDocPtr? = html.withCString { cString in
            if xmlDocument {
                let options = Int32(
                    XML_PARSE_RECOVER.rawValue
                        | XML_PARSE_NOERROR.rawValue
                        | XML_PARSE_NOWARNING.rawValue
                        | XML_PARSE_NONET.rawValue
                )
                return xmlReadMemory(cString, Int32(strlen(cString)), nil, "UTF-8", options)
            }
            let options = Int32(HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue)
            return htmlReadMemory(cString, Int32(strlen(cString)), nil, "UTF-8", options)
        }
        guard let pointer else {
            throw ReaderError.parserFailure("HTML 解析初始化失败")
        }
        self.documentPointer = pointer
    }

    deinit {
        xmlFreeDoc(documentPointer)
    }
}

/// Detects inline misnesting for diagnostics. Do not normalize this input until
/// SwiftSoup is proven to match the Android Jsoup tree for the affected rule.
private enum HTML5InlineNestingDetector {
    private static let inlineTags: Set<String> = [
        "a", "abbr", "acronym", "b", "big", "cite", "code", "del", "dfn", "em",
        "font", "i", "ins", "kbd", "label", "mark", "q", "s", "samp", "small",
        "span", "strike", "strong", "sub", "sup", "time", "tt", "u", "var"
    ]
    private static let rawTextTags: Set<String> = [
        "iframe", "noembed", "noframes", "plaintext", "script", "style", "textarea", "title", "xmp"
    ]

    static func requiresRepair(_ html: String) -> Bool {
        let bytes = Array(html.utf8)
        var offset = 0
        var openInlineTags: [String] = []
        var rawTextTag: String?

        while offset < bytes.count {
            if let activeRawTextTag = rawTextTag {
                guard let closingOffset = rawTextClosingOffset(in: bytes, tag: activeRawTextTag, from: offset) else {
                    return false
                }
                offset = closingOffset
                rawTextTag = nil
                continue
            }

            guard bytes[offset] == 60 else {
                offset += 1
                continue
            }

            if matches(bytes, at: offset, ascii: "<!--") {
                guard let commentEnd = sequenceEnd(bytes, at: offset + 4, ascii: "-->") else { return false }
                offset = commentEnd
                continue
            }

            var cursor = offset + 1
            if cursor < bytes.count, bytes[cursor] == 33 || bytes[cursor] == 63 {
                guard let end = tagEnd(in: bytes, from: cursor + 1) else { return false }
                offset = end + 1
                continue
            }

            var isClosingTag = false
            if cursor < bytes.count, bytes[cursor] == 47 {
                isClosingTag = true
                cursor += 1
            }
            while cursor < bytes.count, isASCIIWhitespace(bytes[cursor]) { cursor += 1 }
            let nameStart = cursor
            while cursor < bytes.count, isTagNameByte(bytes[cursor]) { cursor += 1 }
            guard cursor > nameStart,
                  let name = String(bytes: bytes[nameStart..<cursor], encoding: .utf8)?.lowercased(),
                  let end = tagEnd(in: bytes, from: cursor) else {
                offset += 1
                continue
            }

            if inlineTags.contains(name) {
                if isClosingTag {
                    if let matchingIndex = openInlineTags.lastIndex(of: name) {
                        if matchingIndex != openInlineTags.count - 1 { return true }
                        openInlineTags.removeLast()
                    }
                } else if !isSelfClosing(bytes, from: cursor, through: end) {
                    if name == "a", openInlineTags.contains("a") { return true }
                    openInlineTags.append(name)
                }
            }

            if !isClosingTag, rawTextTags.contains(name) {
                rawTextTag = name
            }
            offset = end + 1
        }
        return false
    }

    private static func rawTextClosingOffset(in bytes: [UInt8], tag: String, from start: Int) -> Int? {
        let closing = Array("</\(tag)".utf8)
        guard closing.count <= bytes.count, start <= bytes.count - closing.count else { return nil }
        for offset in start...(bytes.count - closing.count) {
            guard bytes[offset] == 60, bytes[offset + 1] == 47,
                  asciiEquals(bytes, range: offset..<(offset + closing.count), expected: closing) else {
                continue
            }
            let boundary = offset + closing.count
            if boundary == bytes.count || bytes[boundary] == 62 || bytes[boundary] == 47 || isASCIIWhitespace(bytes[boundary]) {
                return offset
            }
        }
        return nil
    }

    private static func tagEnd(in bytes: [UInt8], from start: Int) -> Int? {
        var quote: UInt8?
        guard start < bytes.count else { return nil }
        for offset in start..<bytes.count {
            let byte = bytes[offset]
            if let currentQuote = quote {
                if byte == currentQuote { quote = nil }
            } else if byte == 34 || byte == 39 {
                quote = byte
            } else if byte == 62 {
                return offset
            }
        }
        return nil
    }

    private static func isSelfClosing(_ bytes: [UInt8], from start: Int, through end: Int) -> Bool {
        guard start <= end else { return false }
        var cursor = end
        while cursor >= start, isASCIIWhitespace(bytes[cursor]) { cursor -= 1 }
        guard cursor >= start else { return false }
        return bytes[cursor] == 47
    }

    private static func sequenceEnd(_ bytes: [UInt8], at start: Int, ascii: String) -> Int? {
        let sequence = Array(ascii.utf8)
        guard sequence.count <= bytes.count, start <= bytes.count - sequence.count else { return nil }
        for offset in start...(bytes.count - sequence.count) where asciiEquals(
            bytes,
            range: offset..<(offset + sequence.count),
            expected: sequence
        ) {
            return offset + sequence.count
        }
        return nil
    }

    private static func matches(_ bytes: [UInt8], at offset: Int, ascii: String) -> Bool {
        let sequence = Array(ascii.utf8)
        guard offset + sequence.count <= bytes.count else { return false }
        return asciiEquals(bytes, range: offset..<(offset + sequence.count), expected: sequence)
    }

    private static func asciiEquals(_ bytes: [UInt8], range: Range<Int>, expected: [UInt8]) -> Bool {
        guard range.count == expected.count else { return false }
        for (offset, expectedByte) in zip(range, expected) {
            let actual = bytes[offset]
            let lowered = (65...90).contains(actual) ? actual + 32 : actual
            let loweredExpected = (65...90).contains(expectedByte) ? expectedByte + 32 : expectedByte
            if lowered != loweredExpected { return false }
        }
        return true
    }

    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 9 || byte == 10 || byte == 12 || byte == 13 || byte == 32
    }

    private static func isTagNameByte(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte)
            || (48...57).contains(byte) || byte == 45 || byte == 58 || byte == 95
    }
}

/// Keeps a selected XPath node attached to the document that owns it.
/// Android's JXNode evaluation preserves this identity across chained rules;
/// serializing the element and parsing it again would lose parent, ancestor,
/// and sibling axes. The document is retained for as long as the node is in
/// the rule chain, so the libxml node pointer remains valid.
final class HTMLXPathNodeIdentity {
    let document: HTMLXPathDocument
    let node: xmlNodePtr

    init(document: HTMLXPathDocument, node: xmlNodePtr) {
        self.document = document
        self.node = node
    }
}

struct HTMLXPathParser {
    private let cssSelectorConverter = CSSSelectorXPathConverter()
    private let selectorBackend: HTMLSelectorBackend

    init(selectorBackend: HTMLSelectorBackend = SwiftSoupHTMLSelectorBackend()) {
        self.selectorBackend = selectorBackend
    }

    func document(html: String) throws -> HTMLXPathDocument {
        try HTMLXPathDocument(html: html, detection: .xpath)
    }

    func document(html: String, isXML: Bool?) throws -> HTMLXPathDocument {
        let markupMode = isXML.map { $0 ? LegadoMarkupMode.xml : .html } ?? .auto
        return try document(html: html, markupMode: markupMode, detection: .xpath)
    }

    func document(
        html: String,
        markupMode: LegadoMarkupMode = .auto,
        detection: LegadoMarkupDetection = .xpath
    ) throws -> HTMLXPathDocument {
        try HTMLXPathDocument(html: html, markupMode: markupMode, detection: detection)
    }

    /// Returns the first element represented by a serialized fragment. HTML
    /// parsing inserts `html`/`body` wrappers, while XML keeps the document
    /// element directly. Android XPath field rules commonly use `./...` and
    /// must evaluate relative to that fragment root rather than the wrapper.
    func fragmentRootNode(in document: HTMLXPathDocument) -> xmlNodePtr? {
        if document.isXML {
            return xmlDocGetRootElement(document.documentPointer)
        }
        guard let html = xmlDocGetRootElement(document.documentPointer) else {
            return nil
        }
        var child = html.pointee.children
        while let current = child {
            let name = current.pointee.name.map { String(cString: $0) }?.lowercased()
            if name != "head", name != "body" {
                return current
            }
            child = current.pointee.next
        }
        if let body = html.pointee.children,
           let bodyNode = sequence(first: body, next: { $0.pointee.next }).first(where: {
               $0.pointee.name.map { String(cString: $0).lowercased() } == "body"
           }) {
            return bodyNode.pointee.children
        }
        return nil
    }

    func nodes(for expression: String, in document: HTMLXPathDocument, node: xmlNodePtr? = nil) throws -> [xmlNodePtr] {
        let object = try evaluate(expression: expression, in: document, node: node)
        defer { xmlXPathFreeObject(object) }

        guard let nodeSet = object.pointee.nodesetval, nodeSet.pointee.nodeNr > 0 else {
            return []
        }
        let count = Int(nodeSet.pointee.nodeNr)
        return (0 ..< count).compactMap { nodeSet.pointee.nodeTab[$0] }
    }

    func string(for expression: String, in document: HTMLXPathDocument, node: xmlNodePtr? = nil, preferHTML: Bool = false) throws -> String? {
        let object = try evaluate(expression: expression, in: document, node: node)
        defer { xmlXPathFreeObject(object) }

        if object.pointee.type == XPATH_NODESET, let nodeSet = object.pointee.nodesetval, nodeSet.pointee.nodeNr > 0 {
            let count = Int(nodeSet.pointee.nodeNr)
            let nodes = (0 ..< count).compactMap { nodeSet.pointee.nodeTab[$0] }
            if preferHTML {
                return nodes.compactMap {
                    serialize(
                        node: $0,
                        document: document.documentPointer,
                        isXML: document.isXML
                    ).map(jsoupNormalizedHTML)
                }
                    .joined(separator: "\n")
            }
            return nodes.compactMap { textContent(of: $0) }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
        }

        guard let raw = xmlXPathCastToString(object) else {
            return nil
        }
        defer { xmlFree(raw) }
        return String(cString: raw)
    }

    func firstString(for expression: String, in document: HTMLXPathDocument, node: xmlNodePtr? = nil, preferHTML: Bool = false) throws -> String? {
        let object = try evaluate(expression: expression, in: document, node: node)
        defer { xmlXPathFreeObject(object) }

        if object.pointee.type == XPATH_NODESET, let nodeSet = object.pointee.nodesetval, nodeSet.pointee.nodeNr > 0 {
            guard let first = nodeSet.pointee.nodeTab[0] else { return nil }
            if preferHTML {
                return serialize(
                    node: first,
                    document: document.documentPointer,
                    isXML: document.isXML
                )
                    .map(jsoupNormalizedHTML)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return textContent(of: first)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard let raw = xmlXPathCastToString(object) else {
            return nil
        }
        defer { xmlFree(raw) }
        return String(cString: raw).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func strings(for expression: String, in document: HTMLXPathDocument, node: xmlNodePtr? = nil, preferHTML: Bool = false) throws -> [String] {
        let object = try evaluate(expression: expression, in: document, node: node)
        defer { xmlXPathFreeObject(object) }

        if object.pointee.type == XPATH_NODESET,
           let nodeSet = object.pointee.nodesetval,
           nodeSet.pointee.nodeNr > 0 {
            let count = Int(nodeSet.pointee.nodeNr)
            let nodes = (0 ..< count).compactMap { nodeSet.pointee.nodeTab[$0] }
            let values: [String] = nodes.compactMap { node in
                if preferHTML {
                    return serialize(
                        node: node,
                        document: document.documentPointer,
                        isXML: document.isXML
                    )
                        .map(jsoupNormalizedHTML)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return textContent(of: node)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return values.filter { !$0.isEmpty }
        }

        guard let raw = xmlXPathCastToString(object) else {
            return []
        }
        defer { xmlFree(raw) }
        let value = String(cString: raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? [] : [value]
    }

    func elements(forCSSSelector selector: String, in document: HTMLXPathDocument) throws -> [HTMLSelectedElement] {
        // Android's legacy `text.foo` selector delegates to Jsoup's
        // getElementsContainingOwnText(), which is case-insensitive and
        // searches direct text nodes. It is not valid CSS (`text` would be
        // interpreted as a tag), so handle it before the standard CSS
        // adapter/XPath fallback.
        if let ownTextQuery = legacyOwnTextQuery(selector) {
            return try legacyOwnTextElements(
                containing: ownTextQuery,
                in: document.sourceHTML,
                isXML: document.isXML
            )
        }

        if selectorBackend.supports(selector: selector) {
            do {
                let selected = try selectorBackend.select(
                    selector: selector,
                    in: document.sourceHTML,
                    markupMode: document.markupMode
                )
                if !selected.isEmpty {
                    return selected
                }
            } catch {
                // Keep the existing libxml2 converter as a compatibility
                // fallback for malformed or non-standard source selectors.
            }
        }

        let xpath = cssSelectorConverter.xpath(for: selector)
        let nodes = try nodes(for: xpath, in: document)
        return nodes.compactMap { node in
            let html = serialize(
                node: node,
                document: document.documentPointer,
                isXML: document.isXML
            )?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let text = textContent(of: node)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !html.isEmpty || !text.isEmpty else { return nil }
            let metadata = soupMetadata(
                for: html,
                fallbackOwnText: text,
                isXML: document.isXML
            )
            let resolvedText = (metadata.text?.isEmpty == false ? metadata.text : nil) ?? text
            return HTMLSelectedElement(
                html: html,
                innerHTML: innerHTML(of: node, document: document.documentPointer, isXML: document.isXML),
                backend: .css,
                markupMode: document.markupMode,
                text: resolvedText,
                attributes: attributes(of: node),
                ownText: metadata.ownText,
                textNodes: metadata.textNodes,
                didDetectMalformedInlineNesting: document.didDetectMalformedInlineNesting
            )
        }
    }

    func elements(
        forXPathExpression expression: String,
        in document: HTMLXPathDocument,
        node: xmlNodePtr? = nil
    ) throws -> [HTMLSelectedElement] {
        try nodes(for: expression, in: document, node: node).compactMap { selectedElement(
            for: $0,
            in: document,
            backend: .xpath
        ) }
    }

    private func legacyOwnTextQuery(_ selector: String) -> String? {
        let trimmed = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "text."
        guard trimmed.count > prefix.count,
              trimmed.lowercased().hasPrefix(prefix) else {
            return nil
        }
        return String(trimmed.dropFirst(prefix.count))
    }

    private func legacyOwnTextElements(
        containing query: String,
        in html: String,
        isXML: Bool = false
    ) throws -> [HTMLSelectedElement] {
        let parseKind: HTMLDocumentParseKind = isXML ? .xmlDocument : .htmlBodyFragment
        return try HTMLDocumentCache.shared.withDocument(html: html, kind: parseKind) { soup in
            let selected = try soup.getElementsContainingOwnText(query).array()
            return selected.compactMap { element in
                let outerHTML = (try? element.outerHtml().trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
                let text = (try? element.text().trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
                guard !outerHTML.isEmpty || !text.isEmpty else { return nil }

                var attributes: [String: String] = [:]
                if let rawAttributes = element.getAttributes() {
                    for attribute in rawAttributes.asList() {
                        attributes[attribute.getKey()] = attribute.getValue()
                    }
                }
                let ownText = element.ownText().trimmingCharacters(in: .whitespacesAndNewlines)
                let textNodes = element.textNodes()
                    .map { $0.text().trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                return HTMLSelectedElement(
                    html: outerHTML,
                    innerHTML: (try? element.html()) ?? "",
                    backend: .css,
                    markupMode: isXML ? .xml : .html,
                    text: text,
                    attributes: attributes,
                    ownText: ownText,
                    textNodes: textNodes,
                    didDetectMalformedInlineNesting: !isXML && HTML5InlineNestingDetector.requiresRepair(html)
                )
            }
        }
    }

    /// Selects standard CSS and returns the requested Legado output value.
    /// `nil` means the selector belongs to a legacy grammar or did not match;
    /// callers can then use the existing XPath path unchanged.
    func cssValues(
        selector: String,
        output: String,
        in document: HTMLXPathDocument
    ) throws -> [String]? {
        if let ownTextQuery = legacyOwnTextQuery(selector) {
            let elements = try legacyOwnTextElements(
                containing: ownTextQuery,
                in: document.sourceHTML,
                isXML: document.isXML
            )
            guard !elements.isEmpty else { return nil }
            return try outputValues(output: output, for: elements)
        }

        guard selectorBackend.supports(selector: selector) else { return nil }
        let elements = try selectorBackend.select(
            selector: selector,
            in: document.sourceHTML,
            markupMode: document.markupMode
        )
        guard !elements.isEmpty else { return nil }

        return try outputValues(output: output, for: elements)
    }

    /// Applies a final JSoup output token to the first root element in a
    /// fragment. Legacy `class./tag./id.` selectors use libxml2 for selection,
    /// but their final output still follows the same Android Jsoup contract.
    func rootOutputValues(
        output: String,
        in document: HTMLXPathDocument
    ) throws -> [String]? {
        // Android's Jsoup Element.outerHtml() keeps the source fragment's
        // inline layout. SwiftSoup's default pretty-printer inserts
        // indentation/newlines around block nodes, which changes Java
        // getter results for @html/@all. Disable formatting only for this
        // root-output path; ordinary selector serialization keeps its
        // existing backend settings.
        let parseKind: HTMLDocumentParseKind = document.isXML ? .xmlDocument : .htmlBodyFragmentNoPrettyPrint
        let elements: [HTMLSelectedElement]? = try HTMLDocumentCache.shared.withDocument(
            html: document.sourceHTML,
            kind: parseKind
        ) { parsed in
            let rootElements: [Element]
            if document.isXML {
                rootElements = parsed.children().array()
            } else {
                guard let body = parsed.body() else { return nil }
                rootElements = body.children().array()
            }
            return rootElements.map { element in
                let html = (try? element.outerHtml()) ?? ""
                let text = (try? element.text()) ?? ""
                let ownText = element.ownText()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let textNodes = element.textNodes()
                    .map { $0.text().trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                var attributes: [String: String] = [:]
                if let rawAttributes = element.getAttributes() {
                    for attribute in rawAttributes.asList() {
                        attributes[attribute.getKey()] = attribute.getValue()
                    }
                }
                return HTMLSelectedElement(
                    html: html,
                    innerHTML: (try? element.html()) ?? "",
                    backend: .css,
                    markupMode: document.markupMode,
                    text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                    attributes: attributes,
                    ownText: ownText,
                    textNodes: textNodes,
                    didDetectMalformedInlineNesting: document.didDetectMalformedInlineNesting
                )
            }
        }
        guard let elements, !elements.isEmpty else { return nil }
        return try outputValues(output: output, for: elements)
    }

    private func outputValues(
        output rawOutput: String,
        for elements: [HTMLSelectedElement]
    ) throws -> [String] {
        let output = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)

        switch output {
        case "text":
            return elements.map(\.text).filter { !$0.isEmpty }
        case "textNodes":
            return elements
                .map { $0.textNodes.joined(separator: "\n") }
                .filter { !$0.isEmpty }
        case "ownText":
            return elements.map(\.ownText).filter { !$0.isEmpty }
        case "html":
            let value = jsoupNormalizedHTML(try sanitizedOuterHTML(for: elements))
            return value.isEmpty ? [] : [value]
        case "all":
            let value = elements.map(\.html).joined(separator: "\n")
            return value.isEmpty ? [] : [value]
        default:
            // Android AnalyzeByJSoup.getResultLast() treats an attribute
            // output as a value list: blank values are ignored and the first
            // occurrence of each raw value wins.  Keep the raw value for
            // parity (URL resolution happens at the getter boundary), while
            // using trimmed whitespace only to decide whether it is blank.
            var seen = Set<String>()
            return elements.compactMap { element in
                let value = element.attributes[output] ?? ""
                guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      seen.insert(value).inserted else {
                    return nil
                }
                return value
            }
        }
    }

    private func evaluate(expression: String, in document: HTMLXPathDocument, node: xmlNodePtr?) throws -> xmlXPathObjectPtr {
        guard let context = xmlXPathNewContext(document.documentPointer) else {
            throw ReaderError.parserFailure("无法创建 XPath context")
        }
        defer { xmlXPathFreeContext(context) }
        context.pointee.node = node ?? xmlDocGetRootElement(document.documentPointer)

        let scopedExpression: String
        if node != nil {
            let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("//") {
                scopedExpression = "." + trimmed
            } else {
                scopedExpression = expression
            }
        } else {
            scopedExpression = expression
        }

        guard let object = scopedExpression.withCString({ cString in
            cString.withMemoryRebound(to: xmlChar.self, capacity: scopedExpression.utf8.count + 1) {
                xmlXPathEvalExpression($0, context)
            }
        }) else {
            throw ReaderError.parserFailure("XPath 执行失败：\(scopedExpression)")
        }
        return object
    }

    private func textContent(of node: xmlNodePtr) -> String? {
        guard let content = xmlNodeGetContent(node) else {
            return nil
        }
        defer { xmlFree(content) }
        return String(cString: content)
    }

    private func selectedElement(
        for node: xmlNodePtr,
        in document: HTMLXPathDocument,
        backend: LegadoSelectedElementBackend
    ) -> HTMLSelectedElement? {
        let html = serialize(
            node: node,
            document: document.documentPointer,
            isXML: document.isXML
        )?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let text = textContent(of: node)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !html.isEmpty || !text.isEmpty else { return nil }
        let metadata = soupMetadata(
            for: html,
            fallbackOwnText: text,
            isXML: document.isXML
        )
        return HTMLSelectedElement(
            html: html,
            innerHTML: innerHTML(of: node, document: document.documentPointer, isXML: document.isXML),
            backend: backend,
            markupMode: document.markupMode,
            text: text,
            attributes: attributes(of: node),
            ownText: metadata.ownText,
            textNodes: metadata.textNodes,
            didDetectMalformedInlineNesting: document.didDetectMalformedInlineNesting
        )
    }

    /// Android's Jsoup html getter differs from libxml's raw dump in three
    /// ways observable on the staged rule full-text oracle (corpus18 p1-p4):
    /// it emits html5 `<br>` regardless of the source `<br />` variant,
    /// prints a pretty line break after every `<br>`, and leaves no leading
    /// space before text that starts inside `<p>`. libxml keeps the raw
    /// source bytes, so normalize the getter result to the Jsoup contract
    /// at the preferHTML serialization boundary.
    private func jsoupNormalizedHTML(_ html: String) -> String {
        var normalized = html
            .replacingOccurrences(of: "<br />", with: "<br>")
            .replacingOccurrences(of: "<br/>", with: "<br>")
            .replacingOccurrences(of: "<p> ", with: "<p>")
        // Jsoup's pretty printer emits a line break after `<br>`; an
        // existing newline is left untouched.
        if let afterBR = try? NSRegularExpression(pattern: "<br>(?!\\n)") {
            let range = NSRange(normalized.startIndex ..< normalized.endIndex, in: normalized)
            normalized = afterBR.stringByReplacingMatches(
                in: normalized,
                range: range,
                withTemplate: "<br>\n "
            )
        }
        return normalized
    }

    private func innerHTML(of node: xmlNodePtr, document: htmlDocPtr, isXML: Bool) -> String {
        var output = ""
        var child = node.pointee.children
        while let current = child {
            if let serialized = serialize(node: current, document: document, isXML: isXML) {
                output += serialized
            }
            child = current.pointee.next
        }
        return output
    }

    private func serialize(node: xmlNodePtr, document: htmlDocPtr, isXML: Bool) -> String? {
        guard let buffer = xmlBufferCreate() else {
            return nil
        }
        defer { xmlBufferFree(buffer) }
        if isXML {
            xmlNodeDump(buffer, document, node, 0, 0)
        } else {
            htmlNodeDump(buffer, document, node)
        }
        guard let content = xmlBufferContent(buffer) else {
            return nil
        }
        return String(cString: content)
    }

    private func attributes(of node: xmlNodePtr) -> [String: String] {
        var result: [String: String] = [:]
        var property = node.pointee.properties
        while let current = property {
            if let name = current.pointee.name {
                let key = String(cString: name)
                if let value = xmlNodeListGetString(node.pointee.doc, current.pointee.children, 1) {
                    result[key] = String(cString: value)
                    xmlFree(value)
                } else {
                    result[key] = ""
                }
            }
            property = current.pointee.next
        }
        return result
    }

    private func soupMetadata(
        for html: String,
        fallbackOwnText: String,
        isXML: Bool
    ) -> (text: String?, ownText: String, textNodes: [String]) {
        let parseKind: HTMLDocumentParseKind = isXML ? .xmlDocument : .htmlBodyFragment
        let result = try? HTMLDocumentCache.shared.withDocument(html: html, kind: parseKind) { document -> (text: String?, ownText: String, textNodes: [String]) in
            let element: Element?
            if isXML {
                element = document.children().first()
            } else {
                element = document.body()?.children().first()
            }
            guard let element else {
                return (nil, fallbackOwnText, [])
            }
            let text = (try? element.text())?.trimmingCharacters(in: .whitespacesAndNewlines)
            let ownText = element.ownText().trimmingCharacters(in: .whitespacesAndNewlines)
            let textNodes = element.textNodes()
                .map { $0.text().trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return (text, ownText, textNodes)
        }
        return result ?? (nil, fallbackOwnText, [])
    }

    private func sanitizedOuterHTML(for elements: [HTMLSelectedElement]) throws -> String {
        let sanitized = try elements.compactMap { element -> String? in
            let document = try parseSoupDocument(element.html, isXML: element.isXML)
            if !element.isXML {
                document.outputSettings().prettyPrint(pretty: false)
            }
            // Keep selectors separate: Android removes both element types
            // independently and this also avoids relying on CSS group
            // parsing in older SwiftSoup releases.
            try document.select("script").remove()
            try document.select("style").remove()
            if element.isXML {
                return try document.children().outerHtml()
            }
            return try document.body()?.children().outerHtml()
        }
        return sanitized.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func parseSoupDocument(_ html: String, isXML: Bool) throws -> Document {
        if isXML {
            return try SwiftSoup.parse(html, "", Parser.xmlParser())
        }
        return try SwiftSoup.parseBodyFragment(html, "")
    }
}
