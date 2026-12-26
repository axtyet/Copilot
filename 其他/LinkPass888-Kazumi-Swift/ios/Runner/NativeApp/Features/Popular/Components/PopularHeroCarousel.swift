import SwiftUI
import Foundation

enum PopularHeroCarousel {
    static let itemSpacing: CGFloat = -24
    static let columnsItemSpacing: CGFloat = -2
    static let wideItemSpacing: CGFloat = 12
    static let maxRotation: Double = 52
    static let sideScale: CGFloat = 0.18
    static let sideOffset: CGFloat = 14
    static let wideSideOffset: CGFloat = 2
    static let maxDistance: CGFloat = 1.5
    static let sideOpacity: Double = 0.45
    static let centerDeadZone: CGFloat = 0.08
    static let centerBlendWidth: CGFloat = 0.25
    static let perspective: CGFloat = 0.55
    static let reflectionGap: CGFloat = 8
    static let wideViewportThreshold: CGFloat = 700
    static let wideEdgeInset: CGFloat = 12
    static let wideNeighborGap: CGFloat = 2
    private static let narrowCardFraction: CGFloat = 0.60
    private static let wideCardFraction: CGFloat = 0.72
    private static let placeholderAspect: CGFloat = 2.0 / 3.0
    private static func heightLimit(_ h: CGFloat) -> CGFloat { max(0, h - min(12, h * 0.2)) }

    enum LayoutMode {
        case automatic, narrow, wide

        func isWide(viewport: CGFloat) -> Bool {
            switch self {
            case .automatic: PopularHeroCarousel.isWideViewport(viewport)
            case .narrow: false
            case .wide: true
            }
        }
    }

    static func isWideViewport(_ viewport: CGFloat) -> Bool {
        viewport >= wideViewportThreshold
    }

    static func resolvedImageSizes(_ imageSizes: [CGSize?]) -> [CGSize?] {
        let allReady = imageSizes.allSatisfy { size in
            guard let size else { return false }
            return size.width > 0 && size.height > 0
        }
        return allReady ? imageSizes : Array(repeating: nil, count: imageSizes.count)
    }

    static func spacing(in viewport: CGFloat, mode: LayoutMode = .automatic, reduceMotion: Bool = false) -> CGFloat {
        guard mode.isWide(viewport: viewport) else { return itemSpacing }
        if viewport < wideViewportThreshold {
            return reduceMotion ? wideNeighborGap : columnsItemSpacing
        }
        return wideItemSpacing
    }

    static func cardWidth(in viewport: CGFloat, imageSizes: [CGSize?], availableHeight: CGFloat,
                          mode: LayoutMode = .automatic, reduceMotion: Bool = false) -> CGFloat {
        let h = heightLimit(availableHeight)
        let aspects = resolvedImageSizes(imageSizes).map { size -> CGFloat in
            guard let size, size.width > 0, size.height > 0 else { return placeholderAspect }
            return size.width / size.height
        }
        let naturalWidth = h * (aspects.min() ?? placeholderAspect)
        guard mode.isWide(viewport: viewport) else {
            return min(max(0, viewport * narrowCardFraction), naturalWidth)
        }
        let spacing = Self.spacing(in: viewport, mode: mode, reduceMotion: reduceMotion)
        let first = transform(distance: 1, reduceMotion: reduceMotion, sideOffset: wideSideOffset)
        let firstLimit = (viewport / 2 - first.xOffset - spacing) / (1 + projectedHalfWidth(width: 1, transform: first))
        let naturalCap = min(viewport * wideCardFraction, naturalWidth, firstLimit)
        guard viewport >= wideViewportThreshold else { return max(0, naturalCap) }
        let second = transform(distance: 2, reduceMotion: false, sideOffset: wideSideOffset)
        let outerHalfWidth = projectedHalfWidth(width: 1, transform: second)
        let secondLimit = (viewport / 2 - wideEdgeInset - second.xOffset - 2 * spacing) / (2 + outerHalfWidth)
        return max(0, min(naturalCap, secondLimit))
    }

    struct Layout {
        let cardWidth: CGFloat
        let spacing: CGFloat
        let step: CGFloat
        let horizontalMargin: CGFloat
        let isWide: Bool

        var slotWidth: CGFloat { step }

        var neighborCenterDistance: CGFloat { step }

        func neighborOuterEdgeDistance(stepCount: Int = 1, scale: CGFloat = 1,
                                       xOffset: CGFloat = 0) -> CGFloat {
            CGFloat(stepCount) * step + xOffset + cardWidth * scale / 2
        }

        func projectedEdges(at distance: CGFloat, reduceMotion: Bool = false) -> ClosedRange<CGFloat> {
            let transform = PopularHeroCarousel.transform(
                distance: distance, reduceMotion: reduceMotion, sideOffset: isWide ? wideSideOffset : 0
            )
            let center = distance * step + transform.xOffset
            let half = PopularHeroCarousel.projectedHalfWidth(width: cardWidth, transform: transform)
            return (center - half)...(center + half)
        }
    }

    static func layout(in viewport: CGFloat, imageSizes: [CGSize?], availableHeight: CGFloat,
                       mode: LayoutMode = .automatic, reduceMotion: Bool = false) -> Layout {
        let wide = mode.isWide(viewport: viewport)
        let cardWidth = Self.cardWidth(in: viewport, imageSizes: imageSizes,
                                       availableHeight: availableHeight, mode: mode, reduceMotion: reduceMotion)
        let baseSpacing = Self.spacing(in: viewport, mode: mode, reduceMotion: reduceMotion)
        let baseStep = itemStep(cardWidth: cardWidth, spacing: baseSpacing)
        let step: CGFloat
        if wide, viewport < wideViewportThreshold, cardWidth > 0 {
            step = compactWideStep(in: viewport, cardWidth: cardWidth, baseStep: baseStep, reduceMotion: reduceMotion)
        } else {
            step = baseStep
        }
        let spacing = step == baseStep ? baseSpacing : step - cardWidth
        return Layout(
            cardWidth: cardWidth,
            spacing: spacing,
            step: step,
            horizontalMargin: max(0, (viewport - step) / 2),
            isWide: wide
        )
    }

    private static func compactWideStep(in viewport: CGFloat, cardWidth: CGFloat,
                                        baseStep: CGFloat, reduceMotion: Bool) -> CGFloat {
        let halfViewport = viewport / 2
        let visiblePairs = [2, 1].first { count in
            let t = transform(distance: CGFloat(count), reduceMotion: reduceMotion, sideOffset: wideSideOffset)
            let outer = CGFloat(count) * baseStep + t.xOffset + projectedHalfWidth(width: cardWidth, transform: t)
            return outer <= halfViewport + 0.001
        } ?? 1
        let outerTransform = transform(distance: CGFloat(visiblePairs), reduceMotion: reduceMotion,
                                       sideOffset: wideSideOffset)
        let nextTransform = transform(distance: CGFloat(visiblePairs + 1), reduceMotion: reduceMotion,
                                      sideOffset: wideSideOffset)
        let minStepToHideNext = (halfViewport - nextTransform.xOffset
            + projectedHalfWidth(width: cardWidth, transform: nextTransform)) / CGFloat(visiblePairs + 1)
        let maxStepToFitOuter = (halfViewport - outerTransform.xOffset
            - projectedHalfWidth(width: cardWidth, transform: outerTransform)) / CGFloat(visiblePairs)
        guard minStepToHideNext > baseStep, minStepToHideNext <= maxStepToFitOuter else {
            return baseStep
        }
        return minStepToHideNext
    }

    static func projectedHalfWidth(width: CGFloat, transform: CoverTransform) -> CGFloat {
        let radians = transform.angle * .pi / 180
        let halfScale = transform.scale / 2
        let depth = perspective * halfScale * CGFloat(abs(sin(radians)))
        return width * halfScale * CGFloat(abs(cos(radians))) / (1 - depth)
    }

    struct ArtworkMetrics {
        let viewport: CGFloat
        let imageSizes: [CGSize?]
        let mode: LayoutMode
        var reduceMotion = false

        private var resolvedSizes: [CGSize?] {
            PopularHeroCarousel.resolvedImageSizes(imageSizes)
        }

        private func resolvedCardWidth(in slot: CGFloat) -> CGFloat {
            cardWidth(in: viewport, imageSizes: imageSizes, availableHeight: slot, mode: mode, reduceMotion: reduceMotion)
        }

        func drawnHeight(at index: Int, in slot: CGFloat) -> CGFloat {
            let sizes = resolvedSizes
            guard sizes.indices.contains(index) else { return 0 }
            if sizes.count == 1 {
                return fittedSize(imageSize: sizes[index], in: CGSize(width: viewport, height: slot)).height
            }
            let width = resolvedCardWidth(in: slot)
            return artworkHeight(imageSize: sizes[index], width: width, availableHeight: slot)
        }

        func tightSlotHeight(_ slot: CGFloat) -> CGFloat {
            let sizes = resolvedSizes
            guard !sizes.isEmpty else { return slot }
            if sizes.count == 1 {
                return min(slot, drawnHeight(at: 0, in: slot) + min(12, slot * 0.2))
            }
            let width = resolvedCardWidth(in: slot)
            let tallest = sizes.map { artworkHeight(imageSize: $0, width: width, availableHeight: slot) }.max() ?? 0
            return min(slot, tallest + min(12, slot * 0.2))
        }
    }

    static func artworkHeight(imageSize: CGSize?, width: CGFloat, availableHeight: CGFloat) -> CGFloat {
        let h = heightLimit(availableHeight)
        guard let imageSize, imageSize.width > 0, imageSize.height > 0 else {
            return min(h, width / placeholderAspect)
        }
        return min(h, width * imageSize.height / imageSize.width)
    }

    static func fittedSize(imageSize: CGSize?, in cardSize: CGSize) -> CGSize {
        let h = heightLimit(cardSize.height)
        if let imageSize, imageSize.width > 0, imageSize.height > 0 {
            let scale = min(cardSize.width / imageSize.width, h / imageSize.height)
            return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        }
        let w = cardSize.width - min(24, cardSize.width * 0.2)
        return CGSize(width: min(w, h * placeholderAspect), height: h)
    }

    static func itemStep(cardWidth: CGFloat, spacing: CGFloat = itemSpacing) -> CGFloat {
        max(1, cardWidth + spacing)
    }

    static func normalizedDistance(centerX: CGFloat, viewportCenter: CGFloat, step: CGFloat) -> CGFloat {
        guard step > 0, centerX.isFinite, viewportCenter.isFinite else { return 0 }
        let distance = (centerX - viewportCenter) / step
        guard distance.isFinite else { return 0 }
        return min(maxDistance, max(-maxDistance, distance))
    }

    struct CoverTransform: Equatable {
        var angle: Double
        var scale: CGFloat
        var xOffset: CGFloat
        var opacity: Double
    }

    static let identity = CoverTransform(angle: 0, scale: 1, xOffset: 0, opacity: 1)

    static func transform(distance: CGFloat, reduceMotion: Bool,
                          sideOffset: CGFloat = PopularHeroCarousel.sideOffset) -> CoverTransform {
        guard !reduceMotion, distance.isFinite else { return identity }
        let clamped = min(maxDistance, max(-maxDistance, distance))
        let amount = min(1, max(0, (abs(clamped) - centerDeadZone) / centerBlendWidth))
        guard amount > 0 else { return identity }
        let weight = amount * amount * (3 - 2 * amount)
        let turning = min(1, max(-1, clamped))
        let fade = min(1, abs(clamped) / maxDistance)
        let raw = CoverTransform(
            angle: -Double(turning) * maxRotation,
            scale: 1 - min(1, abs(clamped)) * sideScale,
            xOffset: -clamped * sideOffset,
            opacity: 1 - Double(fade) * sideOpacity
        )
        return CoverTransform(
            angle: raw.angle * weight,
            scale: 1 - (1 - raw.scale) * weight,
            xOffset: raw.xOffset * weight,
            opacity: 1 - (1 - raw.opacity) * weight
        )
    }

    static func continuousIndex(visibleMidX: CGFloat, contentInsetX: CGFloat,
                                cardWidth: CGFloat, step: CGFloat) -> Double {
        guard step.isFinite, step > 0, visibleMidX.isFinite else { return 0 }
        let index = (visibleMidX - contentInsetX - step / 2) / step
        return index.isFinite ? index : 0
    }

    static func isSettled(focusedDistance: CGFloat) -> Bool {
        focusedDistance.isFinite && abs(focusedDistance) <= centerDeadZone
    }

    static func zIndex(index: Int, continuousIndex: Double) -> Double {
        -abs(Double(index) - continuousIndex)
    }

    static let bufferCount = 10

    static func pages(for ids: [Int]) -> [Page] {
        guard ids.count > 1 else {
            return ids.enumerated().map {
                Page(pageIndex: $0.offset, posterIndex: $0.offset, posterID: $0.element, group: 0)
            }
        }
        let count = ids.count
        let total = count * (2 * bufferCount + 1)
        return (0..<total).map { page in
            let slot = page / count
            let posterIndex = page % count
            return Page(pageIndex: page, posterIndex: posterIndex, posterID: ids[posterIndex],
                        group: slot - bufferCount)
        }
    }

    struct Page: Identifiable, Equatable {
        let pageIndex: Int
        let posterIndex: Int
        let posterID: Int
        let group: Int
        var id: Int { pageIndex }

        func realPage(in ids: [Int]) -> Int? {
            PopularHeroCarousel.realPage(of: posterID, in: ids)
        }
    }

    static func firstRealPage(in ids: [Int]) -> Int {
        ids.count * bufferCount
    }

    static func centeredPage(for page: Int, in ids: [Int]) -> Int? {
        guard ids.count > 1 else { return ids.isEmpty ? nil : 0 }
        guard page >= 0, page < ids.count * (2 * bufferCount + 1) else { return nil }
        return firstRealPage(in: ids) + page % ids.count
    }

    static func realPage(of posterID: Int, in ids: [Int]) -> Int? {
        guard let offset = ids.firstIndex(of: posterID) else { return nil }
        return firstRealPage(in: ids) + offset
    }

    static func initialPage(selectedID: Int?, in ids: [Int]) -> Int? {
        guard !ids.isEmpty else { return nil }
        let posterID = selectedID.flatMap { ids.contains($0) ? $0 : nil } ?? ids[0]
        return realPage(of: posterID, in: ids)
    }

    static func centeringErrorX(pageIndex: Int, visibleMidX: CGFloat, contentInsetX: CGFloat,
                               cardWidth: CGFloat, step: CGFloat) -> CGFloat {
        guard step.isFinite, step > 0 else { return 0 }
        let error = contentInsetX + CGFloat(pageIndex) * step + step / 2 - visibleMidX
        return error.isFinite ? error : 0
    }

    static let recentreTolerance: CGFloat = 0.5

    static let reflectionFraction: CGFloat = 0.5

    static func reflectionSpace(artworkHeight: CGFloat, slotHeight: CGFloat,
                                 showsReflection: Bool = true) -> CGFloat {
        guard showsReflection, artworkHeight.isFinite, artworkHeight >= 0 else { return 0 }
        let belowCard = PopularHeroCarousel.reflectionGap + artworkHeight * reflectionFraction
        let slack = max(0, slotHeight - artworkHeight) / 2
        return max(0, belowCard - slack)
    }

}

struct PopularHeroArtworkCard: View {
    let artwork: PopularHeroArtwork
    let width: CGFloat
    let height: CGFloat
    let step: CGFloat
    let sideOffset: CGFloat
    let reduceMotion: Bool

    var body: some View {
        surface
            .overlay(alignment: .bottom) {
                if !reduceMotion {
                    PopularHeroReflection(artwork: artwork, width: width, height: height)
                }
            }
            .frame(width: width, height: height)
            .visualEffect { [step, reduceMotion] content, proxy in
                let frame = proxy.frame(in: .scrollView(axis: .horizontal))
                let bounds = proxy.bounds(of: .scrollView(axis: .horizontal)) ?? .zero
                let distance = PopularHeroCarousel.normalizedDistance(
                    centerX: frame.midX,
                    viewportCenter: bounds.width / 2,
                    step: step
                )
                let transform = PopularHeroCarousel.transform(
                    distance: distance, reduceMotion: reduceMotion, sideOffset: sideOffset
                )
                return content
                    .scaleEffect(transform.scale)
                    .rotation3DEffect(
                        .degrees(transform.angle),
                        axis: (x: 0, y: 1, z: 0),
                        perspective: PopularHeroCarousel.perspective
                    )
                    .offset(x: transform.xOffset)
                    .opacity(transform.opacity)
            }
            .contentShape(.interaction, PopularHeroArtwork.outline)
    }

    private var surface: some View {
        artwork.renderedArtwork(width: width, height: height)
    }
}

struct PopularHeroReflection: View {
    let artwork: PopularHeroArtwork
    let width: CGFloat
    let height: CGFloat

    var bottom: CGFloat { height + PopularHeroCarousel.reflectionGap + height * PopularHeroCarousel.reflectionFraction }

    var body: some View {
        artwork.renderedArtwork(width: width, height: height)
            .scaleEffect(y: -1)
            .mask {
                LinearGradient(
                    colors: [.black.opacity(0.35), .clear],
                    startPoint: .top,
                    endPoint: .center
                )
            }
            .offset(y: height + PopularHeroCarousel.reflectionGap)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
