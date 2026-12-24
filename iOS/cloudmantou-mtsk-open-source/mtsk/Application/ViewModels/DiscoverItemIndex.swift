//
//  DiscoverItemIndex.swift
//  mtsk
//
//  Discover drops books whose `detailUrl` it already shows. Rebuilding that set from
//  `items` for every page made deep pagination quadratic; this keeps it alongside the
//  list and only ever inserts the new page.
//

import Foundation

struct DiscoverItemIndex {
    private(set) var seenDetailURLs: Set<String> = []

    mutating func reset() {
        seenDetailURLs.removeAll()
    }

    /// First page: forget everything, then keep the first occurrence of each `detailUrl`.
    mutating func replace(with candidates: [SearchBookItem]) -> [SearchBookItem] {
        seenDetailURLs.removeAll(keepingCapacity: true)
        return appendDeduplicated(candidates)
    }

    /// Later pages: returns the candidates that are new, in order, and remembers them.
    /// An empty `detailUrl` counts as a key like any other.
    mutating func appendDeduplicated(_ candidates: [SearchBookItem]) -> [SearchBookItem] {
        candidates.filter { seenDetailURLs.insert($0.detailUrl).inserted }
    }
}
