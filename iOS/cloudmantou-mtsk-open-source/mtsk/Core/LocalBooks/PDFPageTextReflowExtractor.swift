//
//  PDFPageTextReflowExtractor.swift
//  mtsk
//
//  Extracts reading-order reflowable paragraphs from a PDFPage's text layer,
//  joining soft-wrapped lines and de-hyphenating split English words so the text
//  can flow through MTSKCJKTypesetter and the native reader engine.
//

import CoreGraphics
import Foundation
import PDFKit

enum PDFPageTextReflowExtractor {
    private static let sentenceEndings: Set<Character> = [
        "。", "！", "？", "：", "；", "”", "’", "」", "』", "》", ")", "）", ".", "!", "?", ":"
    ]

    /// Extracts reflowed paragraph text for a single PDF page.
    /// Returns `nil` when the page has no selectable text layer (e.g. scanned image PDF).
    static func extractReflowText(from page: PDFPage) -> String? {
        let bounds = page.bounds(for: .cropBox)
        if let selection = page.selection(for: bounds) {
            let lineSelections = selection.selectionsByLine()
            if !lineSelections.isEmpty {
                let extracted = reflowLines(from: lineSelections, on: page, pageBounds: bounds)
                if !extracted.isEmpty {
                    return extracted
                }
            }
        }
        // Fallback to raw PDFPage.string when line selections are unavailable.
        guard let raw = page.string?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return reflowRawString(raw)
    }

    private struct LineItem {
        let text: String
        let rect: CGRect
    }

    private static func reflowLines(
        from selections: [PDFSelection],
        on page: PDFPage,
        pageBounds: CGRect
    ) -> String {
        var items: [LineItem] = []
        items.reserveCapacity(selections.count)

        for sel in selections {
            let raw = (sel.string ?? "")
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            let rect = sel.bounds(for: page)
            // Skip isolated tiny page numbers sitting in the very top/bottom 6% margin.
            if isLikelyHeaderOrFooterPageNumber(raw, rect: rect, pageBounds: pageBounds) {
                continue
            }
            items.append(LineItem(text: raw, rect: rect))
        }

        guard !items.isEmpty else { return "" }

        let heights = items.map(\.rect.height).filter { $0 > 1 }.sorted()
        let medianHeight = heights.isEmpty ? 14 : heights[heights.count / 2]
        let maxRight = items.map(\.rect.maxX).max() ?? pageBounds.maxX
        let minLeft = items.map(\.rect.minX).min() ?? pageBounds.minX
        let contentWidth = max(1, maxRight - minLeft)

        var paragraphs: [String] = []
        var current = items[0].text
        var previous = items[0]

        for item in items.dropFirst() {
            // PDF Y-coordinates grow upward, so next line below has smaller midY.
            let verticalGap = previous.rect.minY - item.rect.maxY
            let isLargeVerticalGap = verticalGap > medianHeight * 0.75 || verticalGap < -medianHeight * 2.0
            let isIndentedStart = (item.rect.minX - minLeft) > medianHeight * 1.15
            let previousEndedShort = (maxRight - previous.rect.maxX) > contentWidth * 0.22
            let previousEndedSentence = previous.text.last.map { sentenceEndings.contains($0) } ?? false

            let startsNewParagraph = isLargeVerticalGap || isIndentedStart || (previousEndedShort && previousEndedSentence)
            if startsNewParagraph {
                paragraphs.append(current)
                current = item.text
            } else {
                current = joinWrappedLines(current, next: item.text)
            }
            previous = item
        }
        paragraphs.append(current)
        return paragraphs.joined(separator: "\n")
    }

    static func reflowRawString(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized.components(separatedBy: "\n")
        var paragraphs: [String] = []
        var current = ""

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if !current.isEmpty {
                    paragraphs.append(current)
                    current = ""
                }
                continue
            }
            if current.isEmpty {
                current = trimmed
            } else if current.last.map({ sentenceEndings.contains($0) }) == true {
                paragraphs.append(current)
                current = trimmed
            } else {
                current = joinWrappedLines(current, next: trimmed)
            }
        }
        if !current.isEmpty {
            paragraphs.append(current)
        }
        return paragraphs.joined(separator: "\n")
    }

    static func joinWrappedLines(_ current: String, next: String) -> String {
        guard let last = current.last, let first = next.first else {
            return current + next
        }
        // De-hyphenate ASCII words broken across line wraps (e.g. "inter-" + "national" -> "international").
        if last == "-", isASCIILetter(first),
           current.count >= 2, isASCIILetter(current[current.index(current.endIndex, offsetBy: -2)]) {
            return String(current.dropLast()) + next
        }
        // Insert a space between two Latin/digit tokens, but not between CJK characters.
        if (isLatinOrDigit(last) || ",.;:!?)]”’".contains(last)) && isLatinOrDigit(first) {
            return current + " " + next
        }
        return current + next
    }

    private static func isLikelyHeaderOrFooterPageNumber(_ text: String, rect: CGRect, pageBounds: CGRect) -> Bool {
        guard text.count <= 6, text.allSatisfy({ $0.isNumber || $0 == "-" || $0 == "—" || $0 == " " }) else {
            return false
        }
        guard pageBounds.height > 1 else { return false }
        let nearBottom = (rect.maxY - pageBounds.minY) / pageBounds.height < 0.06
        let nearTop = (pageBounds.maxY - rect.minY) / pageBounds.height < 0.06
        return nearBottom || nearTop
    }

    private static func isASCIILetter(_ c: Character) -> Bool {
        guard let scalar = c.unicodeScalars.first, c.unicodeScalars.count == 1 else { return false }
        return (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
    }

    private static func isLatinOrDigit(_ c: Character) -> Bool {
        guard let scalar = c.unicodeScalars.first else { return false }
        return c.isNumber || (c.isLetter && (scalar.value <= 0x024F || (0x1E00...0x1EFF).contains(scalar.value)))
    }
}
