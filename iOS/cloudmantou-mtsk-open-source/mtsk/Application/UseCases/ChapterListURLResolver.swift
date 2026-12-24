//
//  ChapterListURLResolver.swift
//  mtsk
//
//  Created by Codex on 2026/9/10.
//

import Foundation

/// Resolves a single, canonical table-of-contents (TOC) / catalog URL
/// from the requested URL and the candidate chapters returned by the source.
///
/// Implements strict consensus rules:
/// - Values equal to chapter content URL, non-HTTP(S), or malformed are rejected.
/// - Single chapter: if its detailUrl is a trusted, distinct catalog URL, it is promoted.
/// - Multiple chapters:
///   - If a strict majority of **all** chapters (more than half, counted against the full
///     chapter count) carry the same trusted catalog URL: promote that URL.
///   - Sparse evidence never promotes. Unanimity among only a few valid candidates is not
///     consensus: 2 agreeing candidates out of 10 chapters is a 20% minority and must fall
///     back to the requested URL.
///   - If there is a tie, collision, or no strict majority: fallback to the requestedURL.
enum ChapterListURLResolver {
    private struct CandidateInputKey: Hashable {
        let text: String

        /// Every chapter carries its own copy of the (often multi-hundred-byte
        /// data:) detailUrl, so this key is hashed and compared once per chapter.
        /// Make it native UTF-8 once up front: on iOS 15 JSONDecoder hands back
        /// lazily bridged NSStrings, and walking those byte by byte costs a
        /// CoreFoundation call per byte (seconds for a few thousand chapters).
        init(text: String) {
            var native = text
            native.makeContiguousUTF8()
            self.text = native
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            var left = lhs.text
            var right = rhs.text
            return left.withUTF8 { l in
                right.withUTF8 { r in
                    l.count == r.count && (l.isEmpty || memcmp(l.baseAddress!, r.baseAddress!, l.count) == 0)
                }
            }
        }

        func hash(into hasher: inout Hasher) {
            var native = text
            native.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
        }
    }

    static func resolve(requestedURL: String, chapters: [ChapterItem]) -> String {
        promotedURL(chapters: chapters)
            ?? requestedURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The decision is independent of the requested fallback, so a catalog snapshot
    /// can reuse it when opening a chapter without parsing every URL again.
    static func promotedURL(chapters: [ChapterItem], contentURLKeys: Set<String>? = nil) -> String? {
        try! promotedURL(chapters: chapters, contentURLKeys: contentURLKeys, checkCancellation: {})
    }

    static func promotedURL(chapters: [ChapterItem], contentURLKeys: Set<String>?, checkCancellation: () throws -> Void) throws -> String? {
        guard !chapters.isEmpty else { return nil }
        let contentKeys = contentURLKeys ?? Set(chapters.lazy.map { normalizedChapterURLMatchText($0.url) }.filter { !$0.isEmpty })
        struct Candidate {
            let url: String
            let key: String
            let healthKey: String
        }
        enum Validation {
            case rejected
            case accepted(Candidate)
        }
        // Most sources repeat one detailUrl thousands of times. Validate and
        // normalize each distinct raw value once, including rejected values.
        // String equality folds canonically equivalent Unicode, whereas URL
        // percent-encoding can distinguish those bytes. Memoize exact input.
        var validated: [CandidateInputKey: Validation] = [:]
        var votes: [String: (count: Int, firstURL: String)] = [:]
        for (offset, chapter) in chapters.enumerated() {
            if offset.isMultiple(of: 128) { try checkCancellation() }
            guard let raw = chapter.detailUrl else { continue }
            let rawKey = CandidateInputKey(text: raw)
            let validation: Validation
            if let cached = validated[rawKey] {
                validation = cached
            } else if let url = ReadingDataHealth.trustedChapterListURL(raw) {
                let key = normalizedChapterURLMatchText(url)
                if !key.isEmpty, !contentKeys.contains(key) {
                    validation = .accepted(Candidate(url: url, key: key, healthKey: ReadingDataHealth.normalizedURLMatchText(url)))
                } else {
                    validation = .rejected
                }
                validated[rawKey] = validation
            } else {
                validation = .rejected
                validated[rawKey] = validation
            }
            guard case let .accepted(candidate) = validation else { continue }
            let chapterURL = chapter.url.trimmingCharacters(in: .whitespacesAndNewlines)
            // ReadingDataHealth uses a different equivalence relation (including
            // scheme/www handling); retain it in addition to content-key collision.
            if !chapterURL.isEmpty,
               candidate.healthKey == ReadingDataHealth.normalizedURLMatchText(chapterURL) {
                continue
            }
            let previous = votes[candidate.key]
            votes[candidate.key] = ((previous?.count ?? 0) + 1, previous?.firstURL ?? candidate.url)
        }
        // Two groups cannot both exceed half of ALL chapters. Keeping the first
        // raw URL in each group preserves the old grouping/first semantics.
        return votes.values.first { $0.count > chapters.count / 2 }?.firstURL
    }
}
