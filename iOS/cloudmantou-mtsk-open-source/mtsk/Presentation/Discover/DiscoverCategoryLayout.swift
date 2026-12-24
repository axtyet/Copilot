//
//  DiscoverCategoryLayout.swift
//  mtsk
//
//  Pure layout and highlight computation for the Discover category strip, plus the
//  caches that stop `body` from redoing it. A source can carry thousands of
//  categories, so nothing here may run per `body` evaluation unless an input changed.
//

import SwiftUI
import UIKit

enum DiscoverCategoryLayout {
    static let expansionButtonWidth: CGFloat = 44

    struct Dimension: Equatable, Identifiable {
        let id: String
        let rows: [[DiscoverFilterEntry]]
        let options: [DiscoverFilterEntry]

        init(rows: [[DiscoverFilterEntry]], first: DiscoverFilterEntry) {
            id = first.id
            self.rows = rows
            options = rows.flatMap { $0 }
        }
    }

    struct Result: Equatable {
        var rows: [[DiscoverFilterEntry]]
        var tails: Set<String>
        var dimensions: [Dimension] = []
    }

    /// Groups entries by filter dimension, wraps each group by text width, and reports
    /// the last entry of every dimension (it gets no trailing 「•」).
    static func compute(
        entries: [DiscoverFilterEntry],
        availableWidth: CGFloat,
        fontSize: CGFloat,
        dotPadding: CGFloat
    ) -> Result {
        let dimensions = entries.map { DiscoverKeywordItem(entry: $0).dimensionID }
        var tails = Set<String>()
        for index in entries.indices
        where index == entries.count - 1 || dimensions[index + 1] != dimensions[index] {
            tails.insert(entries[index].id)
        }
        guard availableWidth > 50 else {
            return Result(rows: entries.isEmpty ? [] : [entries], tails: tails,
                          dimensions: dimensionsForRows(entries.map { [$0] }, tails: tails))
        }

        let font = UIFont.systemFont(ofSize: fontSize)
        let dotWidth = ("•" as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 13)]).width
        let separatorWidth = ceil(dotWidth + dotPadding * 2)
        var labelWidths: [String: CGFloat] = [:]
        var rows: [[DiscoverFilterEntry]] = []
        var currentRow: [DiscoverFilterEntry] = []
        var currentWidth: CGFloat = 0
        var currentDimension: String?

        for (index, entry) in entries.enumerated() {
            let dimension = dimensions[index]
            let labelWidth: CGFloat
            if let cached = labelWidths[entry.label] {
                labelWidth = cached
            } else {
                labelWidth = ceil((entry.label as NSString).size(withAttributes: [.font: font]).width)
                labelWidths[entry.label] = labelWidth
            }
            let itemWidth = labelWidth + (tails.contains(entry.id) ? 0 : separatorWidth)

            if !currentRow.isEmpty,
               dimension != currentDimension || currentWidth + itemWidth > availableWidth {
                rows.append(currentRow)
                currentRow = []
                currentWidth = 0
            }
            currentWidth += itemWidth
            currentRow.append(entry)
            currentDimension = dimension
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }
        let dimensionsWithRoomForToggle = dimensionsForRows(rows, tails: tails) { row in
            let width = row.reduce(CGFloat.zero) { width, entry in
                width + (labelWidths[entry.label] ?? 0) + (tails.contains(entry.id) ? 0 : separatorWidth)
            }
            return width + expansionButtonWidth + AppSpacing.xSmall <= availableWidth
        }
        return Result(rows: rows, tails: tails, dimensions: dimensionsWithRoomForToggle)
    }

    private static func dimensionsForRows(
        _ rows: [[DiscoverFilterEntry]], tails: Set<String>,
        fitsTrailingToggle: ([DiscoverFilterEntry]) -> Bool = { _ in true }
    ) -> [Dimension] {
        var dimensions: [Dimension] = []
        var dimensionRows: [[DiscoverFilterEntry]] = []
        for row in rows {
            guard let last = row.last else { continue }
            dimensionRows.append(row)
            if tails.contains(last.id), let first = dimensionRows.first?.first {
                if dimensionRows.count > 1, row.count > 1, !fitsTrailingToggle(row) {
                    dimensionRows[dimensionRows.count - 1].removeLast()
                    dimensionRows.append([last])
                }
                dimensions.append(Dimension(rows: dimensionRows, first: first))
                dimensionRows.removeAll(keepingCapacity: true)
            }
        }
        return dimensions
    }

    /// Every dimension highlights exactly one entry: the selected entry itself, and for
    /// the other dimensions the first entry carrying the value the current request
    /// sends along (multi-dimension entries put the other dimensions' defaults into
    /// `additionalFilters`). Same answer as asking, per entry, whether it is the first
    /// match for the selected entry's active value, but in a single pass.
    static func effectivelySelectedIDs(
        selected: DiscoverFilterEntry?,
        in entries: [DiscoverFilterEntry]
    ) -> Set<String> {
        guard let selected else { return [] }
        var ids: Set<String> = [selected.id]
        var dimensionsWithHighlight = Set<String>()
        for entry in entries {
            guard let key = entry.filterKey, !key.isEmpty,
                  entry.actionKey == selected.actionKey,
                  key != selected.filterKey,
                  let activeValue = selected.additionalFilters[key],
                  entry.filterValue == activeValue,
                  dimensionsWithHighlight.insert(key).inserted else {
                continue
            }
            ids.insert(entry.id)
        }
        return ids
    }
}

/// Wrapped rows for the current entries and width. The key is the view model's
/// `activeEntriesRevision`, so a hit costs a comparison, not a pass over every entry.
final class DiscoverCategoryLayoutCache {
    private struct Key: Equatable {
        let owner: ObjectIdentifier
        let revision: Int
        let width: Int
    }

    private var key: Key?
    private var cached = DiscoverCategoryLayout.Result(rows: [], tails: [])
    private(set) var computeCount = 0

    func layout(
        owner: ObjectIdentifier,
        revision: Int,
        availableWidth: CGFloat,
        entries: [DiscoverFilterEntry],
        fontSize: CGFloat,
        dotPadding: CGFloat
    ) -> DiscoverCategoryLayout.Result {
        let key = Key(owner: owner, revision: revision, width: Int(availableWidth.rounded()))
        if self.key == key { return cached }
        let computed = DiscoverCategoryLayout.compute(
            entries: entries,
            availableWidth: availableWidth,
            fontSize: fontSize,
            dotPadding: dotPadding
        )
        computeCount += 1
        self.key = key
        cached = computed
        return computed
    }
}

/// Highlighted entry ids for the current selection, recomputed only when the entries
/// or the selection change.
final class DiscoverHighlightCache {
    private var owner: ObjectIdentifier?
    private var revision = 0
    private var selected: DiscoverFilterEntry?
    private var ids: Set<String> = []
    private var isValid = false
    private(set) var computeCount = 0

    func ids(
        owner: ObjectIdentifier,
        revision: Int,
        selected: DiscoverFilterEntry?,
        entries: [DiscoverFilterEntry]
    ) -> Set<String> {
        if isValid, self.owner == owner, self.revision == revision, self.selected == selected {
            return ids
        }
        let computed = DiscoverCategoryLayout.effectivelySelectedIDs(selected: selected, in: entries)
        computeCount += 1
        self.owner = owner
        self.revision = revision
        self.selected = selected
        ids = computed
        isValid = true
        return computed
    }
}
