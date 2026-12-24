//
//  HTMLSelectorBackend.swift
//  mtsk
//
//  SwiftSoup-backed CSS selection for the Legado compatibility layer.
//

import Foundation
import SwiftSoup

protocol HTMLSelectorBackend {
    var name: String { get }

    /// Returns whether the backend understands the selector grammar without
    /// applying Legado's legacy rule prefixes or output suffixes.
    func supports(selector: String) -> Bool

    func select(selector: String, in html: String) throws -> [HTMLSelectedElement]

    func select(
        selector: String,
        in html: String,
        markupMode: LegadoMarkupMode
    ) throws -> [HTMLSelectedElement]
}

extension HTMLSelectorBackend {
    func select(
        selector: String,
        in html: String,
        markupMode: LegadoMarkupMode
    ) throws -> [HTMLSelectedElement] {
        try select(selector: selector, in: html)
    }
}

/// SwiftSoup is intentionally isolated behind this adapter. The rest of the
/// parser continues to use libxml2 for XPath and falls back to the existing
/// converter for selectors that are not ordinary CSS.
struct SwiftSoupHTMLSelectorBackend: HTMLSelectorBackend {
    let name = "SwiftSoup"

    func supports(selector: String) -> Bool {
        let value = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty,
              !value.hasPrefix("/"),
              !value.lowercased().hasPrefix("class."),
              !value.lowercased().hasPrefix("id."),
              !value.lowercased().hasPrefix("tag."),
              !value.lowercased().hasPrefix("text.") else {
            return false
        }

        // `@` separates Legado selector output fields and is not CSS syntax.
        // Prefixes such as `children` are handled by the compatibility parser.
        if value.contains("@") || ["children", "child", ">"].contains(value) {
            return false
        }
        return true
    }

    func select(selector: String, in html: String) throws -> [HTMLSelectedElement] {
        try select(selector: selector, in: html, markupMode: .html)
    }

    func select(
        selector: String,
        in html: String,
        markupMode: LegadoMarkupMode
    ) throws -> [HTMLSelectedElement] {
        let resolvedMarkupMode = markupMode.resolved(for: html, detection: .jsoup)
        let parseKind: HTMLDocumentParseKind = resolvedMarkupMode.isXML ? .xmlDocument : .htmlDocument
        return try HTMLDocumentCache.shared.withDocument(html: html, kind: parseKind) { document in
            let elements = try document.select(selector)
            return try elements.array().compactMap { element in
                let outerHTML = try element.outerHtml().trimmingCharacters(in: .whitespacesAndNewlines)
                let innerHTML = try element.html()
                // Android AnalyzeByJSoup delegates text output to Jsoup's
                // Element.text(), which normalises whitespace and inserts the
                // same block-element separators. Keep that behaviour instead of
                // concatenating raw text nodes.
                let text = try element.text()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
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
                    innerHTML: innerHTML,
                    backend: .css,
                    markupMode: resolvedMarkupMode,
                    text: text,
                    attributes: attributes,
                    ownText: ownText,
                    textNodes: textNodes
                )
            }
        }
    }
}
