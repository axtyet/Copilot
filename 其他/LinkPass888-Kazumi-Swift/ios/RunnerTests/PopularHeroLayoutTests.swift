import SwiftUI
import Testing
import UIKit
@testable import Runner

@MainActor
struct PopularHeroLayoutTests {
    @Test("固定版式在简介预留量的两个过渡点仍按外层预算返回尺寸")
    func fixedHeroKeepsBudgetAtReserveTransitions() throws {
        for width: CGFloat in [300, 620] {
            for height in [399, 400, 559, 560] {
                let size = CGSize(width: width, height: CGFloat(height))
                let render = try snapshot(hero(size: size).frame(height: size.height))
                #expect(render.height == height)
                #expect(render.width == Int(width))
            }
        }
    }

    @Test("短宽窗不溢出，双栏保持原卡宽和货架宽")
    func viewportBudgets() throws {
        let short = PopularScreen.FeedLayout(size: CGSize(width: 600, height: 234))
        #expect(short.mode == .narrow)
        #expect(short.isStackedWithShelves == true)
        #expect(short.maxSummaryLines == 4)
        #expect(short.heroSize == CGSize(width: 568, height: 222))
        #expect(short.shelfWidth == 600)
        let rendered = try snapshot(hero(size: short.heroSize, type: .accessibility5).frame(height: short.heroSize.height))
        #expect(rendered.height == 222)

        let columns = PopularScreen.FeedLayout(size: CGSize(width: 1024, height: 700))
        #expect(columns.mode == .columns)
        #expect(columns.isStackedWithShelves == false)
        #expect(columns.maxSummaryLines == nil)
        #expect(columns.columnsHeroTopInset > 0)
        #expect(columns.heroSize == CGSize(width: 322, height: 700 - columns.columnsHeroTopInset))
        #expect(columns.shelfWidth == 646)
        let wide = PopularScreen.FeedLayout(size: CGSize(width: 768, height: 900))
        #expect(wide.mode == .wideStack)
        #expect(wide.isStackedWithShelves == true)
        #expect(wide.maxSummaryLines == 4)
        #expect(wide.heroSize.width == 736)
        #expect(wide.shelfWidth == 768)
    }

    @Test("横屏分栏把扣除标题对齐后的高度交给布局，短单栏仍只扣页顶 12pt")
    func landscapeColumnsReclaimBottomPadding() throws {
        let titleLine = UIFont.preferredFont(forTextStyle: .title3).lineHeight
        let expectedShelfTitleTop = 12 + max(0, (44 - titleLine) / 2)
        for size in [CGSize(width: 744, height: 300), CGSize(width: 1024, height: 700)] {
            let layout = PopularScreen.FeedLayout(size: size)
            #expect(layout.mode == .columns)
            #expect(layout.columnsHeroTopInset > 0)
            #expect(abs((layout.columnsHeroTopInset + 6) - expectedShelfTitleTop) <= 0.6)
            #expect(layout.heroSize.height == size.height - layout.columnsHeroTopInset)
            let heights = PopularHeroLayout.allocate(
                height: layout.heroSize.height, heading: 60, actions: 44
            ) { $0 }
            #expect(heights.artwork + heights.heading + heights.details + heights.actions == layout.heroSize.height)
        }
        let narrow = PopularScreen.FeedLayout(size: CGSize(width: 600, height: 234))
        #expect(narrow.mode == .narrow)
        #expect(narrow.columnsHeroTopInset == 0)
        #expect(narrow.heroSize == CGSize(width: 568, height: 222)) // 单栏仍只扣 12pt。
    }

    @Test("竖栏只扣一次，海报吸附中心在真实可用范围；无栏竖屏仍贴边")
    func narrowPosterViewportUsesDrawableWidth() {
        typealias Feed = PopularScreen.FeedLayout
        // 分屏时 feed 在窗口内可有非零原点，计算结果仍以 feed 左边为零。
        let safe = CGRect(x: 140, y: 0, width: 370, height: 800)
        let rawFeed = CGRect(x: 140, y: 70, width: 430, height: 600)
        let localSafeX = Feed.localWindowSafeX(safe, viewportInWindow: rawFeed)
        #expect(localSafeX == 0...370)
        let notYetInset = Feed.horizontalViewport(width: 430, leftInset: 0, rightInset: 0,
                                                  localSafeX: localSafeX, respectsHorizontalSafeArea: true)
        let alreadyInset = Feed.horizontalViewport(width: 370, leftInset: 0, rightInset: 60,
                                                   localSafeX: localSafeX, respectsHorizontalSafeArea: true)
        for viewport in [notYetInset, alreadyInset] {
            #expect(viewport.contentWidth == 370)
            #expect(viewport.posterWidth == 370)
            #expect(viewport.contentOffsetX == 0)
            let layout = PopularHeroCarousel.layout(in: viewport.posterWidth, imageSizes: [], availableHeight: 300)
            let firstSlotCenter = layout.horizontalMargin + layout.slotWidth / 2
            #expect(abs(16 + viewport.posterOffsetX + firstSlotCenter - 185) < 0.001)
        }
        let inWindow = CGRect(x: 100, y: 70, width: 430, height: 600)
        let safeWithLeftBar = CGRect(x: 148, y: 0, width: 370, height: 800)
        let leftBar = Feed.horizontalViewport(width: 430, leftInset: 0, rightInset: 0,
                                             localSafeX: Feed.localWindowSafeX(safeWithLeftBar, viewportInWindow: inWindow),
                                             respectsHorizontalSafeArea: true)
        #expect(leftBar.contentOffsetX == 48)
        #expect(leftBar.contentOffsetX + leftBar.posterWidth / 2 == 233)
        let phone = Feed.horizontalViewport(width: 382, leftInset: 8, rightInset: 0,
                                           localSafeX: 0...382, respectsHorizontalSafeArea: false)
        #expect(phone.contentWidth == 382)
        #expect(phone.posterWidth == 390)
        #expect(8 + 16 + phone.posterOffsetX == 0)
    }

    @Test("货架封面穿过右侧竖栏：单栏延伸竖栏宽，分栏再补 sidePadding，无竖栏不延伸")
    func shelfBleedThroughVerticalToolbar() {
        typealias Feed = PopularScreen.FeedLayout
        let stacked = Feed(size: CGSize(width: 370, height: 800),
                           usesVerticalToolbar: true, shelfTrailingBleed: 60)
        #expect(stacked.shelfBleedWidth == 60)
        #expect(stacked.shelfWidth + stacked.shelfBleedWidth == 430)
        let columns = Feed(size: CGSize(width: 1024, height: 700),
                           usesVerticalToolbar: true, shelfTrailingBleed: 60)
        #expect(columns.mode == .columns)
        #expect(columns.shelfBleedWidth == 76)
        let noBar = Feed(size: CGSize(width: 1024, height: 700))
        #expect(noBar.shelfBleedWidth == 0)
    }

    @Test("首屏与循环分页：初始真页在中间组、缓冲首尾、标题跟随当前页")
    func paginationFollowsMain() {
        let ids = [10, 11, 12]
        let pages = PopularHeroCarousel.pages(for: ids)
        let firstReal = PopularHeroCarousel.firstRealPage(in: ids)
        #expect(pages[firstReal].posterID == 10)
        #expect(pages[firstReal + 1].posterID == 11)
        // 首尾是完整缓冲组，不是单张克隆；任一端都还能继续翻页。
        #expect(pages.first?.posterID == 10)
        #expect(pages.last?.posterID == 12)
        #expect(pages.count > ids.count * 4)
        // 标题由 pages[pageIndex].posterID 驱动；归位到中间组同海报后仍一致。
        #expect(PopularHeroCarousel.centeredPage(for: firstReal - 1, in: ids) == firstReal + 2)
        #expect(pages[firstReal + 2].posterID == 12)
    }

    @Test("倒影的可见底边只由卡高与保留比例决定，布局按它留空间")
    func reflectionBottomMatchesLayoutReserve() {
        for height: CGFloat in [40, 120, 288] {
            let reflection = PopularHeroReflection(
                artwork: PopularHeroArtwork(image: nil, size: CGSize(width: 60, height: 80)),
                width: 120, height: height
            )
            let expected = height + PopularHeroCarousel.reflectionGap + height * PopularHeroCarousel.reflectionFraction
            #expect(reflection.bottom == expected)
            // 槽高正好等于卡高（最紧的横屏分栏）时，布局留出的空间就是整段倒影。
            let space = PopularHeroCarousel.reflectionSpace(artworkHeight: height, slotHeight: height)
            #expect(height + space == reflection.bottom)
        }
    }

    @Test("按实测占高分配，收掉超长简介后仍保留播放热区和海报")
    func measuredHeightBudget() {
        let full = PopularHeroLayout.allocate(height: 560, heading: 50, detailsReserve: 148, actions: 56) { budget in
            min(148, budget)
        }
        #expect(full.details == 148)
        #expect(full.artwork == 306)
        #expect(full.details == 560 - full.artwork - full.heading - full.actions)
        let smaller = PopularHeroLayout.allocate(height: 560, heading: 50, detailsReserve: 60, actions: 56) { _ in 60 }
        #expect(smaller.artwork == 380) // 394pt 的余量受全档统一的海报上限约束。
        #expect(smaller.details == 60)
        #expect(smaller.contentHeight == 546)
        let accessible = PopularHeroLayout.allocate(height: 222, heading: 140, actions: 56) { budget in
            #expect(budget == 0)
            return 0
        }
        #expect(accessible.actions == 56)
        #expect(accessible.heading == 122)
        #expect(accessible.artwork == 44)
        #expect(accessible.details == 0)
    }

    @Test("标题、按钮高度相同时，无简介的海报在两个档位分界都不倒缩")
    func artworkDoesNotShrinkAtTierBoundaries() {
        func artworkHeight(at height: CGFloat) -> CGFloat {
            PopularHeroLayout.allocate(height: height, heading: 60, actions: 48) { _ in 0 }.artwork
        }

        #expect(artworkHeight(at: 399) == 291)
        #expect(artworkHeight(at: 400) == 292)
        #expect(artworkHeight(at: 559) == 380)
        #expect(artworkHeight(at: 560) == 380)
    }

    @Test("单行变双行题名时封面不缩，增加的一行只吃掉简介预算")
    func titleGrowthOnlyConsumesSummary() {
        func layout(_ heading: CGFloat, _ fullSummary: CGFloat) -> PopularHeroLayout.Heights {
            PopularHeroLayout.allocate(height: 500, heading: heading, headingReserve: 72,
                                       detailsReserve: 51, actions: 44) { min(fullSummary, $0) }
        }
        let one = layout(50, 400), two = layout(72, 400)
        for test in [one, two, layout(50, 0), layout(50, 17), layout(72, 51)] {
            #expect(test.artwork == 333)
            #expect(test.actions == 44)
        }
        #expect(one.artwork + one.heading == 383)
        #expect(two.artwork + two.heading == 405)
        // 多行简介时详情吃满封面/标题之后到播放区之前的整条可用带。
        #expect(one.details == 73 && two.details == 51)
        #expect(one.artwork + one.heading + one.details + one.actions == 500)
        #expect(two.artwork + two.heading + two.details + two.actions == 500)
        #expect(layout(50, 0).details == 0)
        #expect(layout(50, 17).details == 17)
        for h: CGFloat in [399, 559] {
            func art(_ h: CGFloat) -> CGFloat {
                PopularHeroLayout.allocate(height: h, heading: 72, headingReserve: 72,
                    detailsReserve: PopularHeroLayout.summaryReserve(height: h, lineHeight: 18),
                    actions: 44) { $0 }.artwork
            }
            #expect(art(h + 1) >= art(h))
        }
    }

    @Test("封面和标题从顶边锚定，开始观看紧跟年份评分下面，简介排在按钮下面且无空隙")
    func anchorsCoverTitleAndPlayback() throws {
        let size = CGSize(width: 320, height: 488)
        let layout = PopularHeroLayout(size: size, headingReserve: 80, detailsReserve: 100) {
            Color(red: 1, green: 0, blue: 0)
            Color(red: 0, green: 0, blue: 1).frame(height: 80)
            Color(red: 0, green: 1, blue: 0).frame(height: 100)
            Color(red: 1, green: 1, blue: 0).frame(height: 44)
        }
        let render = try snapshot(layout.frame(width: size.width, height: size.height))
        let art = try rows(in: render, x: 2, matching: .red)
        let heading = try rows(in: render, x: 2, matching: .blue)
        let actions = try rows(in: render, x: 2, matching: .yellow)
        let details = try rows(in: render, x: 2, matching: .green)

        #expect(art.first == 0)
        #expect(heading.first == (art.last ?? 0) + 1)
        #expect(actions.first == (heading.last ?? 0) + 1)
        #expect(details.first == (actions.last ?? 0) + 1)
        #expect(details.count == 100)
        #expect(details.last == render.height - 1)
    }

    @Test("大字号与短高度降级后仍保留标题和播放区，不给核心操作留下裁切")
    func dynamicTypeAndShortHeightKeepCoreActions() throws {
        let size = CGSize(width: 320, height: 240)
        func layout(_ type: DynamicTypeSize) -> some View {
            PopularHeroLayout(size: size) {
                Color(red: 1, green: 0, blue: 0)
                Text("标题和评分 9.5")
                    .font(.title3.bold())
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(height: 0)
                PopularHeroPlayButton(poster: Self.poster)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Color(red: 0, green: 0, blue: 1))
            }
            .dynamicTypeSize(type)
        }
        let normal = try snapshot(layout(.large))
        let accessible = try snapshot(layout(.accessibility5))
        let normalArt = try rows(in: normal, x: 2, matching: .red)
        let accessibleArt = try rows(in: accessible, x: 2, matching: .red)
        #expect(accessibleArt.count > 0)
        #expect(accessibleArt.count < normalArt.count)
        for image in [normal, accessible] {
            let art = try rows(in: image, x: 2, matching: .red)
            let actions = try rows(in: image, x: 2, matching: .blue)
            #expect(actions.count >= 44)
            #expect((actions.first ?? 0) > (art.last ?? image.height))
            #expect((actions.last ?? image.height) < image.height)
        }
    }

    @Test("竖图与横图都居中等比显示，只在照片本身的四角露出页底")
    func artworkFitsBothOrientations() throws {
        let viewport = CGSize(width: 320, height: 240)
        let colors: [Ink] = [.red, .green, .blue, .yellow]
        for original in [CGSize(width: 90, height: 160), CGSize(width: 160, height: 90)] {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let cover = UIGraphicsImageRenderer(size: original, format: format).image { context in
                for (index, color) in colors.enumerated() {
                    context.cgContext.setFillColor(color.uiColor.cgColor)
                    context.fill(CGRect(x: CGFloat(index % 2) * original.width / 2,
                                        y: CGFloat(index / 2) * original.height / 2,
                                        width: original.width / 2, height: original.height / 2))
                }
            }
            let render = try snapshot(PopularHeroArtwork(image: cover, size: viewport).background(pageBackground))
            let scale = min(320 / original.width, 228 / original.height)
            let x = (viewport.width - original.width * scale) / 2
            let y = (viewport.height - original.height * scale) / 2
            let left = Int(x.rounded(.up)), right = Int((viewport.width - x).rounded(.down)) - 1
            let top = Int(y.rounded(.up)), bottom = Int((viewport.height - y).rounded(.down)) - 1
            let corners = [(left, top, 1, 1), (right, top, -1, 1), (left, bottom, 1, -1), (right, bottom, -1, -1)]
            for ((cornerX, cornerY, dx, dy), color) in zip(corners, colors) {
                #expect(try pixel(render, x: cornerX + dx, y: cornerY + dy).matches(.magenta))
                #expect(try pixel(render, x: cornerX + 12 * dx, y: cornerY + 12 * dy).matches(color))
            }
            // 留白保持居中；竖图不拉宽，横图不拉高。
            if original.width < original.height {
                for sx in [left - 5, right + 5] {
                    #expect(try pixel(render, x: sx, y: 120).matches(.magenta))
                }
            } else {
                for sy in [top - 5, bottom + 5] {
                    #expect(try pixel(render, x: 160, y: sy).matches(.magenta))
                }
            }
        }
    }

    @Test("真实轮播的超宽海报在卡片两侧保留原图边缘像素，槽位内没有灰底")
    func wideArtworkReachesBothCardEdges() throws {
        let size = CGSize(width: 320, height: 488)
        let original = CGSize(width: 640, height: 80)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let cover = UIGraphicsImageRenderer(size: original, format: format).image { context in
            context.cgContext.setFillColor(Ink.green.uiColor.cgColor)
            context.fill(CGRect(origin: .zero, size: original))
            context.cgContext.setFillColor(Ink.red.uiColor.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 8, height: original.height))
            context.cgContext.setFillColor(Ink.blue.uiColor.cgColor)
            context.fill(CGRect(x: original.width - 8, y: 0, width: 8, height: original.height))
        }

        let render = try snapshot(hero(size: size, initialImage: cover).background(pageBackground))
        let imageRows = try rows(in: render, x: render.width / 2, matching: .green)
        #expect(abs(imageRows.count - 40) <= 1) // 等比缩到 320pt 宽后应高 40pt。
        let top = try #require(imageRows.first)
        let bottom = try #require(imageRows.last)
        let middle = (top + bottom) / 2
        #expect(try pixel(render, x: 1, y: middle).matches(.red))
        #expect(try pixel(render, x: render.width - 2, y: middle).matches(.blue))
        for y in [top + 1, bottom - 1] {
            #expect(try pixel(render, x: 1, y: y).matches(.magenta))
            #expect(try pixel(render, x: render.width - 2, y: y).matches(.magenta))
        }
        // 图外的轮播卡片区域保持透明，不再有灰色整卡。
        #expect(try pixel(render, x: 48, y: 2).matches(.magenta))
    }

    @Test("占位的圆角也裁在可见矩形上，而不是整个槽位")
    func placeholderRoundsVisibleBounds() throws {
        let viewport = CGSize(width: 320, height: 240)
        let artwork = PopularHeroArtwork(image: nil, size: viewport, isLoading: true)
            .environment(\.colorScheme, .light)
        let render = try snapshot(artwork.background(pageBackground))
        // 152×228 的居中占位从 (84, 6) 开始。
        #expect(try pixel(render, x: 85, y: 7).matches(.magenta))
        #expect(try !pixel(render, x: 96, y: 18).matches(.magenta))
        #expect(try !pixel(render, x: 85, y: 120).matches(.magenta))
    }

    @Test("Hero 元数据按评分、年份、已有集数拼接，并且缺项不留分隔符")
    func metadataFormatsPresentFields() {
        let locale = Locale(identifier: "zh-Hans-CN")
        var poster = PopularPoster(id: 10, name: "示例", airDate: "2026-10-01", rating: 9.24, totalEpisodes: 12)
        let full = PopularHeroMetadata(poster: poster, locale: locale)
        #expect(full.visible == "★ 9.2 · 2026 · 12 集")
        #expect(full.spoken == "评分 9.2，2026，12 集")
        poster.airDate = "unknown"
        #expect(PopularHeroMetadata(poster: poster, locale: locale).visible == "★ 9.2 · 12 集")
        poster.airDate = "2026-10-01"
        poster.totalEpisodes = 0
        #expect(PopularHeroMetadata(poster: poster, locale: locale).visible == "★ 9.2 · 2026")
    }

    @Test("Hero 缺评分时显示本地化的暂无评分")
    func metadataUsesMissingScoreCopy() {
        let locale = Locale(identifier: "zh-Hans-CN")
        var poster = PopularPoster(id: 10, name: "示例", airDate: "2026-10-01", totalEpisodes: 12)
        #expect(PopularHeroMetadata(poster: poster, locale: locale).visible == "暂无评分 · 2026 · 12 集")
        poster.airDate = ""
        poster.totalEpisodes = 0
        let missing = PopularHeroMetadata(poster: poster, locale: locale)
        #expect(missing.visible == "暂无评分")
        #expect(missing.spoken == missing.visible)
        poster.rating = .infinity
        #expect(PopularHeroMetadata(poster: poster, locale: locale).visible == "暂无评分")
    }

    @Test("年份和集数在三个档位的真实 Hero 中都可见", arguments: [399, 488, 720])
    func metadataRendersInEveryTier(height: Int) throws {
        let size = CGSize(width: 320, height: CGFloat(height))
        func render(_ poster: PopularPoster) throws -> Data {
            let image = try snapshot(hero(size: size, items: [poster]))
            return try #require(image.dataProvider?.data) as Data
        }

        let full = try render(Self.poster)
        var noYear = Self.poster
        noYear.airDate = ""
        #expect(try render(noYear) != full)
        var noEpisodes = Self.poster
        noEpisodes.totalEpisodes = 0
        #expect(try render(noEpisodes) != full)
    }

    @Test("同宽同字号下短简介只占一行，长简介多用整行但不超预算")
    func summaryUsesActualTextHeight() throws {
        let prefix = (1...7).map { "Line \($0) 文本" }.joined(separator: "\n")
        let first = prefix + "\nMMMMMMMM"
        let second = prefix + "\nWWWWWWWW"
        func render(_ summary: String, budget: CGFloat) throws -> CGImage {
            try snapshot(PopularHeroSummaryLayout {
                Text(verbatim: summary).font(.system(size: 14)).lineLimit(nil).truncationMode(.tail)
            }
            .frame(maxWidth: .infinity)
            .background(Color(red: 0, green: 1, blue: 0))
            .frame(width: 180, height: budget, alignment: .top)
            .background(pageBackground))
        }
        func band(_ image: CGImage) throws -> Int { try rows(in: image, x: 2, matching: .green).count }
        func bytes(_ image: CGImage) throws -> Data { try #require(image.dataProvider?.data) as Data }

        let short = try band(render("短简介", budget: 93))
        #expect(short > 10 && short < 24)
        let constrained = try render(first, budget: 93)
        let used = try band(constrained)
        #expect(used > 3 * short && used <= 93)
        #expect(try bytes(render(second, budget: 93)) == bytes(constrained))
        #expect(try bytes(render(first, budget: 180)) != bytes(render(second, budget: 180)))
    }

    @Test("横屏短简介后立即排播放区，长简介用足可用带，两者封面大小相同")
    func landscapeSummaryAndActionsFollowContent() {
        let metrics = PopularHeroCarousel.ArtworkMetrics(
            viewport: 229, imageSizes: [CGSize(width: 100, height: 150), nil], mode: .wide
        )
        func layout(lines: CGFloat) -> PopularHeroLayout.Heights {
            PopularHeroLayout.allocate(height: 300, heading: 58, headingReserve: 78, actions: 44,
                                       fit: .landscape, artworkMetrics: metrics) { budget in
                min(lines, (budget / 17).rounded(.down)) * 17
            }
        }
        let short = layout(lines: 1), long = layout(lines: 20)
        #expect(short.details == 17)
        #expect(long.details == 68)
        #expect(short.artwork == long.artwork)
        #expect(short.actions == 44 && long.actions == 44)
        #expect(long.contentHeight - short.contentHeight == 51)
        #expect(300 - long.contentHeight < 17)
    }

    @Test("真实 Hero 在父 LazyVStack 内收高，下一排跟随短文、长文和空白简介",
          arguments: [CGSize(width: 390, height: 844), CGSize(width: 600, height: 234), CGSize(width: 768, height: 1024)])
    func heroNaturalHeightMovesFollowingShelf(viewport: CGSize) throws {
        let feed = PopularScreen.FeedLayout(size: viewport)
        let size = feed.heroSize
        let imageSize = CGSize(width: 640, height: 80)
        let image = UIGraphicsImageRenderer(size: imageSize).image { context in
            context.cgContext.setFillColor(UIColor.red.cgColor)
            context.fill(CGRect(origin: .zero, size: imageSize))
        }
        let shelfSpacing: CGFloat = 14
        let shelfHeight: CGFloat = 8

        func shelfStart(after summary: String) throws -> Int {
            var poster = Self.poster
            poster.summary = summary
            let render = try snapshot(LazyVStack(spacing: 0) {
                hero(size: size, items: [poster], initialImage: image,
                     layoutFit: feed.heroFit, maxSummaryLines: feed.maxSummaryLines)
                    .id("hero")
                Color(uiColor: Ink.green.uiColor)
                    .frame(width: size.width, height: shelfHeight)
                    .padding(.top, shelfSpacing)
            })
            let first = try #require(rows(in: render, x: 2, matching: .green).first)
            #expect(abs(first - (render.height - Int(shelfHeight))) <= 1)
            return first
        }

        let empty = try shelfStart(after: "")
        let short = try shelfStart(after: "One line")
        let four = try shelfStart(after: "Line 1\nLine 2\nLine 3\nLine 4")
        let ten = try shelfStart(after: (1...10).map { "Line \($0)" }.joined(separator: "\n"))
        #expect(short > empty)
        #expect(four > short)
        if feed.isStackedWithShelves {
            // 与货架在同一列时固定最多显示四行，超出四行不再撑高轮播区。
            #expect(ten == four)
        }
        #expect(short - Int(shelfSpacing) < Int(size.height))
    }

    @Test("实际 Hero 从 Layout 的自然高度进入横向滚动视口与父级纵向堆栈")
    func naturalHeightReachesHeroAndFeedViewTree() throws {
        let feed = PopularScreen.FeedLayout(size: CGSize(width: 744, height: 300))
        let poster = Self.poster
        let blank = PopularPoster(id: poster.id, name: poster.name, summary: "",
                                  airDate: poster.airDate, rating: poster.rating, totalEpisodes: poster.totalEpisodes)
        func height(_ item: PopularPoster) throws -> Int {
            try snapshot(hero(size: feed.heroSize, items: [item], layoutFit: feed.heroFit)).height
        }
        let long = try height(poster)
        let empty = try height(blank)
        #expect(long > empty)
        #expect(long < 300)

        // 对齐 Production 的链路：自定义 Layout -> .frame(width:) -> LazyVStack -> ScrollView 视口。
        // 封面 ScrollView 内的 .frame(width:height:) 不参与这个高度；palette 仍能看到同一视口。
        let stack = try snapshot(ScrollView {
            LazyVStack(spacing: 0) {
                hero(size: feed.heroSize, items: [poster], layoutFit: feed.heroFit)
                Color(uiColor: Ink.green.uiColor).frame(width: feed.heroSize.width, height: 8)
            }
            .frame(width: feed.heroSize.width)
        }
        .frame(width: feed.heroSize.width, height: 300))
        let shelf = try #require(rows(in: stack, x: 2, matching: .green).first)
        #expect(shelf >= long)
        #expect(shelf <= long + 1) // 栅格化误差最多 1pt。
        let layout = C.layout(in: feed.cardWidth, imageSizes: [nil],
                              availableHeight: feed.heroSize.height, mode: .wide)
        #expect(layout.slotWidth > 0)
        #expect(abs(layout.horizontalMargin + layout.slotWidth / 2 - feed.cardWidth / 2) < 0.001)
    }

    @Test("iPhone 横屏分栏下无论片名长短都稳定留出简介，不会有的显示一行有的不显示")
    func landscapePhoneColumnsShowSummaryForBothShortAndLongTitles() throws {
        let feed = PopularScreen.FeedLayout(size: CGSize(width: 744, height: 300))
        #expect(feed.mode == .columns)
        #expect(feed.heroFit == .landscape)
        #expect(PopularHeroLayout.summaryReserve(height: feed.heroSize.height, lineHeight: 17) >= 23)

        let imageSize = CGSize(width: 120, height: 180)
        let image = UIGraphicsImageRenderer(size: imageSize).image { context in
            context.cgContext.setFillColor(UIColor.red.cgColor)
            context.fill(CGRect(origin: .zero, size: imageSize))
        }
        let shortTitle = PopularPoster(
            id: 1, name: "短片名", summary: "这是一段用来确认横屏简介稳定显示的剧情简介内容。",
            airDate: "2026-10-01", rating: 9.1, totalEpisodes: 12
        )
        let longTitle = PopularPoster(
            id: 2, name: "这是一部名字非常非常长在窄分栏里本来会折成两行的番剧完整标题",
            summary: "这是一段用来确认横屏简介稳定显示的剧情简介内容。",
            airDate: "2026-10-01", rating: 9.1, totalEpisodes: 12
        )
        let emptySummary = PopularPoster(
            id: 3, name: "这是一部名字非常非常长在窄分栏里本来会折成两行的番剧完整标题",
            summary: "",
            airDate: "2026-10-01", rating: 9.1, totalEpisodes: 12
        )

        func renderedHeight(_ poster: PopularPoster) throws -> Int {
            try snapshot(hero(size: feed.heroSize, items: [poster], initialImage: image,
                              coverFlowMode: feed.coverFlowMode, layoutFit: feed.heroFit,
                              maxSummaryLines: feed.maxSummaryLines)).height
        }

        let emptyHeight = try renderedHeight(emptySummary)
        let shortHeight = try renderedHeight(shortTitle)
        let longHeight = try renderedHeight(longTitle)
        #expect(shortHeight > emptyHeight)
        #expect(longHeight > emptyHeight)
        #expect(abs(shortHeight - longHeight) <= 1)
    }

    @Test("无论简介有多少内容，先保留原有播放热区")
    func shortBudgetProtectsPlaybackBeforeSummary() {
        for fit: PopularHeroLayout.Fit in [.fixed, .landscape, .tabletPortrait] {
            let layout = PopularHeroLayout.allocate(height: 140, heading: 92, headingReserve: 92,
                                                    actions: 44, fit: fit) { $0 }
            #expect(layout.actions == 44)
            #expect(layout.details == 0)
            #expect(layout.contentHeight == 140)
        }
    }

    @Test("同列模式只保留最多四行简介，只有不在同列才按高度显示完整简介")
    func sameColumnCapsAtFourLinesWhileColumnsUsesHeight() throws {
        let longSummary = (1...12).map { "第 \($0) 行剧情简介内容用于测试显示行数。" }.joined(separator: "\n")
        var poster = Self.poster
        poster.summary = longSummary
        let imageSize = CGSize(width: 120, height: 180)
        let image = UIGraphicsImageRenderer(size: imageSize).image { context in
            context.cgContext.setFillColor(UIColor.red.cgColor)
            context.fill(CGRect(origin: .zero, size: imageSize))
        }

        let columns = PopularScreen.FeedLayout(size: CGSize(width: 1024, height: 700))
        let stackedHeight = try snapshot(hero(
            size: columns.heroSize, items: [poster], initialImage: image,
            coverFlowMode: .wide, layoutFit: .stacked, maxSummaryLines: 4
        )).height
        let columnsHeight = try snapshot(hero(
            size: columns.heroSize, items: [poster], initialImage: image,
            coverFlowMode: .wide, layoutFit: .landscape, maxSummaryLines: nil
        )).height
        #expect(columnsHeight > stackedHeight + 60)
        #expect(columnsHeight <= Int(columns.heroSize.height))
    }

    @Test("Duo 合起时右侧竖栏区域不露出轮播邻卡")
    func carouselClipsHorizontallyForVerticalToolbar() throws {
        let items = [10, 11, 12].map { id in
            PopularPoster(id: id, name: "番剧 \(id)", summary: "简介", airDate: "2026-10-01", rating: 9.0, totalEpisodes: 12)
        }
        let imageSize = CGSize(width: 120, height: 180)
        let image = UIGraphicsImageRenderer(size: imageSize).image { context in
            context.cgContext.setFillColor(UIColor.green.cgColor)
            context.fill(CGRect(origin: .zero, size: imageSize))
        }
        // 模拟 430pt 窗口右侧有 60pt 竖栏，正文可用区 370pt（Hero 338pt，海报视口 370pt，offsetX = -16）。
        let render = try snapshot(
            PopularHero(
                items: items,
                size: CGSize(width: 338, height: 480),
                posterViewportWidth: 370,
                posterViewportOffsetX: -16,
                coverFlowMode: .narrow,
                layoutFit: .stacked,
                maxSummaryLines: 4,
                initialImage: image,
                selectedID: .constant(items.first?.id)
            )
            .environment(AppRouter())
            .environment(\.colorScheme, .light)
            .padding(.leading, 16)
            .frame(width: 430, alignment: .leading)
            .background(pageBackground)
        )
        for y in stride(from: 10, to: min(render.height, 360), by: 8) {
            for x in stride(from: 370, to: 430, by: 4) {
                #expect(try pixel(render, x: x, y: y).matches(.magenta))
            }
        }
    }

    @Test("iPad 竖屏在四行简介预算内保留封面、操作和全部四行简介",
          arguments: [CGFloat(9) / 16, CGFloat(2) / 3, 0.75, 0.8])
    func tabletPortraitUsesDrawnImageRect(aspect: CGFloat) {
        let metrics = PopularHeroCarousel.ArtworkMetrics(
            viewport: 736, imageSizes: [CGSize(width: 100 * aspect, height: 100), CGSize(width: 90, height: 160)],
            mode: .automatic
        )
        for heading: CGFloat in [52, 78] {
            let layout = PopularHeroLayout.allocate(height: 752, heading: heading, headingReserve: 78,
                                                    detailsReserve: 68, actions: 44, fit: .tabletPortrait,
                                                    artworkMetrics: metrics, selectedArtwork: 0) { budget in
                min(4, (budget / 17).rounded(.down)) * 17
            }
            #expect(layout.contentHeight < 752)
            #expect(layout.actions == 44)
            #expect(layout.details == 68)
        }
    }

    @Test("极扁封面不能同时满足比例时，仍保留简介入口和播放区")
    func tabletBannerKeepsCoreActionsAndSummary() {
        let metrics = PopularHeroCarousel.ArtworkMetrics(
            viewport: 736, imageSizes: [CGSize(width: 640, height: 80)], mode: .automatic
        )
        let layout = PopularHeroLayout.allocate(height: 752, heading: 78, actions: 44,
                                                fit: .tabletPortrait, artworkMetrics: metrics,
                                                selectedArtwork: 0) { $0 >= 17 ? 17 : 0 }
        let drawn = metrics.drawnHeight(at: 0, in: layout.artwork)
        #expect(layout.heading == 78 && layout.actions == 44 && layout.details == 17)
        #expect(layout.contentHeight - layout.artwork > drawn)
    }

    @Test("紧凑档单张与两张推荐的动作区一致，播放胶囊居中")
    func compactActionsStayCenteredWithoutPageDots() throws {
        let size = CGSize(width: 320, height: 300)
        var noSummaryPoster = Self.poster
        noSummaryPoster.summary = ""
        var other = PopularPoster(id: Self.poster.id + 1, name: "另一条推荐")
        other.summary = ""
        let single = try snapshot(hero(size: size, items: [noSummaryPoster], layoutFit: .stacked).background(pageBackground))
        let multiple = try snapshot(hero(size: size, items: [noSummaryPoster, other], layoutFit: .stacked).background(pageBackground))

        // 无简介时末 44pt 覆盖播放胶囊；先验证与顶部页点变化无关且单/多条按钮一致。
        func bottomPixels(_ image: CGImage) throws -> Data {
            let rect = CGRect(x: 0, y: CGFloat(image.height - 44), width: CGFloat(image.width), height: 44)
            let crop = try #require(image.cropping(to: rect))
            return try #require(UIImage(cgImage: crop).pngData())
        }
        #expect(try bottomPixels(single) == bottomPixels(multiple))

        let row = single.height - 22
        let capsule = try (0..<single.width).filter { try !pixel(single, x: $0, y: row).matches(.magenta) }
        let left = try #require(capsule.first)
        let right = single.width - 1 - (try #require(capsule.last))
        #expect(left > 0 && right > 0)
        #expect(abs(left - right) <= 1) // 容许 1px 的栅格化误差。
    }

    @Test("骨架和空 URL 占位都能离线渲染，加载不改变卡片尺寸")
    func placeholders() throws {
        let size = CGSize(width: 358, height: 488)
        let artworkSize = CGSize(width: 90, height: 160)
        let image = UIGraphicsImageRenderer(size: artworkSize).image { context in
            context.cgContext.setFillColor(UIColor.red.cgColor)
            context.fill(CGRect(origin: .zero, size: artworkSize))
        }
        let cases: [(items: [PopularPoster], artwork: UIImage?)] = [([], nil), ([Self.poster], nil), ([Self.poster], image)]
        for (items, artwork) in cases {
            let render = try snapshot(hero(size: size, items: items, initialImage: artwork))
            #expect(render.width == 358)
            #expect(render.height == 488)
            let centerOfArtwork = try pixel(render, x: 179, y: 160)
            #expect(centerOfArtwork.matches(.red) == (artwork != nil))
        }
    }

    @Test("简介阅读使用完整去空白文本，空简介不提供入口")
    func summaryReaderUsesCompleteText() {
        var poster = Self.poster
        let full = "第一段完整简介，包含标点。\n第二段继续，不能只给界面上的截断行。\n第三段仍然可读。"
        poster.summary = " \n\(full)\n\t "
        #expect(PopularHeroSummaryCopy.readableText(for: poster) == full)
        #expect(PopularHeroSummaryCopy.readableText(for: poster)?.contains("第二段") == true)
        poster.summary = " \n\t "
        #expect(PopularHeroSummaryCopy.readableText(for: poster) == nil)
        poster.summary = ""
        #expect(PopularHeroSummaryCopy.readableText(for: poster) == nil)
    }

    @Test("简介只在预览中拆分独立原文标记，读屏和阅读器仍读全文")
    func summaryPreviewSeparatesOriginal() {
        let chinese = "这是中文简介。"
        let original = "これは日本語です。"
        let cases: [(full: String, preview: String?)] = [
            ("\(chinese)\n[简介原文]\n\(original)", chinese),
            ("\(chinese)\r\n\t［ 簡介 原文 ］　\r\n\r\n\(original)", chinese),
            ("\(chinese)\n【 原文 】\n\(original)", chinese),
            ("（简介原文）\n\(original)", original),
            ("English intro\n[简介原文]\n\(original)", original),
            ("ようこそ\n[简介原文]\n\(original)", original),
            (original, original),
            ("正文中的[简介原文]不是分隔符。", "正文中的[简介原文]不是分隔符。"),
            ("\(chinese)\n[简介原文] 见本页。", "\(chinese)\n[简介原文] 见本页。"),
            (" \n\t ", nil)
        ]
        for (full, preview) in cases {
            var poster = Self.poster
            poster.summary = full
            #expect(PopularHeroSummaryCopy.previewText(for: poster) == preview)
            #expect(PopularHeroSummaryCopy.readableText(for: poster) == (preview == nil ? nil : full))
        }
    }

    private typealias C = PopularHeroCarousel
    private static let poster = PopularPoster(
        id: 10, name: "示例番剧的完整标题", summary: "这是一段简介，可在更高的轮播档位显示。",
        airDate: "2026-10-01", rating: 9.5, totalEpisodes: 12
    )

    private func hero(size: CGSize, items: [PopularPoster]? = nil, type: DynamicTypeSize = .large,
                      initialImage: UIImage? = nil,
                      coverFlowMode: PopularHeroCarousel.LayoutMode = .automatic,
                      layoutFit: PopularHeroLayout.Fit = .fixed,
                      maxSummaryLines: Int? = nil) -> some View {
        let items = items ?? [Self.poster]
        return PopularHero(items: items, size: size,
                           coverFlowMode: coverFlowMode,
                           layoutFit: layoutFit,
                           maxSummaryLines: maxSummaryLines,
                           initialImage: initialImage, selectedID: .constant(items.first?.id))
            .environment(AppRouter())
            .environment(\.colorScheme, .light)
            .dynamicTypeSize(type)
    }

    private func snapshot<Content: View>(_ content: Content) throws -> CGImage {
        let renderer = ImageRenderer(content: content)
        renderer.scale = 1
        return try #require(renderer.cgImage)
    }

    private var pageBackground: Color { Color(uiColor: Ink.magenta.uiColor) }

    private enum Ink {
        case red, green, blue, yellow, magenta

        var uiColor: UIColor {
            switch self {
            case .red: .red
            case .green: .green
            case .blue: .blue
            case .yellow: .yellow
            case .magenta: .magenta
            }
        }
    }

    private struct Pixel {
        let red: UInt8
        let green: UInt8
        let blue: UInt8

        func matches(_ ink: Ink) -> Bool {
            switch ink {
            case .red: red > 210 && green < 45 && blue < 45
            case .green: green > 180 && red < 65 && blue < 65
            case .blue: blue > 210 && red < 45 && green < 45
            case .yellow: red > 210 && green > 210 && blue < 45
            case .magenta: red > 210 && green < 45 && blue > 210
            }
        }
    }

    private func rows(in image: CGImage, x: Int, matching ink: Ink) throws -> [Int] {
        try (0..<image.height).filter { try pixel(image, x: x, y: $0).matches(ink) }
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> Pixel {
        let sample = try #require(image.cropping(to: CGRect(x: CGFloat(x), y: CGFloat(y), width: 1, height: 1)))
        var bytes = [UInt8](repeating: 0, count: 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return Pixel(red: bytes[0], green: bytes[1], blue: bytes[2])
    }
}
