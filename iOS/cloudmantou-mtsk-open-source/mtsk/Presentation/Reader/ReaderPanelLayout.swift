import Foundation

/// Container-driven height budget for reader bottom panels (PR1).
///
/// Inputs are the current container height, the bottom safe-area inset, and
/// the visible main-toolbar height — never a device model. Panels that need
/// more room than the budget allows scroll inside an explicitly sized region;
/// the header (title + close) always keeps its space outside that region.
enum ReaderPanelLayoutPolicy {
    /// Ideal scroll-region height: shows the font cards plus the first rows
    /// of settings on a regular portrait phone.
    static let preferredContentHeight: CGFloat = 420
    /// Smallest scroll region that still shows a title row and one control.
    static let minimumContentHeight: CGFloat = 160
    /// Fixed chrome inside `ReaderBottomPanel` around the scroll region:
    /// grabber (12 + 5.5 + 14) + header row (44 + 12) + bottom padding (20).
    /// Title/subtitle are single-line by contract so this stays exact.
    static let panelChromeReserve: CGFloat = 112
    /// Containers shorter than this use compact reserves (landscape phones).
    static let compactContainerThreshold: CGFloat = 500
    /// Clearance kept above the panel so it never covers the full screen.
    static let topReserveRegular: CGFloat = 96
    static let topReserveCompact: CGFloat = 56

    struct Allocation: Equatable {
        /// Total panel height, including the bottom toolbar reserve.
        let outerHeight: CGFloat
        /// Explicit height of the scrollable settings region.
        let contentHeight: CGFloat
    }

    /// Computes a panel budget from its ideal content height.
    ///
    /// - Parameters:
    ///   - idealContentHeight: content height on a regular container.
    ///   - containerHeight: current container height in points.
    ///   - safeBottom: bottom safe-area inset of the current container.
    ///   - toolbarHeight: visible main-toolbar height (82 in the reader).
    ///   - chromeReserve: fixed chrome around the scroll region
    ///     (`panelChromeReserve` for titled panels, 0 for toolbar extensions).
    static func allocate(
        idealContentHeight: CGFloat,
        containerHeight: CGFloat,
        safeBottom: CGFloat,
        toolbarHeight: CGFloat,
        chromeReserve: CGFloat = 0
    ) -> Allocation {
        let compact = containerHeight < compactContainerThreshold
        let topReserve = compact ? topReserveCompact : topReserveRegular
        let toolbarOffset = max(toolbarHeight, 0) + max(safeBottom, 0)
        let maxOuter = max(containerHeight - topReserve, minimumContentHeight + chromeReserve)
        let maxContent = maxOuter - chromeReserve - toolbarOffset
        let content = min(idealContentHeight, max(maxContent, minimumContentHeight))
        // Single budget: outer is exactly chrome + content + toolbar offset,
        // clamped once to the container. The same safe inset is deducted once.
        let outer = min(content + chromeReserve + toolbarOffset, maxOuter)
        return Allocation(outerHeight: outer, contentHeight: max(outer - chromeReserve - toolbarOffset, 0))
    }

    /// Computes the typography panel budget.
    ///
    /// - Parameters:
    ///   - containerHeight: current container height in points.
    ///   - safeBottom: bottom safe-area inset of the current container.
    ///   - toolbarHeight: visible main-toolbar height (82 in the reader).
    static func allocateTypography(
        containerHeight: CGFloat,
        safeBottom: CGFloat,
        toolbarHeight: CGFloat
    ) -> Allocation {
        allocate(
            idealContentHeight: preferredContentHeight,
            containerHeight: containerHeight,
            safeBottom: safeBottom,
            toolbarHeight: toolbarHeight,
            chromeReserve: panelChromeReserve
        )
    }
}
