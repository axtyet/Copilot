//
//  PageGuard.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Foundation

struct PageGuard {

    // MARK: - Static compiled regex for URL path parsing
    private static let pathPatterns: [NSRegularExpression] = [
        #"\/(\d+)\/(\d+)(?:_(\d+))?\.html"#,
        #"\/book\/(\d+)\/(\d+)(?:_(\d+))?\.html"#,
        #"\/novel\/(\d+)\/(\d+)(?:_(\d+))?\.html"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    func allows(currentURL: String, nextURL: String) -> Bool {
        let currentKey = normalizedResourceKey(currentURL)
        let nextKey = normalizedResourceKey(nextURL)
        guard !currentKey.isEmpty, !nextKey.isEmpty, currentKey != nextKey else {
            return false
        }

        // Android Legado accepts opaque nextContentUrl values (cursor/token/path
        // changes). Retain only the conflicts we can prove from structured IDs.
        if let current = parseInfo(currentURL), let next = parseInfo(nextURL) {
            if let currentBook = current.bookID,
               let nextBook = next.bookID,
               currentBook != nextBook {
                return false
            }
            if let currentChapter = current.chapterID,
               let nextChapter = next.chapterID,
               currentChapter != nextChapter {
                return false
            }
            if let currentPage = current.page,
               let nextPage = next.page,
               nextPage <= currentPage {
                let currentPath = URLComponents(string: currentURL)?.path
                let nextPath = URLComponents(string: nextURL)?.path
                if currentPath == nextPath, !hasOpaqueContinuationSignal(nextURL) {
                    return false
                }
            }
        }

        return true
    }

    func normalizedResourceKey(_ rawURL: String) -> String {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard var components = URLComponents(string: trimmed) else {
            return trimmed
        }
        components.fragment = nil
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.queryItems = components.queryItems?.sorted { lhs, rhs in
            if lhs.name != rhs.name {
                return lhs.name < rhs.name
            }
            return (lhs.value ?? "") < (rhs.value ?? "")
        }
        return components.string ?? trimmed
    }

    private func hasOpaqueContinuationSignal(_ rawURL: String) -> Bool {
        let keys = Set([
            "cursor", "token", "next", "nexttoken", "next_token",
            "offset"
        ])
        return URLComponents(string: rawURL)?.queryItems?.contains {
            keys.contains($0.name.lowercased()) && !($0.value ?? "").isEmpty
        } == true
    }

    private func parseInfo(_ urlString: String) -> (bookID: String?, chapterID: String?, page: Int?)? {
        guard let components = URLComponents(string: urlString) else {
            return nil
        }

        var bookID: String?
        var chapterID: String?
        var page: Int?

        for regex in Self.pathPatterns {
            let range = NSRange(components.path.startIndex..., in: components.path)
            guard let match = regex.firstMatch(in: components.path, range: range) else { continue }
            bookID = rangeValue(match.range(at: 1), in: components.path)
            chapterID = rangeValue(match.range(at: 2), in: components.path)
            if let pageString = rangeValue(match.range(at: 3), in: components.path), let parsed = Int(pageString) {
                page = parsed
            } else {
                page = 0
            }
            break
        }

        let queryMap = (components.queryItems ?? []).reduce(into: [String: String]()) { partial, item in
            guard let value = item.value else { return }
            partial[item.name.lowercased()] = value
        }
        if bookID == nil {
            bookID = firstQueryValue(in: queryMap, keys: ["bookid", "book_id", "bid"])
        }
        if chapterID == nil {
            chapterID = firstQueryValue(in: queryMap, keys: ["chapterid", "chapter_id", "cid"])
        }
        if page == nil {
            if let pageString = firstQueryValue(in: queryMap, keys: ["num", "page", "p", "pg", "pn", "index", "pageindex"]) {
                page = Int(pageString)
            }
        }

        if bookID == nil && chapterID == nil && page == nil {
            return nil
        }
        return (bookID, chapterID, page)
    }

    private func firstQueryValue(in query: [String: String], keys: [String]) -> String? {
        for key in keys {
            if let value = query[key], !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private func rangeValue(_ range: NSRange, in text: String) -> String? {
        guard range.location != NSNotFound, let swiftRange = Range(range, in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }
}
