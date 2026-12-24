//
//  ChapterPaginationPolicy.swift
//  mtsk
//
//  Created by Codex on 2026/5/4.
//

import Foundation

struct ChapterPaginationPolicy {
    private let pageGuard: PageGuard
    private let urlNormalizer: URLNormalizer

    init(pageGuard: PageGuard = PageGuard(), urlNormalizer: URLNormalizer = URLNormalizer()) {
        self.pageGuard = pageGuard
        self.urlNormalizer = urlNormalizer
    }

    func allows(
        currentURL: String,
        candidateURL: String,
        responseURL: String,
        nextChapterURL: String?
    ) -> Bool {
        let resolvedCandidate = urlNormalizer.absoluteURL(base: responseURL, path: candidateURL) ?? candidateURL
        if let nextChapterURL,
           urlsReferToSameResource(resolvedCandidate, nextChapterURL, baseURL: responseURL) {
            return false
        }
        return pageGuard.allows(currentURL: currentURL, nextURL: resolvedCandidate)
    }

    func resolvedAllowedCandidates(
        currentURL: String,
        candidates: [String],
        responseURL: String,
        visited: Set<String>,
        nextChapterURL: String?
    ) -> [String] {
        var seen = Set<String>()
        var output: [String] = []
        for candidate in candidates {
            let resolved = urlNormalizer.absoluteURL(base: responseURL, path: candidate) ?? candidate
            let normalized = normalizedResourceKey(resolved, baseURL: responseURL)
            guard !normalized.isEmpty, !visited.contains(normalized), seen.insert(normalized).inserted else {
                continue
            }
            guard allows(
                currentURL: currentURL,
                candidateURL: resolved,
                responseURL: responseURL,
                nextChapterURL: nextChapterURL
            ) else {
                continue
            }
            output.append(resolved)
        }
        return output
    }

    func normalizedResourceKey(_ url: String, baseURL: String) -> String {
        let resolved = urlNormalizer.absoluteURL(base: baseURL, path: url) ?? url
        // Visited-page identity must preserve cursor/page query values. The
        // chapter matcher intentionally drops those values and would collapse
        // legitimate content pages into one entry.
        return pageGuard.normalizedResourceKey(resolved)
    }

    private func urlsReferToSameResource(_ lhs: String, _ rhs: String, baseURL: String) -> Bool {
        let resolvedLHS = urlNormalizer.absoluteURL(base: baseURL, path: lhs) ?? lhs
        let resolvedRHS = urlNormalizer.absoluteURL(base: baseURL, path: rhs) ?? rhs
        return chapterURLMatches(resolvedLHS, resolvedRHS)
    }
}
