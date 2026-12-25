import SwiftUI

/// 四个槽位依次是海报、标题与评分、播放、简介。只用稳定的标题预算决定海报尺寸，
/// 实际标题多出的一行只吃掉简介空间；播放热区优先保留。
struct PopularHeroLayout: Layout {
    enum Fit: Equatable { case fixed, stacked, landscape, tabletPortrait }

    /// 视口分配的稳定预算；不能用上一次返回的自然高度反过来分配海报/简介。
    let size: CGSize
    var headingReserve: CGFloat? = nil
    var detailsReserve: CGFloat = 0
    var fit: Fit = .fixed
    var artworkMetrics: PopularHeroCarousel.ArtworkMetrics? = nil
    var selectedArtwork: Int? = nil
    var minLineHeight: CGFloat = 0

    static func tabletArtworkBottomInset(in slot: CGFloat) -> CGFloat { min(6, slot * 0.1) }

    /// 在档位边界逐点让出空间，避免窗口只长 1pt 时封面反而骤缩一整行；
    /// 即使在手机横屏这类较矮高度也预留至少一行简介（含顶部 6pt 间距），不因标题单双行而时有时无。
    static func summaryReserve(height: CGFloat, lineHeight: CGFloat) -> CGFloat {
        let line = max(0, lineHeight)
        guard line > 0 else { return 0 }
        let oneLine = line + 6
        let twoLines = 2 * line
        let threeLines = 3 * line
        return oneLine + min(twoLines, max(0, height - 399)) + min(threeLines, max(0, height - 559))
    }

    struct Heights: Equatable {
        let artwork: CGFloat
        let heading: CGFloat
        let details: CGFloat
        let actions: CGFloat

        var contentHeight: CGFloat { artwork + heading + details + actions }
    }

    static func allocate(height: CGFloat, heading: CGFloat, headingReserve: CGFloat? = nil,
                         detailsReserve: CGFloat = 0, actions: CGFloat, fit: Fit = .fixed,
                         artworkMetrics: PopularHeroCarousel.ArtworkMetrics? = nil,
                         selectedArtwork: Int? = nil, minLineHeight: CGFloat = 0,
                         details: (CGFloat) -> CGFloat = { _ in 0 }) -> Heights {
        let usableHeight = max(0, height)
        let minimumArtwork = min(44, usableHeight * 0.2, max(min(1, usableHeight), usableHeight - actions))
        let actionHeight = min(max(0, actions), usableHeight - minimumArtwork)
        let remaining = usableHeight - actionHeight
        let stableHeading = min(max(0, headingReserve ?? heading), remaining - minimumArtwork)
        let contentBudget = remaining - stableHeading
        let preferredArtwork = min(200, usableHeight * 0.4)
        let detailsBudget = max(0, contentBudget - max(minimumArtwork, preferredArtwork))
        let plannedDetails = min(detailsBudget, max(0, detailsReserve))
        let preferredSlot = min(380, max(minimumArtwork, contentBudget - plannedDetails))
        // 宽度已把封面限制住时，去掉槽内上下空带，把那些点数还给简介而不是裁倒影。
        let artwork = fit == .fixed ? preferredSlot : artworkMetrics?.tightSlotHeight(preferredSlot) ?? preferredSlot
        let headingHeight = min(max(0, heading), max(0, remaining - artwork))
        let available = max(0, remaining - artwork - headingHeight)
        func fittedDetails(in budget: CGFloat) -> CGFloat {
            budget > 0 ? min(budget, max(0, details(budget))) : 0
        }
        var detailHeight = fittedDetails(in: available)
        // 优先保留 44pt 播放热区；没有足够的空间排下文字时不给简介建槽。
        if detailHeight > 0, detailHeight < minLineHeight {
            detailHeight = 0
        }
        return Heights(artwork: artwork, heading: headingHeight, details: detailHeight, actions: actionHeight)
    }

    private func measure(_ subviews: Subviews, width: CGFloat) -> Heights {
        let natural = ProposedViewSize(width: width, height: nil)
        return Self.allocate(
            height: size.height, heading: subviews[1].sizeThatFits(natural).height,
            headingReserve: headingReserve, detailsReserve: detailsReserve,
            actions: subviews[3].sizeThatFits(natural).height, fit: fit,
            artworkMetrics: artworkMetrics, selectedArtwork: selectedArtwork,
            minLineHeight: minLineHeight
        ) { budget in
            guard budget > 0 else { return 0 }
            return subviews[2].sizeThatFits(.init(width: width, height: budget)).height
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard fit != .fixed, subviews.count == 4 else { return size }
        return CGSize(width: size.width, height: measure(subviews, width: size.width).contentHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 4 else { return }
        let heights = measure(subviews, width: bounds.width)
        var y = bounds.minY
        let order: [(index: Int, height: CGFloat)] = [
            (0, heights.artwork),
            (1, heights.heading),
            (3, heights.actions),
            (2, heights.details),
        ]
        for (index, height) in order {
            subviews[index].place(at: CGPoint(x: bounds.midX, y: y), anchor: .top,
                                  proposal: .init(width: bounds.width, height: height))
            y += height
        }
    }
}

/// 同一个 Text 在同宽下量自然高度和受限高度；让原生排版决定整行和省略号，
/// 不猜字体回退后的行高，不依赖回写状态，也不靠满高候选视图判定能否放下。
struct PopularHeroSummaryLayout: Layout {
    private func measured(_ child: LayoutSubview, proposal: ProposedViewSize) -> CGSize {
        let natural = child.sizeThatFits(.init(width: proposal.width, height: nil))
        guard let budget = proposal.height, natural.height > budget else { return natural }
        guard budget > 0 else { return CGSize(width: natural.width, height: 0) }
        let fitted = child.sizeThatFits(proposal)
        return fitted.height <= budget ? fitted : CGSize(width: natural.width, height: 0)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        return measured(child, proposal: proposal)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard bounds.height > 0, let child = subviews.first else { return }
        child.place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top,
                    proposal: .init(width: proposal.width ?? bounds.width, height: bounds.height))
    }
}
