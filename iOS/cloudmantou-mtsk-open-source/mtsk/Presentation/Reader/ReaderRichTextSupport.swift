//
//  ReaderRichTextSupport.swift
//  mtsk
//
//  Created by Codex on 2026/5/4.
//

import Foundation

#if canImport(UIKit)
import UIKit

enum ReaderAttributedTextFormatter {
    static func makeDisplayAttributedString(
        text: String,
        attributedText: ReaderAttributedText?,
        pageRange: ReaderPageRange? = nil,
        fontName: String,
        fontSize: CGFloat,
        lineSpacing: CGFloat,
        alignment: NSTextAlignment,
        typography: ReaderTypographySettings = .standardReader,
        textColor: UIColor? = nil,
        cacheKey: String? = nil
    ) -> NSAttributedString {
        if let cacheKey,
           let cached = ReaderPreparedAttributedTextCache.shared.attributedText(for: cacheKey) {
            return cached
        }

        let base = baseAttributedString(
            text: text,
            attributedText: attributedText,
            pageRange: pageRange
        )
        let mutable = NSMutableAttributedString(attributedString: base)
        applyReaderPreferences(
            to: mutable,
            fontName: fontName,
            fontSize: fontSize,
            lineSpacing: lineSpacing,
            alignment: alignment,
            typography: typography,
            textColor: textColor
        )
        let resolved = mutable.copy() as? NSAttributedString ?? NSAttributedString(attributedString: mutable)
        if let cacheKey {
            ReaderPreparedAttributedTextCache.shared.store(resolved, for: cacheKey)
        }
        return resolved
    }

    private static func baseAttributedString(
        text: String,
        attributedText: ReaderAttributedText?,
        pageRange: ReaderPageRange?
    ) -> NSAttributedString {
        if let attributedText, attributedText.string == text {
            if let pageRange {
                return attributedText.attributedSubstring(for: pageRange)
            }
            return attributedText.copyAttributedString()
        }

        if let pageRange {
            return NSAttributedString(string: pageRange.text(in: text as NSString))
        }
        return NSAttributedString(string: text)
    }

    private static func applyReaderPreferences(
        to attributed: NSMutableAttributedString,
        fontName: String,
        fontSize: CGFloat,
        lineSpacing: CGFloat,
        alignment: NSTextAlignment,
        typography: ReaderTypographySettings,
        textColor: UIColor?
    ) {
        let fullRange = NSRange(location: 0, length: attributed.length)
        guard fullRange.length > 0 else { return }

        var fontRuns: [(Any?, NSRange)] = []
        attributed.enumerateAttribute(.font, in: fullRange, options: []) { value, range, _ in
            fontRuns.append((value, range))
        }
        for (value, range) in fontRuns {
            attributed.addAttribute(
                .font,
                value: preferredFont(
                    preservingTraitsFrom: value,
                    fontName: fontName,
                    size: fontSize,
                    weightOffset: CGFloat(typography.fontWeight)
                ),
                range: range
            )
        }

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = alignment
        paragraphStyle.lineSpacing = lineSpacing
        paragraphStyle.paragraphSpacing = CGFloat(typography.paragraphSpacing)
        paragraphStyle.firstLineHeadIndent = ReaderCJKIndentMetrics.firstLineIndent(
            fontName: fontName,
            fontSize: fontSize,
            characterCount: CGFloat(typography.headIndentCharacters)
        )
        paragraphStyle.lineBreakMode = .byWordWrapping
        attributed.addAttribute(.paragraphStyle, value: paragraphStyle, range: fullRange)

        if typography.wordSpacing != 0 {
            attributed.addAttribute(.kern, value: CGFloat(typography.wordSpacing), range: fullRange)
        }

        if let textColor {
            attributed.addAttribute(.foregroundColor, value: textColor, range: fullRange)
        }
    }

    private static func preferredFont(
        preservingTraitsFrom value: Any?,
        fontName: String,
        size: CGFloat,
        weightOffset: CGFloat
    ) -> UIFont {
        let baseFont = resolvedNativeReaderUIFont(fontName: fontName, size: size)
        guard let sourceFont = value as? UIFont else {
            return weightedFont(baseFont, weightOffset: weightOffset, size: size)
        }

        var traits: UIFontDescriptor.SymbolicTraits = []
        let sourceTraits = sourceFont.fontDescriptor.symbolicTraits
        if sourceTraits.contains(.traitBold) {
            traits.insert(.traitBold)
        }
        if sourceTraits.contains(.traitItalic) {
            traits.insert(.traitItalic)
        }
        guard !traits.isEmpty,
              let descriptor = baseFont.fontDescriptor.withSymbolicTraits(traits) else {
            return weightedFont(baseFont, weightOffset: weightOffset, size: size)
        }
        return weightedFont(UIFont(descriptor: descriptor, size: size), weightOffset: weightOffset, size: size)
    }

    private static func weightedFont(_ font: UIFont, weightOffset: CGFloat, size: CGFloat) -> UIFont {
        guard weightOffset != 0 else { return font }
        let weight = max(-1, min(1, weightOffset / 10))
        let descriptor = font.fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight]
        ])
        return UIFont(descriptor: descriptor, size: size)
    }
}

private func resolvedNativeReaderUIFont(fontName: String, size: CGFloat) -> UIFont {
    guard !fontName.isEmpty, let font = UIFont(name: fontName, size: size) else {
        return .systemFont(ofSize: size)
    }
    return ReaderFontWeightResolver.applyingFallbackCascade(to: font)
}

private final class ReaderPreparedAttributedTextCache {
    static let shared = ReaderPreparedAttributedTextCache()

    private let cache = NSCache<NSString, ReaderPreparedAttributedTextCacheEntry>()

    private init() {
        cache.countLimit = 24
        cache.totalCostLimit = 8 * 1024 * 1024
    }

    func attributedText(for key: String) -> NSAttributedString? {
        cache.object(forKey: key as NSString)?.attributedText
    }

    func store(_ attributedText: NSAttributedString, for key: String) {
        let cost = max(attributedText.length * 256, 1)
        cache.setObject(
            ReaderPreparedAttributedTextCacheEntry(attributedText: attributedText),
            forKey: key as NSString,
            cost: cost
        )
    }
}

private final class ReaderPreparedAttributedTextCacheEntry: NSObject {
    let attributedText: NSAttributedString

    init(attributedText: NSAttributedString) {
        self.attributedText = attributedText
    }
}

enum ReaderCJKIndentMetrics {
    private static let lock = NSLock()
    private static var cache: [String: CGFloat] = [:]

    static func firstLineIndent(
        fontName: String,
        fontSize: CGFloat,
        characterCount: CGFloat = 2
    ) -> CGFloat {
        let key = "\(fontName)|\(Int((fontSize * 10).rounded()))|\(Int((characterCount * 10).rounded()))"
        lock.lock()
        if let cached = cache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let font = resolvedNativeReaderUIFont(fontName: fontName, size: fontSize)
        let width = ("汉" as NSString).size(withAttributes: [.font: font]).width
        let indent = max(width * max(characterCount, 0), fontSize * min(max(characterCount, 0), 1.6))

        lock.lock()
        cache[key] = indent
        lock.unlock()
        return indent
    }
}
#endif
