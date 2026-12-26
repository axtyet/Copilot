import SwiftUI

struct KazumiFlowLayout: Layout {
    struct Cache {
        var idealSizes: [CGSize]
    }

    var maxColumns: Int?
    var spacing: CGFloat = 8
    var rowSpacing: CGFloat = 8

    func makeCache(subviews: Subviews) -> Cache {
        Cache(idealSizes: subviews.map { $0.sizeThatFits(.unspecified) })
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.idealSizes = subviews.map { $0.sizeThatFits(.unspecified) }
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) -> CGSize {
        if cache.idealSizes.count != subviews.count {
            cache.idealSizes = subviews.map { $0.sizeThatFits(.unspecified) }
        }
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        var itemsInRow = 0
        for (index, sub) in subviews.enumerated() {
            let ideal = cache.idealSizes[index]
            let width = min(ideal.width, maxWidth)
            let columnFull = maxColumns.map { itemsInRow >= $0 } ?? false
            if x > 0, columnFull || x + spacing + width > maxWidth {
                widest = max(widest, x)
                y += rowHeight + rowSpacing
                x = 0
                rowHeight = 0
                itemsInRow = 0
            } else if x > 0 {
                x += spacing
            }
            x += width
            itemsInRow += 1
            let itemHeight = ideal.width <= maxWidth
                ? ideal.height
                : sub.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            rowHeight = max(rowHeight, itemHeight)
        }
        widest = max(widest, x)
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) {
        if cache.idealSizes.count != subviews.count {
            cache.idealSizes = subviews.map { $0.sizeThatFits(.unspecified) }
        }
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        var itemsInRow = 0
        for (index, sub) in subviews.enumerated() {
            let ideal = cache.idealSizes[index]
            let columnFull = maxColumns.map { itemsInRow >= $0 } ?? false
            if x > bounds.minX, columnFull || x + spacing + ideal.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + rowSpacing
                rowHeight = 0
                itemsInRow = 0
            } else if x > bounds.minX {
                x += spacing
            }
            let availableWidth = bounds.maxX - x
            let width = min(ideal.width, availableWidth)
            let subProposal = ProposedViewSize(width: width, height: nil)
            sub.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: subProposal)
            x += width
            itemsInRow += 1
            let itemHeight = ideal.width <= availableWidth
                ? ideal.height
                : sub.sizeThatFits(subProposal).height
            rowHeight = max(rowHeight, itemHeight)
        }
    }
}
