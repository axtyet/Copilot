import SwiftUI

enum KazumiLayout {
    static let compactWidth: CGFloat = 600
    static let mediumWidth: CGFloat = 840
    static let cardSpacing: CGFloat = 8
    static let safePadding: CGFloat = 12
    static let shelfSpacing: CGFloat = 26

    static func posterWidth(containerWidth: CGFloat) -> CGFloat {
        if containerWidth < compactWidth {
            return 128
        } else if containerWidth < mediumWidth {
            return 150
        } else {
            return 172
        }
    }

    static func posterColumnWidth(
        containerWidth: CGFloat,
        columns: Int,
        spacing: CGFloat = cardSpacing,
        padding: CGFloat = 8
    ) -> CGFloat {
        guard columns > 0 else { return 0 }
        let usable = max(0, containerWidth - padding * 2 - spacing * CGFloat(columns - 1))
        return usable / CGFloat(columns)
    }

    static func posterHeight(width: CGFloat) -> CGFloat {
        width / 0.65
    }

    static func posterColumns(containerWidth: CGFloat) -> Int {
        let target = posterWidth(containerWidth: containerWidth)
        let count = Int((containerWidth + safePadding) / (target + safePadding))
        return max(2, count)
    }

    static func episodeCardWidth(containerWidth: CGFloat) -> CGFloat {
        containerWidth < compactWidth ? 268 : 320
    }

    static func heroHeight(containerWidth: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        containerWidth < compactWidth ? min(viewportHeight * 0.62, 520) : 460
    }
}
