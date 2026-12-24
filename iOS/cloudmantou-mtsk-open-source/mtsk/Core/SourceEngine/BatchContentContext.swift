//
//  BatchContentContext.swift
//  mtsk
//
//  Ported from Android BatchContentContext.kt.
//  Coordinates batch chapter content resolution, replaceRegex execution,
//  and thread-safe caching under ContentSaveFence.
//

import Foundation

enum BatchContentError: LocalizedError, Equatable {
    case chapterNotResolved(String)
    case missingToken(String)
    case executionError(String)

    var errorDescription: String? {
        switch self {
        case .chapterNotResolved(let msg): return msg
        case .missingToken(let msg): return msg
        case .executionError(let msg): return msg
        }
    }
}

final class BatchContentContext: @unchecked Sendable {
    let bookSource: LegadoBookSource
    let bookUrl: String
    let tocUrl: String
    let chapters: [ChapterItem]

    private let saveTokens: [Int: ContentSaveToken]?
    private let saveContentAction: ((ChapterItem, String, ContentSaveToken) throws -> Bool)?
    private let replaceRegexHandler: ((ChapterItem, String) throws -> String)?

    private let lock = NSLock()
    private var closed = false
    private var savedIndexes = Set<Int>()

    private var baseUrl: String {
        let trimmedToc = tocUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedToc.isEmpty { return trimmedToc }
        return bookSource.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// URL -> candidate chapters. Multiple chapters may share the same URL.
    /// Preserves raw URL, absolute URL, and normalized URL.
    private let chaptersByUrl: [String: [ChapterItem]]

    init(
        bookSource: LegadoBookSource,
        bookUrl: String,
        tocUrl: String = "",
        chapters: [ChapterItem],
        saveTokens: [Int: ContentSaveToken]? = nil,
        saveContentAction: ((ChapterItem, String, ContentSaveToken) throws -> Bool)? = nil,
        replaceRegexHandler: ((ChapterItem, String) throws -> String)? = nil
    ) {
        self.bookSource = bookSource
        self.bookUrl = bookUrl
        self.tocUrl = tocUrl
        self.chapters = chapters
        self.saveTokens = saveTokens
        self.saveContentAction = saveContentAction
        self.replaceRegexHandler = replaceRegexHandler

        var mapping: [String: [ChapterItem]] = [:]
        let effectiveBase = tocUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? bookSource.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            : tocUrl.trimmingCharacters(in: .whitespacesAndNewlines)

        for chapter in chapters {
            var keys: [String] = []
            let rawUrl = chapter.url.trimmingCharacters(in: .whitespacesAndNewlines)
            if !rawUrl.isEmpty {
                keys.append(rawUrl)
            }

            let chapterBase = (chapter.baseUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? effectiveBase
                : chapter.baseUrl!.trimmingCharacters(in: .whitespacesAndNewlines)

            if let absURL = Self.resolveAbsoluteURL(baseURL: chapterBase, relativeOrAbsolute: rawUrl),
               !absURL.isEmpty {
                keys.append(absURL)
            }

            if let normURL = Self.resolveAbsoluteURL(baseURL: effectiveBase, relativeOrAbsolute: rawUrl),
               !normURL.isEmpty {
                keys.append(normURL)
            }

            for key in Set(keys) {
                var list = mapping[key] ?? []
                if !list.contains(where: { $0.index == chapter.index }) {
                    list.append(chapter)
                    mapping[key] = list
                }
            }
        }
        self.chaptersByUrl = mapping
    }

    convenience init(
        bookSource: LegadoBookSource,
        book: [String: Any],
        chapters: [ChapterItem],
        saveTokens: [Int: ContentSaveToken]? = nil,
        saveContentAction: ((ChapterItem, String, ContentSaveToken) throws -> Bool)? = nil,
        replaceRegexHandler: ((ChapterItem, String) throws -> String)? = nil
    ) {
        let bookUrl = (book["bookUrl"] as? String) ?? (book["url"] as? String) ?? ""
        let tocUrl = (book["tocUrl"] as? String) ?? ""
        self.init(
            bookSource: bookSource,
            bookUrl: bookUrl,
            tocUrl: tocUrl,
            chapters: chapters,
            saveTokens: saveTokens,
            saveContentAction: saveContentAction,
            replaceRegexHandler: replaceRegexHandler
        )
    }

    /// Resolves the chapter identifier passed by book source scripts.
    ///
    /// Accepts:
    /// - ChapterItem directly
    /// - Dictionary/Object containing `"index"`: Int
    /// - String/URL: resolves against `chaptersByUrl`. Ambiguous duplicate URLs are strictly rejected.
    ///
    /// Strictly rejects numbers (Int, Double, Float, NSNumber) and null to prevent accidental array indexing.
    func resolveChapter(_ identifier: Any?) -> ChapterItem? {
        guard let identifier else { return nil }

        if let chapter = identifier as? ChapterItem {
            return chapters.first(where: { $0.index == chapter.index })
        }

        if let dict = identifier as? [String: Any] {
            if let idx = dict["index"] as? Int {
                return chapters.first(where: { $0.index == idx })
            }
            if let idxNum = dict["index"] as? NSNumber {
                return chapters.first(where: { $0.index == idxNum.intValue })
            }
            if let urlStr = dict["url"] as? String {
                return resolveByUrl(urlStr)
            }
            return nil
        }

        // Numbers cannot silently pick array index or chapter index.
        if identifier is NSNumber || identifier is Int || identifier is Double || identifier is Float {
            return nil
        }

        if let str = identifier as? String {
            return resolveByUrl(str)
        }
        if let str = identifier as? NSString {
            return resolveByUrl(str as String)
        }

        return nil
    }

    private func resolveByUrl(_ url: String) -> ChapterItem? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var candidates = chaptersByUrl[trimmed] ?? []
        if let normalized = normalize(trimmed), let normCandidates = chaptersByUrl[normalized] {
            candidates.append(contentsOf: normCandidates)
        }

        // Deduplicate by chapter.index
        var seen = Set<Int>()
        var unique: [ChapterItem] = []
        for item in candidates {
            if seen.insert(item.index).inserted {
                unique.append(item)
            }
        }

        // Ambiguity check: unique single chapter or reject
        return unique.count == 1 ? unique[0] : nil
    }

    private func normalize(_ url: String?) -> String? {
        guard let url, !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Self.resolveAbsoluteURL(baseURL: baseUrl, relativeOrAbsolute: url)
    }

    private static func resolveAbsoluteURL(baseURL: String, relativeOrAbsolute: String) -> String? {
        let trimmedRel = relativeOrAbsolute.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedRel.isEmpty { return nil }
        if trimmedRel.lowercased().hasPrefix("http://") || trimmedRel.lowercased().hasPrefix("https://") {
            return trimmedRel
        }
        guard let base = URL(string: baseURL),
              let resolved = URL(string: trimmedRel, relativeTo: base)?.absoluteURL else {
            return nil
        }
        return resolved.absoluteString
    }

    /// Applies source replaceRegex on batch content, matching single-chapter pipeline behavior.
    func applyContentReplace(chapter: ChapterItem, content: String) -> String {
        let replaceRegex = bookSource.ruleContent?.replaceRegex?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let replaceRegex, !replaceRegex.isEmpty else {
            return content
        }

        var contentStr = LegadoContentPostProcessor.trimLinesBeforeReplace(content)
        if let handler = replaceRegexHandler {
            contentStr = (try? handler(chapter, contentStr)) ?? contentStr
        }
        // Online text gets full indentation
        return LegadoContentPostProcessor.indentLinesAfterReplace(contentStr)
    }

    /// Resolves chapter identity, executes replaceRegex, and saves via save fence under lock.
    @discardableResult
    func saveContent(identifier: Any?, content: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }

        if closed { return false }

        guard let chapter = resolveChapter(identifier) else {
            throw BatchContentError.chapterNotResolved(
                "java.cacheContent 未唯一匹配到本批次章节,重复 URL 请传章节对象: \(identifier ?? "null")"
            )
        }

        let replaced = applyContentReplace(chapter: chapter, content: content)
        if replaced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }

        let token: ContentSaveToken
        if let explicitTokens = saveTokens {
            guard let found = explicitTokens[chapter.index] else {
                throw BatchContentError.missingToken("批量正文缺少请求开始时的缓存版本")
            }
            token = found
        } else {
            token = ContentSaveFence.shared.token(bookUrl: bookUrl, chapterIndex: chapter.index)
        }

        let saved: Bool
        if let saveContentAction {
            saved = try saveContentAction(chapter, replaced, token)
        } else {
            saved = ContentSaveFence.shared.writeIfCurrent(
                key: token.key,
                expectedVersion: token.version
            ) {
                // Default no-op write for fence tracking
            }
        }

        if saved {
            savedIndexes.insert(chapter.index)
        }
        return saved
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        closed = true
    }

    func markSaved(_ chapter: ChapterItem) {
        lock.lock()
        defer { lock.unlock() }
        savedIndexes.insert(chapter.index)
    }

    func isSaved(_ chapter: ChapterItem) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return savedIndexes.contains(chapter.index)
    }

    func savedCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return savedIndexes.count
    }

    /// Chapters that were not saved via `cacheContent`, returned for single-chapter fallback.
    func missingChapters() -> [ChapterItem] {
        lock.lock()
        defer { lock.unlock() }
        return chapters.filter { !savedIndexes.contains($0.index) }
    }
}
