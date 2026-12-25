import SwiftUI
import Testing
import UIKit
@testable import Runner

@MainActor
struct PopularHeroCarouselTests {
    private typealias C = PopularHeroCarousel

    @Test("真实海报按自身比例定卡宽，滚动步长与吸附索引一致")
    func imageGeometry() {
        #expect(C.itemSpacing < 0)
        #expect(C.maxRotation == 52)
        #expect(C.maxDistance == 1.5)
        #expect(C.centerDeadZone == 0.08)
        #expect(C.centerBlendWidth == 0.25)
        #expect(C.perspective == 0.55)
        let sizes = [CGSize(width: 90, height: 160), CGSize(width: 160, height: 90)]
        for viewport: CGFloat in [242, 320, 358, 390, 568, 744] {
            for height: CGFloat in [160, 240, 380] {
                let layout = C.layout(in: viewport, imageSizes: sizes.map { Optional($0) }, availableHeight: height)
                let w = layout.cardWidth
                #expect(w >= 0)
                #expect(w <= viewport * 0.72 + 0.001)
                let step = layout.step
                #expect(step > 0)
                // 宽屏使用正间距，步长可以大于卡宽；窄屏负间距则相反。
                if layout.isWide {
                    #expect(step == w + C.wideItemSpacing)
                } else {
                    #expect(step <= w)
                }
                #expect(abs(layout.spacing - C.spacing(in: viewport)) < 0.001)
                #expect(abs(layout.horizontalMargin - (viewport - step) / 2) < 0.001)
                for size in sizes {
                    let h = C.artworkHeight(imageSize: size, width: w, availableHeight: height)
                    #expect(abs(w * size.height - h * size.width) < 0.001)
                    #expect(h <= height)
                }
            }
        }
        #expect(C.cardWidth(in: 0, imageSizes: [], availableHeight: 100) == 0)
        #expect(C.isSettled(focusedDistance: .infinity) == false)
        #expect(C.isSettled(focusedDistance: 0) == true)
    }

    @Test("居中死区内完全平放，越过阈值连续平滑接入 Cover Flow")
    func coverFlowTracksContinuousDistance() {
        let identity = C.identity
        for distance in [CGFloat(0), 0.001, -0.001, C.centerDeadZone / 2, -C.centerDeadZone / 2,
                         C.centerDeadZone, -C.centerDeadZone] {
            #expect(C.transform(distance: distance, reduceMotion: false) == identity)
        }

        func rawTransform(_ distance: CGFloat) -> C.CoverTransform {
            let clamped = min(C.maxDistance, max(-C.maxDistance, distance))
            let turning = min(1, max(-1, clamped))
            let fade = min(1, abs(clamped) / C.maxDistance)
            return C.CoverTransform(
                angle: -Double(turning) * C.maxRotation,
                scale: 1 - min(1, abs(clamped)) * C.sideScale,
                xOffset: -clamped * C.sideOffset,
                opacity: 1 - Double(fade) * C.sideOpacity
            )
        }

        func assertMatches(_ distance: CGFloat) {
            let actual = C.transform(distance: distance, reduceMotion: false)
            let raw = rawTransform(distance)
            let amount = min(1, max(0, (abs(distance) - C.centerDeadZone) / C.centerBlendWidth))
            let weight = amount * amount * (3 - 2 * amount)
            #expect(abs(actual.angle - raw.angle * weight) < 1e-9)
            #expect(abs(actual.scale - (1 - (1 - raw.scale) * weight)) < 1e-9)
            #expect(abs(actual.xOffset - raw.xOffset * weight) < 1e-9)
            #expect(abs(actual.opacity - (1 - (1 - raw.opacity) * weight)) < 1e-9)
        }

        for i in 0...150 {
            let distance = CGFloat(i) / 100
            assertMatches(distance)
            assertMatches(-distance)

            #expect(abs(C.transform(distance: distance, reduceMotion: false).angle) <= C.maxRotation)
            #expect(C.transform(distance: distance, reduceMotion: false).opacity >= 0.55 - 1e-9)
            #expect(C.transform(distance: distance, reduceMotion: false).opacity <= 1)
            #expect(abs(C.transform(distance: distance, reduceMotion: false, sideOffset: 0).xOffset) < 1e-9)
            #expect(C.transform(distance: distance, reduceMotion: true) == identity)
            #expect(C.transform(distance: -distance, reduceMotion: true) == identity)
        }

        // smoothstep 在阈值和 blend 终点都是零斜率接入，边界没有跳变。
        for side: CGFloat in [-1, 1] {
            for boundary in [C.centerDeadZone, C.centerDeadZone + C.centerBlendWidth] {
                let before = C.transform(distance: side * (boundary - 0.0001), reduceMotion: false)
                let at = C.transform(distance: side * boundary, reduceMotion: false)
                let after = C.transform(distance: side * (boundary + 0.0001), reduceMotion: false)
                #expect(abs(at.angle - before.angle) < 0.006)
                #expect(abs(after.angle - at.angle) < 0.006)
                #expect(abs(at.scale - before.scale) < 1e-4)
                #expect(abs(after.scale - at.scale) < 1e-4)
                #expect(abs(at.xOffset - before.xOffset) < 0.002)
                #expect(abs(after.xOffset - at.xOffset) < 0.002)
                #expect(abs(at.opacity - before.opacity) < 1e-4)
                #expect(abs(after.opacity - at.opacity) < 1e-4)
            }
        }

        // 完全离开 blend 区后回到指南原来的连续曲线。
        #expect(abs(C.transform(distance: 1, reduceMotion: false).angle + C.maxRotation) < 1e-9)
        #expect(abs(C.transform(distance: 1, reduceMotion: false).scale - 0.82) < 1e-9)
        #expect(abs(C.transform(distance: 1, reduceMotion: false).xOffset + C.sideOffset) < 1e-9)
        // 超出 ±1.5 步长后角度、缩放和透明度都不再继续变化。
        #expect(C.transform(distance: 9, reduceMotion: false) == C.transform(
            distance: C.maxDistance, reduceMotion: false
        ))
        #expect(C.transform(distance: -9, reduceMotion: false) == C.transform(
            distance: -C.maxDistance, reduceMotion: false
        ))
    }

    @Test("首屏落在中间组第一张真页，不是缓冲区第一张")
    func firstRealPageIsInitialTarget() {
        let ids = [10, 11, 12]
        let pages = C.pages(for: ids)
        let firstRealPage = C.firstRealPage(in: ids)
        #expect(firstRealPage == ids.count * C.bufferCount)
        #expect(pages[firstRealPage].posterID == ids[0])
        #expect(pages[firstRealPage].group == 0)
        #expect(pages[0].group == -C.bufferCount)
        #expect(pages[firstRealPage].pageIndex != 0)
        #expect(C.initialPage(selectedID: nil, in: ids) == firstRealPage)
    }

    @Test("大缓冲分页：首尾各 bufferCount 组完整海报，posterID 取模")
    func mainStylePages() throws {
        let ids = [10, 11, 12]
        let pages = C.pages(for: ids)
        #expect(C.bufferCount == 10)
        #expect(pages.count == ids.count * (2 * C.bufferCount + 1))
        #expect(pages.map(\.pageIndex) == Array(0..<pages.count))
        #expect(pages.map(\.posterID) == Array(repeating: ids, count: 2 * C.bufferCount + 1).flatMap { $0 })
        #expect(pages.map(\.posterIndex) == Array(repeating: Array(0..<ids.count), count: 2 * C.bufferCount + 1).flatMap { $0 })
        #expect(pages.map(\.id) == pages.map(\.pageIndex))
        let firstReal = C.firstRealPage(in: ids)
        #expect(pages[firstReal].posterID == ids[0])
        #expect(pages[firstReal + ids.count - 1].posterID == ids.last!)
        #expect(pages[firstReal - 1].posterID == ids.last!) // 左侧缓冲接上最后一张
        #expect(pages[firstReal + ids.count].posterID == ids[0]) // 右侧缓冲接上第一张
        #expect(pages.last?.posterID == ids.last!)

        #expect(C.pages(for: []).isEmpty)
        #expect(C.firstRealPage(in: []) == 0)
        #expect(C.pages(for: [42]).map(\.pageIndex) == [0])
        #expect(C.pages(for: [42]).map(\.posterID) == [42])
        #expect(C.pages(for: [42]).first?.group == 0)
    }

    @Test("连续前进 2N 次不撞墙，idle 后归位到中间组同一张海报")
    func loopContinuesForward() {
        let ids = [10, 11, 12]
        let pages = C.pages(for: ids)
        let firstReal = C.firstRealPage(in: ids)
        var page = firstReal
        // 走完两整轮仍然在 pages 内，海报按 ids 顺序循环，且没有往回翻。
        for step in 0..<(ids.count * 2) {
            #expect(pages.indices.contains(page))
            #expect(pages[page].posterID == ids[step % ids.count])
            page += 1
        }
        #expect(pages.indices.contains(page))
        #expect(page == firstReal + ids.count * 2)

        // 甩到右侧缓冲后，归位目标必须是中间组里同一个 posterID，而不是固定偏移。
        let flung = firstReal + ids.count + 1
        let target = C.centeredPage(for: flung, in: ids)
        #expect(target == firstReal + 1)
        #expect(pages[target ?? -1].posterID == pages[flung].posterID)
        // 左侧缓冲同理。
        let left = firstReal - ids.count - 1
        let leftTarget = C.centeredPage(for: left, in: ids)
        #expect(leftTarget == firstReal + ids.count - 1)
        #expect(pages[leftTarget ?? -1].posterID == pages[left].posterID)
        // 中间组的页不归位（不产生自触发循环）。
        #expect(C.centeredPage(for: firstReal, in: ids) == firstReal)
        #expect(C.centeredPage(for: firstReal + 2, in: ids) == firstReal + 2)
        // 边界外的下标返回 nil，不会静默落到错误海报。
        #expect(C.centeredPage(for: -1, in: ids) == nil)
        #expect(C.centeredPage(for: pages.count, in: ids) == nil)
    }

    @Test("停稳后每页中心与视口中心重合：竖屏 358/390、横屏分栏 229",
          arguments: [CGFloat(358), 390, 229, 744])
    func settledPagesCentered(viewport: CGFloat) {
        let sizes: [CGSize?] = [CGSize(width: 90, height: 160), CGSize(width: 160, height: 90)]
        let mode: C.LayoutMode = viewport == 229 ? .wide : .automatic
        let layout = C.layout(in: viewport, imageSizes: sizes, availableHeight: 300, mode: mode)
        // 系统按 viewAligned(center) 停稳：可见区中心落在第 i 页槽中心。
        // 这里用 ScrollGeometry 的口径反推：可见区中心 = inset + i*step + step/2（槽中心）。
        for page in 0..<12 {
            let settledMidX = layout.horizontalMargin + CGFloat(page) * layout.step + layout.step / 2
            let error = C.centeringErrorX(
                pageIndex: page, visibleMidX: settledMidX, contentInsetX: layout.horizontalMargin,
                cardWidth: layout.cardWidth, step: layout.step
            )
            #expect(abs(error) < 0.5)
            // 版式变化后保留旧像素偏移：偏差必须能被测出来，且与偏移量一一对应。
            for drift: CGFloat in [-37, -0.75, 0.75, 12, 140] {
                let stale = C.centeringErrorX(
                    pageIndex: page, visibleMidX: settledMidX + drift, contentInsetX: layout.horizontalMargin,
                    cardWidth: layout.cardWidth, step: layout.step
                )
                #expect(abs(stale + drift) < 1e-9)
                #expect(abs(stale) > C.recentreTolerance)
            }
        }
    }

    @Test("浮点索引跟随可见区中心：层级用真实几何，不再是常数")
    func continuousIndexTracksVisibleCenter() {
        let cardWidth: CGFloat = 214, step: CGFloat = 190, inset: CGFloat = 88
        for page in 0..<8 {
            let mid = inset + CGFloat(page) * step + step / 2
            let index = C.continuousIndex(
                visibleMidX: mid, contentInsetX: inset, cardWidth: cardWidth, step: step
            )
            #expect(abs(index - Double(page)) < 1e-9)
        }
        // 半页途中落在两页之间；层级随之连续变化，中心卡始终最上层。
        let half = C.continuousIndex(
            visibleMidX: inset + 2.5 * step + step / 2, contentInsetX: inset,
            cardWidth: cardWidth, step: step
        )
        #expect(abs(half - 2.5) < 1e-9)
        #expect(C.zIndex(index: 2, continuousIndex: half) == C.zIndex(index: 3, continuousIndex: half))
        #expect(C.zIndex(index: 2, continuousIndex: half) > C.zIndex(index: 1, continuousIndex: half))
        // 负步长或非有限值不产生 NaN。
        for bad: CGFloat in [0, -1, .nan, .infinity] {
            let index = C.continuousIndex(
                visibleMidX: 500, contentInsetX: inset, cardWidth: cardWidth, step: bad
            )
            #expect(index.isFinite)
        }
    }

    @Test("转屏后按 currentID 反查的页下标仍指向同一张海报")
    func realPageSurvivesLayoutChange() {
        let ids = [10, 11, 12, 13]
        let pages = C.pages(for: ids)
        // 竖屏停在第 3 张（真页下标 3）。横屏分栏版式不参与 pages，下标与海报的对应不变。
        let first = C.firstRealPage(in: ids)
        let portrait = C.realPage(of: 12, in: ids)
        #expect(portrait == first + 2)
        #expect(pages[portrait ?? -1].posterID == 12)
        let landscape = C.layout(in: 229, imageSizes: [CGSize(width: 90, height: 160)],
                                 availableHeight: 300, mode: .wide)
        let narrow = C.layout(in: 390, imageSizes: [CGSize(width: 90, height: 160)], availableHeight: 300)
        #expect(landscape.step != narrow.step) // 步长确实变了，旧偏移不再居中。
        #expect(pages[C.realPage(of: 12, in: ids)!].posterID == 12)
        // 克隆页上的海报回到它的真页，不会落到另一张同海报的克隆上。
        // 缓冲区的海报都能反查到中间组同一张，不会落到别组。
        #expect(C.realPage(of: pages.last!.posterID, in: ids) == first + 2)
        #expect(C.realPage(of: pages[0].posterID, in: ids) == first)
        #expect(C.realPage(of: 99, in: ids) == nil)
        #expect(pages[first + 1].realPage(in: ids) == first + 1)
        #expect(C.pages(for: [42]).first?.realPage(in: [42]) == 0)

        // 转屏会重建 PopularHero，只有外层持有的 selectedID 留下来：首帧必须落回
        // 转屏前那张的真页，不能先显示末尾克隆（封面最后一张、标题第一张）。
        for watched in ids {
            let page = C.initialPage(selectedID: watched, in: ids)
            #expect(page == C.realPage(of: watched, in: ids))
            #expect(pages[page ?? -1].posterID == watched)
            // 版式不参与 pages，横屏分栏 229 宽时下标与海报的对应完全不变。
            #expect(pages[page ?? -1].pageIndex == page)
        }
        #expect(C.initialPage(selectedID: 10, in: ids) == first) // 冷启动/第一张
        #expect(C.initialPage(selectedID: nil, in: ids) == first)
        #expect(C.initialPage(selectedID: 99, in: ids) == first) // 已下线的选中项回第一张
        #expect(C.initialPage(selectedID: 42, in: [42]) == C.firstRealPage(in: [42]))
        #expect(C.initialPage(selectedID: 42, in: []) == nil)
    }

    @Test("倒影空间刚好接住可见底边：竖屏与横屏分栏都不留截断边", arguments: [CGFloat(300), 234])
    func reflectionSpaceCoversVisibleBottom(slotHeight: CGFloat) {
        for artwork: CGFloat in [0, 40, 86, 120, slotHeight - 12] {
            let space = C.reflectionSpace(artworkHeight: artwork, slotHeight: slotHeight)
            // 卡片在槽内垂直居中；倒影可见底边相对槽顶 = 上余量 + h + gap + h/2。
            let cardTop = (slotHeight - artwork) / 2
            let visibleBottom = cardTop + artwork + C.reflectionGap + artwork * C.reflectionFraction
            #expect(space >= visibleBottom - slotHeight - 1e-9) // 底边在裁剪范围内。
            #expect(space <= max(0, visibleBottom - slotHeight) + 1e-9) // 也不多留。
        }
        // Reduce Motion 不画倒影，不留空间；非有限高度同样为 0。
        #expect(C.reflectionSpace(artworkHeight: 288, slotHeight: 300, showsReflection: false) == 0)
        #expect(C.reflectionSpace(artworkHeight: 288, slotHeight: 300) == 146) // 8 + 144 - 6
        #expect(C.reflectionSpace(artworkHeight: 40, slotHeight: 300) == 0) // 矮卡整段在槽内
        #expect(C.reflectionSpace(artworkHeight: .nan, slotHeight: 300) == 0)
    }
    @Test("不同图片宽高比不改变 page 中心：midX 只由 (i-j)*step 决定")
    func pageCentersIgnoreArtworkAspect() {
        let aspectSets: [[CGSize?]] = [
            [CGSize(width: 90, height: 160), CGSize(width: 160, height: 90)],
            [CGSize(width: 160, height: 90), CGSize(width: 90, height: 160)],
            [nil, CGSize(width: 640, height: 80)]
        ]
        for viewport: CGFloat in [358, 744] {
            var steps: [CGFloat] = []
            for sizes in aspectSets {
                let layout = C.layout(in: viewport, imageSizes: sizes, availableHeight: 488)
                steps.append(layout.step)
                // 所有卡共用 cardWidth 外框；artworkHeight 只改变框内图片高度，
                // HStack 仍按同一个 step 排卡，中心不会被图片比例拖偏。
                #expect(layout.cardWidth > 0)
                for size in sizes.compactMap({ $0 }) {
                    let h = C.artworkHeight(imageSize: size, width: layout.cardWidth, availableHeight: 488)
                    #expect(abs(layout.cardWidth * size.height - h * size.width) < 0.001)
                }
            }
            #expect(steps.allSatisfy { abs($0 - steps[0]) < 0.001 })
        }
    }

    @Test("竖屏邻卡延伸越屏，宽屏两侧邻卡完整可见且左右对称")
    func neighborFramingByViewport() {
        let imageSizes: [CGSize?] = [CGSize(width: 90, height: 160), CGSize(width: 160, height: 90)]
        for viewport: CGFloat in [358, 390, 390 + 59] {
            let layout = C.layout(in: viewport, imageSizes: imageSizes, availableHeight: 488)
            let sideOffset: CGFloat = 0
            let transform = C.transform(distance: 1, reduceMotion: false, sideOffset: sideOffset)
            let outer = layout.neighborOuterEdgeDistance(scale: transform.scale, xOffset: transform.xOffset)
            #expect(transform.xOffset == 0)
            #expect(outer >= viewport / 2 + 20) // 真实视口放大后邻卡仍自然越屏
        }
        for viewport: CGFloat in [744, 1024] {
            let layout = C.layout(in: viewport, imageSizes: imageSizes, availableHeight: 488)
            let right = layout.projectedEdges(at: 2).upperBound
            let left = layout.projectedEdges(at: -2).lowerBound
            #expect(right <= viewport / 2 - C.wideEdgeInset + 0.001)
            #expect(abs(left + right) < 0.001)
        }
    }

    @Test("横屏用外层尺寸；从吸附到半页的两张投影不重叠",
          arguments: [CGSize(width: 600, height: 234), CGSize(width: 744, height: 300),
                      CGSize(width: 844, height: 390), CGSize(width: 1024, height: 700)])
    func landscapeColumnsKeepAdjacentCoversClear(size: CGSize) {
        let feed = PopularScreen.FeedLayout(size: size)
        let viewport = feed.mode == .columns ? feed.cardWidth : feed.posterViewportWidth
        let images: [CGSize?] = [CGSize(width: 100, height: 150), CGSize(width: 100, height: 150)]
        #expect(feed.heroFit == .landscape)
        func fittedGeometry(reduceMotion: Bool) -> C.Layout {
            let artwork = C.ArtworkMetrics(viewport: viewport, imageSizes: images, mode: .wide, reduceMotion: reduceMotion)
            let height = feed.heroSize.height
            let reserve = PopularHeroLayout.summaryReserve(height: height, lineHeight: 17)
            let fitted = PopularHeroLayout.allocate(height: height, heading: 58, headingReserve: 78,
                                                   detailsReserve: reserve, actions: 44, fit: .landscape,
                                                   artworkMetrics: artwork)
            return C.layout(in: viewport, imageSizes: images, availableHeight: fitted.artwork,
                            mode: .wide, reduceMotion: reduceMotion)
        }
        let layout = fittedGeometry(reduceMotion: false)
        #expect(layout.isWide)
        #expect(abs(layout.horizontalMargin + layout.step / 2 - viewport / 2) < 0.001)
        for reduceMotion in [false, true] {
            let geometry = fittedGeometry(reduceMotion: reduceMotion)
            let left = geometry.projectedEdges(at: -1, reduceMotion: reduceMotion)
            let right = geometry.projectedEdges(at: 1, reduceMotion: reduceMotion)
            #expect(abs(left.lowerBound + right.upperBound) < 0.001)
            #expect(right.upperBound <= viewport / 2 + 0.001)
            for i in 0...100 {
                let progress = CGFloat(i) / 100
                let first = geometry.projectedEdges(at: -progress, reduceMotion: reduceMotion)
                let second = geometry.projectedEdges(at: 1 - progress, reduceMotion: reduceMotion)
                #expect(second.lowerBound - first.upperBound >= C.wideNeighborGap - 0.001)
            }
        }
        if feed.mode == .columns {
            // 以 dev 原间距与宽度上限为对照，并用相同的投影口径量两版净缝。
            let oldWidth = (viewport / 2 - C.wideSideOffset - 18) / (1 + (1 - C.sideScale) / 2)
            let old = C.Layout(cardWidth: oldWidth, spacing: 18, step: oldWidth + 18,
                               horizontalMargin: (viewport - oldWidth - 18) / 2, isWide: true)
            func settledGap(_ geometry: C.Layout) -> CGFloat {
                geometry.projectedEdges(at: 1).lowerBound - geometry.projectedEdges(at: 0).upperBound
            }
            #expect(layout.cardWidth > oldWidth)
            #expect(settledGap(layout) < settledGap(old))
            if size.width >= 1000 {
                // iPad 分栏下放大的封面间隔与手机竖屏接近。
                let portrait = C.layout(in: 390, imageSizes: images, availableHeight: 488)
                #expect(layout.cardWidth > 120)
                #expect(abs(settledGap(layout) - settledGap(portrait)) < 3)
            }
        }
        let portrait = C.layout(in: 390, imageSizes: images, availableHeight: 488)
        #expect(portrait.spacing == -24)
        #expect(portrait.cardWidth == 234)
    }

    @Test("Duo 合起避开侧边竖栏时按可用宽度排 3 张或 5 张完整封面，不截断更外层邻卡",
          arguments: [CGSize(width: 336, height: 520), CGSize(width: 370, height: 560), CGSize(width: 420, height: 600)])
    func verticalToolbarUsesDisplayableWidthWithoutCrowding(size: CGSize) {
        let feed = PopularScreen.FeedLayout(size: size, posterViewportWidth: size.width,
                                            posterViewportOffsetX: -16, usesVerticalToolbar: true)
        #expect(feed.mode == .narrow)
        #expect(feed.coverFlowMode == .wide)
        #expect(feed.heroSize.height <= size.height - 12 - 120 + 0.001)

        let images: [CGSize?] = [CGSize(width: 100, height: 150), CGSize(width: 100, height: 150)]
        for reduceMotion in [false, true] {
            let layout = C.layout(in: feed.posterViewportWidth, imageSizes: images,
                                  availableHeight: 220, mode: feed.coverFlowMode, reduceMotion: reduceMotion)
            #expect(layout.isWide)
            let half = feed.posterViewportWidth / 2
            let left = layout.projectedEdges(at: -1, reduceMotion: reduceMotion)
            let right = layout.projectedEdges(at: 1, reduceMotion: reduceMotion)
            #expect(abs(left.lowerBound + right.upperBound) < 0.001)
            #expect(right.upperBound <= half + 0.001)
            // 更外层邻卡推到视口外，避免在竖栏边界露出半截。
            let second = layout.projectedEdges(at: 2, reduceMotion: reduceMotion)
            #expect(second.lowerBound >= half - 0.001)
            for i in 0...100 {
                let progress = CGFloat(i) / 100
                let first = layout.projectedEdges(at: -progress, reduceMotion: reduceMotion)
                let next = layout.projectedEdges(at: 1 - progress, reduceMotion: reduceMotion)
                #expect(next.lowerBound - first.upperBound >= C.wideNeighborGap - 0.001)
            }
        }
    }

    @Test("占位与真实 2:3 封面同几何，不做整体缩放",
          arguments: [(CGFloat(390), CGFloat(378)), (CGFloat(744), CGFloat(300))])
    func placeholderGeometryMatchesReadyGeometry(viewport: CGFloat, slot: CGFloat) {
        let ready: [CGSize?] = [CGSize(width: 100, height: 150), CGSize(width: 100, height: 150)]
        let placeholder: [CGSize?] = [nil, nil]
        let readyLayout = C.layout(in: viewport, imageSizes: ready, availableHeight: slot)
        let placeholderLayout = C.layout(in: viewport, imageSizes: placeholder, availableHeight: slot)
        #expect(abs(placeholderLayout.cardWidth - readyLayout.cardWidth) < 0.001)
        let readyHeight = C.artworkHeight(imageSize: ready[0], width: readyLayout.cardWidth,
                                          availableHeight: slot)
        let placeholderHeight = C.artworkHeight(imageSize: nil, width: placeholderLayout.cardWidth,
                                                availableHeight: slot)
        #expect(abs(placeholderHeight - readyHeight) < 0.001)
        let readyMetrics = C.ArtworkMetrics(viewport: viewport, imageSizes: ready, mode: .automatic)
        let placeholderMetrics = C.ArtworkMetrics(viewport: viewport, imageSizes: placeholder, mode: .automatic)
        #expect(abs(placeholderMetrics.tightSlotHeight(slot)
                    - readyMetrics.tightSlotHeight(slot)) < 0.001)
        // 骨架/单张占位同口径：2:3，不整体缩放。
        let fitted = C.fittedSize(imageSize: nil, in: CGSize(width: viewport, height: slot))
        #expect(abs(fitted.width / fitted.height - 2.0 / 3.0) < 0.001)
    }

    @Test("滚动视口的浮点索引决定卡片层级，中心卡始终最上层")
    func depthFollowsContinuousIndex() {
        let continuous = 2.3
        let center = C.zIndex(index: 2, continuousIndex: continuous)
        let right = C.zIndex(index: 3, continuousIndex: continuous)
        let left = C.zIndex(index: 1, continuousIndex: continuous)
        #expect(center > right && center > left)
        #expect(right > left)
        #expect(C.zIndex(index: 2, continuousIndex: 2) == 0)
        #expect(C.zIndex(index: 1, continuousIndex: 2) == -1)
    }

    @Test("封面中心到视口中心的距离按步长归一化并夹在 ±1.5")
    func normalizedDistanceUsesStepAndClamps() {
        #expect(C.normalizedDistance(centerX: 200, viewportCenter: 100, step: 100) == 1)
        #expect(C.normalizedDistance(centerX: 0, viewportCenter: 100, step: 100) == -1)
        #expect(C.normalizedDistance(centerX: 999, viewportCenter: 100, step: 100) == C.maxDistance)
        #expect(C.normalizedDistance(centerX: -999, viewportCenter: 100, step: 100) == -C.maxDistance)
        #expect(C.normalizedDistance(centerX: 200, viewportCenter: 100, step: 0) == 0)
        #expect(C.normalizedDistance(centerX: .nan, viewportCenter: 100, step: 100) == 0)
    }

}
