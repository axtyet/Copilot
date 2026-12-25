import SwiftUI
import Foundation

/// 推荐区首屏的横向 Cover Flow。
///
/// 这里只放纯计算和单张封面的视觉，滚动容器在 `PopularHero` 里：
/// 连续距离同时驱动 3D 倾角、缩放、横向收拢和透明度，所以拖动过程中不会
/// 等到 `pageIndex` 变了才跳变。尺寸仍以图片本身的宽高比计算，不裁切海报。
enum PopularHeroCarousel {
    /// 两侧邻卡向中心堆叠的负间距。窄屏保留 Cover Flow 观感；宽屏为了让两侧
    /// 邻卡整张可见，使用正间距把卡片完整排在视口里。
    static let itemSpacing: CGFloat = -24
    /// 分栏模式（轮播与货架不在同列）用轻微负间距放大封面，使相邻封面间隔接近竖屏。
    static let columnsItemSpacing: CGFloat = -2
    /// 宽档把一部分卡间空间还给封面；吸附槽仍以海报中心对齐。
    static let wideItemSpacing: CGFloat = 12
    /// 偏离一个完整步长时的最大倾角。
    static let maxRotation: Double = 52
    /// 偏离中心一个步长时缩到 0.82。
    static let sideScale: CGFloat = 0.18
    /// 偏离中心一个步长时向中间收拢 14pt。
    static let sideOffset: CGFloat = 14
    static let wideSideOffset: CGFloat = 2
    /// 归一化距离只计算到 ±1.5 个步长。
    static let maxDistance: CGFloat = 1.5
    /// 最远端再降低 45% 的不透明度，且随拖动连续变化。
    static let sideOpacity: Double = 0.45
    /// 吸附后的中心卡即使有亚像素/步长误差也必须完全平放。
    static let centerDeadZone: CGFloat = 0.08
    /// 离开死区后在这段距离内平滑拉到原来的连续曲线。
    static let centerBlendWidth: CGFloat = 0.25
    static let perspective: CGFloat = 0.55
    static let reflectionGap: CGFloat = 8
    /// 与 PopularScreen.FeedLayout.wideThreshold 一致：超过它按宽屏完整展示两侧。
    static let wideViewportThreshold: CGFloat = 700
    /// 宽屏上两侧邻卡完整显示时，和视口边缘保留的最小内边距。
    static let wideEdgeInset: CGFloat = 12
    /// 横屏/宽视口里两侧邻卡完整可见时的最小净间隙；不能借 zIndex 掩盖压字。
    static let wideNeighborGap: CGFloat = 2
    private static let narrowCardFraction: CGFloat = 0.60
    private static let wideCardFraction: CGFloat = 0.72
    /// 封面解码完之前的占位宽高比，与货架瓷砖同为 2:3；不做整体缩放。
    private static let placeholderAspect: CGFloat = 2.0 / 3.0
    private static func heightLimit(_ h: CGFloat) -> CGFloat { max(0, h - min(12, h * 0.2)) }

    /// 横屏排版由外层真实布局决定；未指定时才按视口宽度回退，避免拿窄列宽度误判。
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

    /// 只要还有一张封面没解码完，整组就退回占位比例。
    ///
    /// 卡片宽度取的是所有封面里最窄那张的宽高比（`aspects.min()`），而封面是逐张
    /// 异步解码的：每完成一张就重算一次，卡片宽高和 Hero 槽高会连着跳好几次。
    /// 整组等齐再一次性采用真实比例，跳变只发生一次，且与最后一张图出现同时。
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
            // 竖屏/窄视口：中心卡只占 60% 且邻卡紧挨中心。缩放后的邻卡外缘
            // = step + 0.82*w/2，只需 >= W/2 就能一路铺到屏幕边缘被自然裁切。
            return min(max(0, viewport * narrowCardFraction), naturalWidth)
        }
        let spacing = Self.spacing(in: viewport, mode: mode, reduceMotion: reduceMotion)
        let first = transform(distance: 1, reduceMotion: reduceMotion, sideOffset: wideSideOffset)
        let firstLimit = (viewport / 2 - first.xOffset - spacing) / (1 + projectedHalfWidth(width: 1, transform: first))
        let naturalCap = min(viewport * wideCardFraction, naturalWidth, firstLimit)
        // 分栏不为第二层压缩封面，按首层邻卡上限放大封面，使间隔接近竖屏。
        guard viewport >= wideViewportThreshold else { return max(0, naturalCap) }
        // 完整宽屏仍按动画中的第二层留边，启用 Reduce Motion 时尺寸也不会因此放大。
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

        /// 每页吸附槽的宽度：等于一个步长，海报在槽内居中。
        /// `scrollTargetLayout` 对槽对齐而不是对海报本身，吸附中心就与海报宽高比无关。
        var slotWidth: CGFloat { step }

        /// 邻卡中心与视口中心的距离。
        var neighborCenterDistance: CGFloat { step }

        /// 第 offset 层邻卡朝外的边缘到视口中心的距离；大于 viewport/2 就是自然越屏。
        func neighborOuterEdgeDistance(stepCount: Int = 1, scale: CGFloat = 1,
                                       xOffset: CGFloat = 0) -> CGFloat {
            CGFloat(stepCount) * step + xOffset + cardWidth * scale / 2
        }

        /// 两侧共用保守的投影半宽；正值是净空，负值表示可能重叠。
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
            // 槽宽 = step；首尾页的槽中心也要能落在视口中心，所以边距按槽算。
            horizontalMargin: max(0, (viewport - step) / 2),
            isWide: wide
        )
    }

    /// 紧凑宽档（横屏分栏、Duo 合起避开竖栏等）：按实际显示宽度算出能完整放下的邻卡对数（3 张或 5 张），
    /// 并把更外一层邻卡推到视口外，避免在竖栏或栏边被生硬截断或过度拥挤。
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

    /// 用卡宽归一化透视深度（不比按较长边归一化更乐观），取投影较宽的一侧。
    static func projectedHalfWidth(width: CGFloat, transform: CoverTransform) -> CGFloat {
        let radians = transform.angle * .pi / 180
        let halfScale = transform.scale / 2
        let depth = perspective * halfScale * CGFloat(abs(sin(radians)))
        return width * halfScale * CGFloat(abs(cos(radians))) / (1 - depth)
    }

    /// 用同一个尺寸来源算布局与实际画出的矩形，单张图仍走原来的等比适配。
    struct ArtworkMetrics {
        let viewport: CGFloat
        let imageSizes: [CGSize?]
        let mode: LayoutMode
        var reduceMotion = false

        /// 与卡片宽度同一个口径：封面没全部就绪时按占位比例，
        /// 免得 Hero 槽高跟着逐张加载反复变化。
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
        // 骨架/单张占位与轮播占位同为 2:3，不做整体缩放。
        return CGSize(width: min(w, h * placeholderAspect), height: h)
    }

    /// 一个吸附步长。负间距让两侧封面压进中心封面下方，但仍至少前进 1pt，
    /// 避免极小窗口里出现零步长或反向步长。
    static func itemStep(cardWidth: CGFloat, spacing: CGFloat = itemSpacing) -> CGFloat {
        max(1, cardWidth + spacing)
    }

    /// 把封面中心到滚动视口中心的距离归一化为「偏离几个步长」。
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

    /// 指南的连续 3D 变换。`distance` 已经按步长归一化并夹在 ±1.5；
    /// 旋转/缩放在 ±1 个步长处封顶（倾角最多 52°），横向收拢与淡出继续到 ±1.5。
    ///
    /// 居中死区内四项全部是 identity：吸附后中心卡不会因为负间距、contentMargins
    /// 或不同图片宽度造成的小数残差而倾斜。超过死区后在 blend 宽度内用 smoothstep
    /// 连续接入原曲线，边界值和斜率都连续，不会硬切。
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

    /// 滚动过程中的浮点索引：可见区中心正对着第几页的吸附槽。
    /// 只驱动卡片层级，与 visualEffect 一样都按各自的真实几何算，不从 pages 下标猜。
    static func continuousIndex(visibleMidX: CGFloat, contentInsetX: CGFloat,
                                cardWidth: CGFloat, step: CGFloat) -> Double {
        guard step.isFinite, step > 0, visibleMidX.isFinite else { return 0 }
        // 吸附槽宽 = step，槽中心在 inset + i*step + step/2；海报在槽内居中。
        let index = (visibleMidX - contentInsetX - step / 2) / step
        return index.isFinite ? index : 0
    }

    /// 落定判断不靠步长反推索引：只有 visibleRect 与当前吸附卡片中心重合才算到位。
    static func isSettled(focusedDistance: CGFloat) -> Bool {
        focusedDistance.isFinite && abs(focusedDistance) <= centerDeadZone
    }

    /// 外部层级：越接近当前连续索引，zIndex 越高。`.visualEffect` 内不能调用
    /// `.zIndex`，所以只能由卡片外层根据滚动的浮点索引来排。
    static func zIndex(index: Int, continuousIndex: Double) -> Double {
        -abs(Double(index) - continuousIndex)
    }

    /// 首尾各保留多少组完整海报。一次 idle 就归位到中间组，缓冲不会累积消耗；
    /// 顶部焦点区是 10 张，10 组共 10×(2×10+1)=210 页连续滚动空间，足够承接原生惯性甩动。
    /// 用 LazyHStack 只实例化可见区附近的页，注册成本不随总数线性增长。
    static let bufferCount = 10

    /// 大缓冲分页：中间一组真页，首尾各 `bufferCount` 组完整副本。
    /// 任意方向甩动都有后续页，不会撞到数组边界。
    ///
    /// - `posterID`：真实海报 id，按 `ids` 取模。
    /// - `posterIndex`：相对 `items`（真数据数组）的下标。
    /// - `pageIndex`：`pages` 数组下标，也就是 `scrollPosition(id:)` 的稳定 identity。
    ///
    /// 空数组返回空，单个元素只返回真页；两个真页以上才加缓冲。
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
        /// `pages` 数组下标，也是 `scrollPosition(id:)` 的 identity。
        let pageIndex: Int
        let posterIndex: Int
        let posterID: Int
        /// 相对中间真页组的偏移：0 是真页，-bufferCount..<bufferCount 是缓冲组。
        let group: Int
        var id: Int { pageIndex }

        /// 这张海报在 `ids` 里的真页下标（与版式无关）；不在列表中返回 nil。
        func realPage(in ids: [Int]) -> Int? {
            PopularHeroCarousel.realPage(of: posterID, in: ids)
        }
    }

    /// 中间组第一张真页的下标。也是 `initialPage` 的落点。
    static func firstRealPage(in ids: [Int]) -> Int {
        ids.count * bufferCount
    }

    /// 停在缓冲区时，`posterID` 在中间组里对应的页下标；本来就在中间组则原样返回。
    static func centeredPage(for page: Int, in ids: [Int]) -> Int? {
        guard ids.count > 1 else { return ids.isEmpty ? nil : 0 }
        guard page >= 0, page < ids.count * (2 * bufferCount + 1) else { return nil }
        return firstRealPage(in: ids) + page % ids.count
    }

    /// 真页下标只由海报顺序决定，转屏或换版式后仍然指向同一张。
    static func realPage(of posterID: Int, in ids: [Int]) -> Int? {
        guard let offset = ids.firstIndex(of: posterID) else { return nil }
        return firstRealPage(in: ids) + offset
    }

    /// 视图首次出现时落在哪一页：外层选中的海报（转屏前正在看的那张）的真页；
    /// 没有选中项（冷启动）就是中间组第一张。两个分支都不会落在缓冲区。
    static func initialPage(selectedID: Int?, in ids: [Int]) -> Int? {
        guard !ids.isEmpty else { return nil }
        // 选中的海报已不在列表里时，回到中间组第一张。
        let posterID = selectedID.flatMap { ids.contains($0) ? $0 : nil } ?? ids[0]
        return realPage(of: posterID, in: ids)
    }

    /// 停稳后当前页中心相对滚动视口中心的偏差（pt）。
    ///
    /// `visibleMidX` 是 `ScrollGeometry.visibleRect.midX`，与 `contentInsetX`
    /// （`contentInsets.leading`）同在内容坐标系。吸附槽宽 = step，海报在槽内居中，
    /// 所以第 `pageIndex` 页被系统对齐后，可见区中心应对准
    /// `inset + pageIndex * step + step / 2`（槽中心，不是海报中心）。
    /// 版式或安全区变化后 ScrollView 保留旧像素偏移，这个差值就是错位量。
    static func centeringErrorX(pageIndex: Int, visibleMidX: CGFloat, contentInsetX: CGFloat,
                               cardWidth: CGFloat, step: CGFloat) -> CGFloat {
        guard step.isFinite, step > 0 else { return 0 }
        let error = contentInsetX + CGFloat(pageIndex) * step + step / 2 - visibleMidX
        return error.isFinite ? error : 0
    }

    /// 偏差超过它才重新落位；亚像素误差交给系统吸附，不反复纠正。
    static let recentreTolerance: CGFloat = 0.5

    /// 倒影只保留翻转副本靠海报的一半，其余完全透明。
    static let reflectionFraction: CGFloat = 0.5

    /// 海报槽下方要留给倒影的高度：倒影从卡片底部让出间隙后向下淡出，
    /// 卡片在槽内垂直居中，所以先用掉槽内余量，超出的部分才需要额外空间。
    /// 返回 0 表示倒影整段都在槽内。
    static func reflectionSpace(artworkHeight: CGFloat, slotHeight: CGFloat,
                                 showsReflection: Bool = true) -> CGFloat {
        guard showsReflection, artworkHeight.isFinite, artworkHeight >= 0 else { return 0 }
        let belowCard = PopularHeroCarousel.reflectionGap + artworkHeight * reflectionFraction
        let slack = max(0, slotHeight - artworkHeight) / 2
        return max(0, belowCard - slack)
    }

}

/// 一张会随滚动连续 3D 倾倒、缩放、淡出的真实海报。
/// 镜像倒影在卡片内部完成，外层 ScrollView 用 `.scrollClipDisabled()` 放行。
struct PopularHeroArtworkCard: View {
    let artwork: PopularHeroArtwork
    let width: CGFloat
    let height: CGFloat
    let step: CGFloat
    /// 邻卡 xOffset 朝中心收拢会缩短可见外缘；窄屏设为 0 才能贴到物理边缘。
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

/// 指南里的经典倒影：垂直翻转副本、向下让出一个间隙，再只在靠近海报的
/// 半张里用渐变遮罩淡出；倒影不参与点击和读屏。
/// 占高是 `height + reflectionGap + height * reflectionFraction`，之后完全透明，
/// 布局按这个高度留空间，不会出现被裁出的截断边。
struct PopularHeroReflection: View {
    let artwork: PopularHeroArtwork
    let width: CGFloat
    let height: CGFloat

    /// 相对卡片顶部的可见底边。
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
