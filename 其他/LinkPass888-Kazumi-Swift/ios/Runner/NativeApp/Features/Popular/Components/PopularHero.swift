import SwiftUI
import UIKit

struct PopularHero: View {
    let items: [PopularPoster]
    let size: CGSize
    /// 海报滚动视口相对信息卡左边缘的位移；标题/简介/播放仍按 size 排布。
    let posterViewportOffsetX: CGFloat
    @Binding var selectedID: Int?

    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .title2) private var titleSize: CGFloat = 22
    @ScaledMetric(relativeTo: .footnote) private var metadataSize: CGFloat = 13
    @ScaledMetric(relativeTo: .subheadline) private var summarySize: CGFloat = 14
    @State private var pageIndex: Int?
    @State private var currentID: Int?
    /// Cover Flow 的浮点索引：只用于卡片外层 zIndex，越靠近中心的卡片越在上层。
    @State private var continuousIndex: Double = 0
    /// 是否正在无声归位。静默改 pageIndex 后系统还会发 geometry/phase 事件，
    /// 用一个标记挡住回环，直到落到目标页才放行。
    @State private var isRecentr = false
    /// 每次无声落位自增；后续请求让旧 Task 提前退出，转屏时不会被半途的归位覆盖。
    @State private var recentrGeneration = 0
    /// 是否正在手势/动画滚动；参考 main 的成熟分页逻辑。
    @State private var isScrolling = false
    @State private var loadedImages: [String: UIImage] = [:]
    @State private var isPageVisible = false
    @State private var isCoverVisible = false
    // 保留本页原有的前台检测，避免切后台后继续轮播。
    @State private var isAppActive = UIApplication.shared.applicationState == .active
    @State private var lastPageChangeAt = Date()
    /// 阅读简介时冻结当前条目；关闭后从新的时间点恢复轮播。
    @State private var readerPoster: PopularPoster?
    /// 缓存的轮播分页（含首尾缓冲组，最多 210 页）：只在 items 变化时重建。
    @State private var cachedPages: [PopularHeroCarousel.Page] = []
    /// 缓存的 items 的 id 序列：只在 items 变化时重建，滚动与归位不再反复 map。
    @State private var cachedPosterIDs: [Int] = []
    /// 中间真页组第一页的下标（只由 id 数量决定）。
    @State private var cachedFirstRealPage: Int = 0
    /// 去重并排序后的封面缓存键：只在 items 变化时重建，封面加载/落位不再重算。
    @State private var cachedCoverURLs: [String] = []

    /// 测试注入同步图片用；生产视图不传，仍走 KazumiImageLoader。
    private let initialImage: UIImage?
    /// 海报滚动视口的真实宽度。窄单栏可大于信息卡宽度，左右 inset 不对称时也能贴到可绘制边缘。
    private let posterViewportWidth: CGFloat
    /// 由外层页面给出的 Cover Flow 排版模式；窄分栏不能按卡片自身宽度判横屏。
    private let coverFlowMode: PopularHeroCarousel.LayoutMode
    private let layoutFit: PopularHeroLayout.Fit
    /// 与货架在同一列时限制最多显示行数；不在同列时为 nil，按高度尽量展示完整简介。
    private let maxSummaryLines: Int?

    init(items: [PopularPoster], size: CGSize, posterViewportWidth: CGFloat? = nil,
         posterViewportOffsetX: CGFloat = 0,
         coverFlowMode: PopularHeroCarousel.LayoutMode = .automatic,
         layoutFit: PopularHeroLayout.Fit = .fixed,
         maxSummaryLines: Int? = nil,
         initialImage: UIImage? = nil, selectedID: Binding<Int?>) {
        self.items = items
        self.size = size
        // 窄单栏只有海报滚动能越出正文安全区；标题、简介、播放仍留在 size 内。
        self.posterViewportWidth = posterViewportWidth ?? size.width
        self.posterViewportOffsetX = posterViewportOffsetX
        self.coverFlowMode = coverFlowMode
        self.layoutFit = layoutFit
        self.maxSummaryLines = maxSummaryLines
        self.initialImage = initialImage
        _selectedID = selectedID
        let initial = items.first { $0.id == selectedID.wrappedValue } ?? items.first
        let derived = Self.derivedState(for: items)
        // main 风格：真页从 1 开始（0 是末尾克隆）。
        // 竖屏与横屏分栏在不同分支里，转屏会重建这个视图；`selectedID` 由外层持有，
        // 首帧就落回同一张海报，不会先显示末尾克隆再滚走。
        _currentID = State(initialValue: initial?.id)
        _pageIndex = State(initialValue: PopularHeroCarousel.initialPage(
            selectedID: initial?.id, in: derived.ids
        ))
        _continuousIndex = State(initialValue: 0)
        _cachedPosterIDs = State(initialValue: derived.ids)
        _cachedPages = State(initialValue: derived.pages)
        _cachedFirstRealPage = State(initialValue: derived.firstRealPage)
        _cachedCoverURLs = State(initialValue: derived.coverURLs)
    }

    private static func derivedState(for items: [PopularPoster]) -> (
        ids: [Int], pages: [PopularHeroCarousel.Page], firstRealPage: Int, coverURLs: [String]
    ) {
        let ids = items.map(\.id)
        let urls = Array(
            Set(items.map { KazumiImageLoader.cacheKey(for: $0.imageURL) }.filter { !$0.isEmpty })
        ).sorted()
        return (
            ids: ids,
            pages: PopularHeroCarousel.pages(for: ids),
            firstRealPage: PopularHeroCarousel.firstRealPage(in: ids),
            coverURLs: urls
        )
    }

    private func refreshDerived(for items: [PopularPoster]) {
        let derived = Self.derivedState(for: items)
        if derived.ids != cachedPosterIDs {
            cachedPosterIDs = derived.ids
            cachedPages = derived.pages
            cachedFirstRealPage = derived.firstRealPage
        }
        if derived.coverURLs != cachedCoverURLs {
            cachedCoverURLs = derived.coverURLs
        }
    }

    var body: some View {
        let current = self.current
        let fit: PopularHeroLayout.Fit = current == nil || dynamicTypeSize.isAccessibilitySize ? .fixed : layoutFit
        let images = coverImages
        let metrics = PopularHeroCarousel.ArtworkMetrics(
            viewport: posterViewportWidth, imageSizes: images.map { $0?.size },
            mode: coverFlowMode, reduceMotion: reduceMotion
        )
        let lineHeight = UIFont.systemFont(ofSize: summarySize).lineHeight.rounded(.up)
        let reserve: CGFloat = if let maxSummaryLines {
            CGFloat(maxSummaryLines) * lineHeight + 6
        } else {
            PopularHeroLayout.summaryReserve(height: size.height, lineHeight: lineHeight)
        }

        PopularHeroLayout(size: size, headingReserve: headingReserveHeight,
                          detailsReserve: reserve,
                          fit: fit, artworkMetrics: metrics,
                          selectedArtwork: current.flatMap { poster in items.firstIndex { $0.id == poster.id } },
                          minLineHeight: lineHeight) {
            GeometryReader { artwork in
                cover(height: artwork.size.height, images: images)
                    .position(x: posterViewportWidth / 2 + posterViewportOffsetX, y: artwork.size.height / 2)
            }
            // 不裁海报外层；倒影可以自然延伸到标题后方。
            ZStack {
                if let current { heading(current) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            ZStack {
                // 是否能显示整行由 Layout 的剩余高度决定，不由整卡的高度档位决定。
                if let current,
                   let full = PopularHeroSummaryCopy.readableText(for: current),
                   let preview = PopularHeroSummaryCopy.previewText(for: current) {
                    details(current, full: full, preview: preview)
                }
            }
            ZStack {
                if let current { actions(current) }
            }
        }
        // 高度直接交给 Layout，纵向 ScrollView 的内容可以按自然高度收起。
        .frame(width: size.width)
        .onChange(of: items) { _, newItems in
            refreshDerived(for: newItems)
        }
        .onChange(of: items.map(\.id), initial: true) { _, _ in
            restoreSelection()
        }
        // 转屏/分屏切换时版式变了（吸附单元、间距、海报宽都变），items 没变，
        // 上面的 onChange 不会触发；这里按 currentID 把封面重新落到同一张，
        // 保证封面与标题/简介/播放始终是同一番。
        .onChange(of: coverFlowMode) { _, _ in restoreSelection() }
        .onChange(of: size) { _, _ in restoreSelection() }
        .onChange(of: posterViewportWidth) { _, _ in restoreSelection() }
        .onChange(of: isScrolling) { _, scrolling in
            guard !scrolling else { return }
            // 惯性停下后先按当前页归位到中间组；甩得再快也不会撞到缓冲区边界。
            recenterToMiddleGroup()
        }
        .onChange(of: pageIndex) { _, newValue in
            guard let newValue, pages.indices.contains(newValue) else { return }
            currentID = pages[newValue].posterID
            selectedID = currentID
            lastPageChangeAt = Date()
        }
        .onChange(of: isHeroActive) { _, active in
            if active { lastPageChangeAt = Date() }
        }
        .onAppear {
            refreshDerived(for: items)
            isPageVisible = true
        }
        .onDisappear { isPageVisible = false }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            isAppActive = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            isAppActive = false
        }
        .onChange(of: readerPoster) { old, new in
            // 关掉简介后重新开始自动轮播计时；阅读期间 isHeroActive 为 false，任务已取消。
            if old != nil, new == nil { lastPageChangeAt = Date() }
        }
        .task(id: autoAdvanceKey) {
            await runAutoAdvance()
        }
        .onAppear {
            if pageIndex == nil, !items.isEmpty { pageIndex = firstRealPage }
            prefetchAhead()
        }
    }

    // MARK: - 卡片

    // 用首屏预算定缓存档，不让简介收缩或海报槽测量触发重载。预取也用同一档。
    private var coverPixelSize: Int {
        KazumiImageLoader.pixelSize(for: CGSize(width: posterViewportWidth, height: size.height))
    }

    private var coverImages: [UIImage?] {
        let pixelSize = coverPixelSize
        return items.map { coverImage(for: KazumiImageLoader.cacheKey(for: $0.imageURL), pixelSize: pixelSize) }
    }

    private func cover(height: CGFloat, images: [UIImage?]) -> some View {
        let posterSize = CGSize(width: posterViewportWidth, height: height)
        let pixelSize = coverPixelSize
        let urls = cachedCoverURLs
        let artworks = images.map { PopularHeroArtwork(image: $0, size: posterSize) }
        let bottomInset = tabletArtworkBottomInset(in: height)
        return Color.clear
            .frame(width: posterSize.width, height: posterSize.height)
            .overlay(alignment: bottomInset > 0 ? .bottom : .center) {
                if items.isEmpty {
                    PopularHeroArtwork(image: nil, size: posterSize, isLoading: true)
                        .accessibilityHidden(true)
                } else if items.count == 1, let poster = items.first, let artwork = artworks.first {
                    coverButton(poster, artwork: artwork, position: 0)
                        .padding(.bottom, bottomInset)
                } else if posterSize.width > 0, posterSize.height > 0 {
                    carousel(size: posterSize, artworks: artworks)
                }
            }
            .background {
                if initialImage == nil {
                    Color.clear
                        .task(id: "\(pixelSize)|\(currentID ?? -1)|\(urls.count)") {
                            await loadCoversPrioritized(pixelSize: pixelSize)
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onChange(of: urls) { _, urls in
                let active = Set(urls)
                loadedImages = loadedImages.filter { active.contains($0.key) }
            }
            .onScrollVisibilityChange(threshold: 0.01) { isCoverVisible = $0 }
    }

    private func tabletArtworkBottomInset(in slot: CGFloat) -> CGFloat {
        guard layoutFit == .tabletPortrait, !dynamicTypeSize.isAccessibilitySize else { return 0 }
        return PopularHeroLayout.tabletArtworkBottomInset(in: slot)
    }

    private func carousel(size: CGSize, artworks: [PopularHeroArtwork]) -> some View {
        let pages = self.pages
        // 封面没全部解码完时整组按占位比例，卡片尺寸只定形一次，不随逐张加载反复跳。
        let imageSizes = PopularHeroCarousel.resolvedImageSizes(artworks.map(\.image?.size))
        // Cover Flow 的归一化距离就是一个步长，不需要额外把 contentOffset 换算成索引。
        let layout = PopularHeroCarousel.layout(
            in: size.width, imageSizes: imageSizes,
            availableHeight: size.height, mode: coverFlowMode, reduceMotion: reduceMotion
        )
        // 宽档只轻微收拢，窄档保持原有贴边观感。
        let side = layout.isWide ? PopularHeroCarousel.wideSideOffset : 0
        let depth = $continuousIndex
        return ScrollView(.horizontal) {
            // 每页一个固定宽度的槽（= 一个步长），海报在槽内居中。
            // scrollTargetLayout 对槽对齐，吸附中心与海报宽高比、负间距都无关，每页都精确居中。
            LazyHStack(spacing: 0) {
                ForEach(pages) { page in
                    carouselCard(page, artworks: artworks, imageSizes: imageSizes,
                                 cardWidth: layout.cardWidth, step: layout.step,
                                 availableHeight: size.height, sideOffset: side,
                                 slotWidth: layout.slotWidth)
                        .modifier(CarouselDepth(index: depth, page: page.pageIndex))
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollDisabled(readerPoster != nil)
        // 倒影画在卡片下方，要进裁剪范围；左右严格按视口裁切，避免 Duo 合起时轮播渗到右侧竖栏下或横屏分栏压到货架。
        .scrollClipDisabled()
        .contentMargins(.horizontal, layout.horizontalMargin, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne, anchor: .center))
        .scrollPosition(id: $pageIndex, anchor: .center)
        // 交互范围是实际视口；横向按视口裁剪，纵向放行倒影溢出。
        .frame(width: size.width, height: size.height)
        .clipShape(HorizontalClipShape(verticalBleed: max(240, size.height)))
        .contentShape(.interaction, Rectangle())
        .onScrollGeometryChange(for: ScrollFocus.self) { geometry in
            ScrollFocus(
                visibleMidX: geometry.visibleRect.midX,
                contentInsetX: geometry.contentInsets.leading,
                cardWidth: layout.cardWidth,
                step: layout.step
            )
        } action: { _, focus in
            // 可见区中心正对第几页，只驱动卡片层级；标题仍只跟 pageIndex 走。
            continuousIndex = PopularHeroCarousel.continuousIndex(
                visibleMidX: focus.visibleMidX, contentInsetX: focus.contentInsetX,
                cardWidth: focus.cardWidth, step: focus.step
            )
            // 转屏/安全区变化后 ScrollView 留下的旧像素偏移在这里无声纠正。
            recentreIfNeeded(focus: focus)
            // 缓冲区归位只在真正 idle 时做，手势/惯性期间不动，保留原生滚动。
            recenterToMiddleGroup()
        }
        .onScrollPhaseChange { _, phase, _ in
            // main 风格只维护 isScrolling；Cover Flow 距离只用于视觉，不参与落点确认。
            isScrolling = phase != .idle
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    /// 滚动帧只刷新可见页的层级，不让简介和整组封面参与测量。
    private struct CarouselDepth: ViewModifier {
        @Binding var index: Double
        let page: Int

        func body(content: Content) -> some View {
            content.zIndex(PopularHeroCarousel.zIndex(index: page, continuousIndex: index))
        }
    }

    private struct ScrollFocus: Equatable {
        let visibleMidX: CGFloat
        let contentInsetX: CGFloat
        let cardWidth: CGFloat
        let step: CGFloat
    }


    private func carouselCard(_ page: PopularHeroCarousel.Page, artworks: [PopularHeroArtwork],
                              imageSizes: [CGSize?], cardWidth: CGFloat, step: CGFloat,
                              availableHeight: CGFloat, sideOffset: CGFloat,
                              slotWidth: CGFloat) -> some View {
        let index = page.posterIndex
        let bottomInset = tabletArtworkBottomInset(in: availableHeight)
        let artworkHeight = PopularHeroCarousel.artworkHeight(
            imageSize: imageSizes[index], width: cardWidth, availableHeight: availableHeight
        )
        return PopularHeroArtworkCard(
            artwork: artworks[index], width: cardWidth, height: artworkHeight,
            step: step, sideOffset: sideOffset, reduceMotion: reduceMotion
        )
        .id(page.id)
        .contentShape(.interaction, PopularHeroArtwork.outline)
        .onTapGesture {
            focusAndOpen(page.pageIndex, poster: items[index])
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(items[index].displayName)
        .accessibilityValue(pageDescription(position: index + 1))
        .accessibilityHint("打开详情")
        .accessibilityAction {
            guard readerPoster == nil else { return }
            openDetail(items[index])
        }
        .accessibilityHidden(pageIndex != page.pageIndex)
        .accessibilityAdjustableAction { direction in
            guard readerPoster == nil else { return }
            switch direction {
            case .increment: move(by: 1)
            case .decrement: move(by: -1)
            @unknown default: break
            }
        }
        // 不同宽高比共用同一个纵向中心；热区仍然只有海报本身。
        .padding(.bottom, bottomInset)
        .frame(width: slotWidth, height: availableHeight, alignment: bottomInset > 0 ? .bottom : .center)
    }

    /// 点封面时若非当前居中页，先以 `.snappy` 把目标页交给 `scrollPosition`，再按原有入口打开详情。
    private func focusAndOpen(_ page: Int, poster: PopularPoster) {
        guard readerPoster == nil else { return }
        if pageIndex != page {
            if reduceMotion {
                pageIndex = page
            } else {
                withAnimation(.snappy(duration: 0.35)) { pageIndex = page }
            }
        }
        openDetail(poster)
    }

    private func coverButton(_ poster: PopularPoster, artwork: PopularHeroArtwork, position: Int) -> some View {
        Button {
            openDetail(poster)
        } label: {
            artwork.fittedArtwork()
                .accessibilityHidden(true)
                .contentShape(.interaction, PopularHeroArtwork.outline)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(poster.displayName)
        .accessibilityValue(pageDescription(position: position + 1))
        .accessibilityHint("打开详情")
    }

    private func coverImage(for key: String, pixelSize: Int) -> UIImage? {
        if let initialImage { return initialImage }
        guard !key.isEmpty else { return nil }
        let loader = KazumiImageLoader.shared
        return loader.cachedImage(for: key, pixelSize: pixelSize) ?? loadedImages[key]
            ?? loader.cachedImage(for: key, pixelSize: 120)
    }

    private var prioritizedCoverGroups: (priority: [String], rest: [String]) {
        guard !items.isEmpty else { return ([], []) }
        let base = pageIndex ?? firstRealPage
        var priorityOffsets = [0]
        if items.count > 1 {
            priorityOffsets.append(contentsOf: [-1, 1])
        }
        var seen = Set<String>()
        var priority: [String] = []
        for offset in priorityOffsets {
            let pageIdx = base + offset
            let rawURL: String? = if pages.indices.contains(pageIdx) {
                items[pages[pageIdx].posterIndex].imageURL
            } else if items.indices.contains(offset) {
                items[offset].imageURL
            } else {
                nil
            }
            if let rawURL {
                let key = KazumiImageLoader.cacheKey(for: rawURL)
                if !key.isEmpty, seen.insert(key).inserted {
                    priority.append(key)
                }
            }
        }
        var rest: [String] = []
        for item in items {
            let key = KazumiImageLoader.cacheKey(for: item.imageURL)
            if !key.isEmpty, seen.insert(key).inserted {
                rest.append(key)
            }
        }
        return (priority, rest)
    }

    private func loadCoversPrioritized(pixelSize: Int) async {
        let groups = prioritizedCoverGroups
        guard !groups.priority.isEmpty || !groups.rest.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            for url in groups.priority {
                group.addTask {
                    await self.loadCover(url, pixelSize: pixelSize)
                }
            }
        }
        for url in groups.rest {
            if Task.isCancelled { return }
            await loadCover(url, pixelSize: pixelSize)
        }
    }

    private func loadCover(_ url: String, pixelSize: Int) async {
        guard !Task.isCancelled else { return }
        let loader = KazumiImageLoader.shared
        if let cached = loader.cachedImage(for: url, pixelSize: pixelSize) {
            loadedImages[url] = cached
            return
        }
        if loadedImages[url] == nil { loadedImages[url] = loader.cachedImage(for: url, pixelSize: 120) }
        _ = await loader.load(url, pixelSize: pixelSize)
        guard !Task.isCancelled, let cached = loader.cachedImage(for: url, pixelSize: pixelSize) else { return }
        loadedImages[url] = cached
    }

    private func openDetail(_ poster: PopularPoster) {
        // 大封面沿用普通推入；货架的小海报继续使用各自的缩放 ID。
        router.push(.bangumiInfo(bangumiID: poster.id, zoom: false))
    }

    /// 矮横屏（如 iPhone 横屏分栏）总高紧张，统一单行标题，既避免长标题吃光简介预算，也防止按钮随标题行数上下跳动。
    private var prefersSingleLineTitle: Bool {
        dynamicTypeSize.isAccessibilitySize || (layoutFit == .landscape && size.height < 320)
    }

    private func heading(_ poster: PopularPoster) -> some View {
        let metadata = PopularHeroMetadata(poster: poster, locale: locale)
        return ViewThatFits(in: .vertical) {
            if !prefersSingleLineTitle {
                heading(poster, lines: 2, metadata: metadata)
            }
            heading(poster, lines: 1, metadata: metadata)
            // 矮窗或极大字号放不下一整行元数据时，优先保住标题按钮。
            heading(poster, lines: 1, metadata: metadata, showsMetadata: false)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    /// 布局用稳定的标题高度作为标题槽预算，向上取整对齐 SwiftUI 实际行高，
    /// 避免预留高度比真实两行略矮导致 ViewThatFits 退回单行却仍占两行高度。
    private var headingReserveHeight: CGFloat {
        let titleLine = UIFont.systemFont(ofSize: titleSize, weight: .semibold).lineHeight.rounded(.up)
        let metadataLine = UIFont.systemFont(ofSize: metadataSize).lineHeight.rounded(.up)
        let titleLines = prefersSingleLineTitle ? 1 : 2
        return 6 + titleLine * CGFloat(titleLines) + 4 + metadataLine
    }

    private func heading(_ poster: PopularPoster, lines: Int, metadata: PopularHeroMetadata,
                         showsMetadata: Bool = true) -> some View {
        VStack(spacing: 4) {
            Button {
                openDetail(poster)
            } label: {
                Text(poster.displayName)
                    .font(.system(size: titleSize, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(lines)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(poster.displayName)
            .accessibilityHint("打开详情")
            .accessibilityValue(Text(verbatim: metadata.spoken), isEnabled: !showsMetadata)

            if showsMetadata {
                Text(verbatim: metadata.visible)
                    .font(.system(size: metadataSize))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityLabel(Text(verbatim: metadata.spoken))
            }
        }
    }

    private func details(_ poster: PopularPoster, full: String, preview: String) -> some View {
        Button {
            beginReading(poster)
        } label: {
            PopularHeroSummaryLayout {
                Text(verbatim: preview)
                    .font(.system(size: summarySize))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : maxSummaryLines)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Color.secondary.mix(with: .primary, by: 0.18))
            }
            .clipped() // 只裁简介文字，不影响按钮的弹窗或海报倒影。
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: full))
        .accessibilityHint("阅读简介")
        .popover(
            isPresented: summaryReaderPresented,
            attachmentAnchor: .rect(.bounds),
            arrowEdge: nil
        ) {
            if let readerPoster {
                PopularHeroSummaryReader(poster: readerPoster, width: min(300, max(1, size.width - 32)))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    private func beginReading(_ poster: PopularPoster) {
        guard PopularHeroSummaryCopy.readableText(for: poster) != nil else { return }
        lastPageChangeAt = Date()
        readerPoster = poster
    }

    private var summaryReaderPresented: Binding<Bool> {
        Binding(
            get: { readerPoster != nil },
            set: { if !$0 { readerPoster = nil } }
        )
    }

    private func actions(_ current: PopularPoster) -> some View {
        PopularHeroPlayButton(poster: current)
            .padding(.horizontal, 16)
            .padding(.top, 8)
    }

    private func pageDescription(position: Int) -> Text {
        // 新增的读屏文案在本页内提供简繁两种，沿用应用已选的语言。
        if PopularCopy.usesTraditionalChinese(locale) {
            return Text("第 \(position) 張，共 \(items.count) 張")
        }
        return Text("第 \(position) 张，共 \(items.count) 张")
    }

    // MARK: - 循环分页（参考 main 的 Int 分页状态机）

    private var pages: [PopularHeroCarousel.Page] { cachedPages }

    private var firstRealPage: Int { cachedFirstRealPage }

    /// 判断一页是否属于中间真页组；缓冲区的页会在 idle 时无声归位。
    private func isInMiddleGroup(_ index: Int) -> Bool {
        let ids = cachedPosterIDs
        guard ids.count > 1 else { return ids.isEmpty ? false : index == 0 }
        let first = PopularHeroCarousel.firstRealPage(in: ids)
        return index >= first && index < first + ids.count
    }

    private var current: PopularPoster? {
        items.first { $0.id == (currentID ?? items.first?.id) }
    }

    private func restoreSelection() {
        if let current {
            currentID = current.id
            selectedID = current.id
            // 封面与标题/简介/播放始终是同一张：版式或数据变化后按 currentID 反查页下标。
            let page = PopularHeroCarousel.realPage(of: current.id, in: cachedPosterIDs)
            if page != pageIndex || !pages.indices.contains(pageIndex ?? -1) {
                landSilently(on: page)
            }
        } else {
            // 数据刷新后旧 currentID 已失效：回第一张真页，和 main 的 onChange(items.first?.id) 对齐。
            currentID = items.first?.id
            selectedID = currentID
            pageIndex = items.isEmpty ? nil : firstRealPage
        }
    }

    /// 无声落到指定页。`scrollPosition(id:)` 对相同的 id 不会重新滚动，
    /// 所以已在该页的 id 上时先清空、下一轮再落回；期间偏移不变，不会看到跳动。
    /// 调用者不再需要自己记标记：归位期间 geometry 回调再次进来会被 `isRecentr` 挡住。
    private func landSilently(on page: Int?) {
        let ids = cachedPosterIDs
        let target = page.flatMap { PopularHeroCarousel.centeredPage(for: $0, in: ids) }
        isRecentr = true
        recentrGeneration += 1
        let generation = recentrGeneration
        withTransaction(silentScrollTransaction) { pageIndex = nil }
        Task { @MainActor in
            guard generation == recentrGeneration, !Task.isCancelled else { return }
            defer { isRecentr = false }
            guard !isScrolling else { return }
            withTransaction(silentScrollTransaction) { pageIndex = target }
        }
    }

    /// 只在真正 idle、目前停在缓冲区时触发；目标是中间组里同一张海报的页。
    /// 静默改 pageIndex 会再发 geometry/phase 事件，此时 `isRecentr` 为真或已落中间组，
    /// 两个条件都不会满足，因此不会反复归位。
    private func recenterToMiddleGroup() {
        guard !isRecentr, !isScrolling, readerPoster == nil, let index = pageIndex else { return }
        let ids = cachedPosterIDs
        guard ids.count > 1, !isInMiddleGroup(index) else { return }
        guard let target = PopularHeroCarousel.centeredPage(for: index, in: ids), target != index else { return }
        landSilently(on: target)
    }

    /// ScrollView 保留旧像素偏移时无声纠正；已经在中间组，只修偏移不换海报。
    private func recentreIfNeeded(focus: ScrollFocus) {
        guard !isRecentr, let page = pageIndex, !isScrolling, readerPoster == nil else { return }
        guard items.count > 1, isInMiddleGroup(page) else { return }
        let error = PopularHeroCarousel.centeringErrorX(
            pageIndex: page, visibleMidX: focus.visibleMidX, contentInsetX: focus.contentInsetX,
            cardWidth: focus.cardWidth, step: focus.step
        )
        guard abs(error) > PopularHeroCarousel.recentreTolerance else { return }
        landSilently(on: page)
    }

    private var silentScrollTransaction: Transaction {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        if #available(iOS 18.0, *) {
            transaction.scrollPositionUpdatePreservesVelocity = true
        }
        return transaction
    }

    private func advanceCover() {
        guard items.count > 1 else { return }
        let from = pageIndex ?? firstRealPage
        // 大缓冲下 +1 永远落在 pages 内；不会撞墙，也不往回翻。
        let next = from + 1
        guard pages.indices.contains(next) else { return }
        withAnimation(.easeInOut(duration: 0.35)) { pageIndex = next }
    }

    private func jump(to page: Int) {
        guard pages.indices.contains(page) else { return }
        withTransaction(silentScrollTransaction) {
            pageIndex = page
            continuousIndex = Double(page)
        }
    }

    private func move(by offset: Int) {
        guard items.count > 1, readerPoster == nil else { return }
        let base = pageIndex ?? firstRealPage
        let adjacent = base + offset
        if !reduceMotion, pages.indices.contains(adjacent) {
            // 读屏跨首尾也去相邻页，不反向扫过所有真页。
            withAnimation(.easeInOut(duration: 0.25)) { pageIndex = adjacent }
        } else {
            // Reduce Motion 下直接落到中间组的同海报页，不做动画。
            let count = items.count
            let target = firstRealPage + ((base - firstRealPage + offset) % count + count) % count
            jump(to: target)
        }
    }

    // MARK: - 自动轮播与图片预取（参考 main）

    /// 页面前台可见、封面在屏内、App 活跃、未开简介、未开详情且未开减弱动态效果时才轮播。
    private var isHeroActive: Bool {
        isPageVisible && isCoverVisible && isAppActive && !reduceMotion && readerPoster == nil
            && router.selectedDestination == .popular && router.popularPath.isEmpty
    }

    private var canAutoAdvance: Bool {
        isHeroActive && !isScrolling
    }

    private var autoAdvanceKey: String {
        // isHeroActive 是 dev 对 main 的 isOnScreen/isAppActive 等暂停条件的合并：
        // 简介阅读、路由、Reduce Motion 变化时也要重启任务，关闭弹窗后才能续播。
        "\(pageIndex ?? -1)|\(isHeroActive)|\(isScrolling)"
    }

    private var nextPoster: PopularPoster? {
        let from = pageIndex ?? firstRealPage
        let next = from + 1
        guard pages.indices.contains(next) else { return nil }
        return items[pages[next].posterIndex]
    }

    private var isNextCoverReady: Bool {
        guard let next = nextPoster else { return false }
        return KazumiImageLoader.shared.cachedImage(
            for: next.imageURL, pixelSize: coverPixelSize
        ) != nil
    }

    private func prefetchNextCover() {
        guard let next = nextPoster else { return }
        KazumiImageLoader.shared.prefetch(
            [next.imageURL],
            pixelSize: coverPixelSize
        )
    }

    private func prefetchAhead() {
        guard items.count > 1 else { return }
        let from = pageIndex ?? firstRealPage
        var urls: [String] = []
        for step in 1...2 {
            let index = from + step
            guard pages.indices.contains(index) else { continue }
            urls.append(items[pages[index].posterIndex].imageURL)
        }
        guard !urls.isEmpty else { return }
        KazumiImageLoader.shared.prefetch(
            urls,
            pixelSize: coverPixelSize
        )
    }

    private func runAutoAdvance() async {
        var prefetchRetries = 0
        while canAutoAdvance, !Task.isCancelled {
            let remaining = prefetchRetries == 0
                ? max(0.3, 5 - Date().timeIntervalSince(lastPageChangeAt))
                : 5
            try? await Task.sleep(for: .seconds(remaining))
            if Task.isCancelled || !canAutoAdvance { return }
            if isNextCoverReady || prefetchRetries >= 1 {
                advanceCover()
                return
            }
            prefetchNextCover()
            prefetchRetries += 1
        }
    }

}

/// 简介阅读器：iPhone 紧凑宽度也保持 anchored popover，不降级成底部 sheet。
/// 内容来自焦点区已经补全的详情简介，长文在 popover 内滚动，不展示截断副本。
private struct PopularHeroSummaryReader: View {
    let poster: PopularPoster
    let width: CGFloat
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .callout) private var textSize: CGFloat = 16

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(poster.displayName)
                        .font(.headline)
                        .lineLimit(2)
                    Text("简介")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }

            ScrollView {
                Text(PopularHeroSummaryCopy.readableText(for: poster) ?? "")
                    .font(.system(size: textSize))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .scrollIndicators(.visible)
            .frame(maxHeight: 340)
        }
        .padding(18)
        .frame(width: width)
        .presentationCompactAdaptation(.popover)
    }
}

/// 同一原始宽高比适用于缓存图、网络图和离线渲染测试。
struct PopularHeroArtwork: View {
    let image: UIImage?
    let size: CGSize
    var isLoading = false

    static let outline = RoundedRectangle(cornerRadius: 12, style: .continuous)

    var fittedSize: CGSize { PopularHeroCarousel.fittedSize(imageSize: image?.size, in: size) }

    var body: some View {
        fittedArtwork().frame(width: size.width, height: size.height)
    }

    func fittedArtwork(cardWidth: CGFloat? = nil) -> some View {
        let fit = PopularHeroCarousel.fittedSize(
            imageSize: image?.size,
            in: CGSize(width: cardWidth ?? size.width, height: size.height)
        )
        return renderedArtwork(width: fit.width, height: fit.height)
    }

    /// 轮播用的固定显示框：同一屏里所有图共用宽高，图片按自身比例缩放后正好铺满，
    /// 缺图时占位也只占这张海报的框，不会画出一整张灰色卡片。
    ///
    /// 比例一致时 `scaledToFill` 与等比适配没有区别；封面没全部就绪时框按占位比例算，
    /// 少数比例不同的图（或永久加载失败的图）只会被轻微裁边，而不是被拉伸变形。
    func renderedArtwork(width: CGFloat, height: CGFloat) -> some View {
        Group {
            if let image, image.size.width > 0, image.size.height > 0 {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                PopularCoverPlaceholder(isLoading: isLoading)
            }
        }
        .frame(width: width, height: height)
        .clipShape(Self.outline)
    }
}

extension PopularPoster {
    var heroSummary: String { summary.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// 简介入口与阅读器共用的文本判定：只有真正有内容的完整简介才可读。
/// 趋势行原本没有简介，`PopularController.enrichHero` 已用详情接口补全；
/// 这里不再自行截断，也不在空文本时弹阅读器。
enum PopularHeroSummaryCopy {
    static func readableText(for poster: PopularPoster) -> String? {
        let text = poster.heroSummary
        return text.isEmpty ? nil : text
    }

    /// 首页预览用的文本：有中文时只显示中文，不再把「原文」分隔标记和其后的日文一起排出来。
    ///
    /// 上游有时会把译文和原文拼在同一段里，用一个独立的「原文」标记隔开。标记的写法
    /// 不止一种（全角/半角括号、方括号、有没有空格），所以这里按结构识别：标记必须是
    /// 一行里唯一的非空白内容，前后允许空白和换行。正文中间的同形短语（前后还连着别的字）
    /// 不是分隔标记，原样保留。
    ///
    /// 只影响这个预览：存储、详情补全、弹窗里的完整原文和读屏都仍用 `readableText`。
    static func previewText(for poster: PopularPoster) -> String? {
        guard let full = readableText(for: poster) else { return nil }
        guard let split = originalTextSeparatorRange(in: full) else { return full }
        let translated = full[..<split.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let original = full[split.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        if looksChinese(translated) { return translated }
        if !original.isEmpty { return original }
        return translated.isEmpty ? nil : translated
    }

    private static func originalTextSeparatorRange(in text: String) -> Range<String.Index>? {
        text.split(whereSeparator: \.isNewline).first { line in
            let marker = line.trimmingCharacters(in: .whitespaces)
            guard let open = marker.first, let close = marker.last, bracketPairs[open] == close else { return false }
            let body = marker.dropFirst().dropLast().filter { !$0.isWhitespace }
            return body == "原文" || body == "简介原文" || body == "簡介原文"
        }.map { $0.startIndex..<$0.endIndex }
    }

    // 分隔符前通常是中文。少量假名可能是中文段落中引用的人名，
    // 不过只有假名、或假名比例较高的段落不当作中文译文。
    private static func looksChinese(_ text: String) -> Bool {
        var han = 0
        var kana = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: han += 1
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D: kana += 1
            default: break
            }
        }
        return han > 0 && han >= 3 * kana
    }

    private static let bracketPairs: [Character: Character] = [
        "(": ")", "（": "）", "[": "]", "［": "］", "【": "】", "「": "」", "〖": "〗"
    ]
}

/// 仅焦点区用评分优先的顺序；货架和榜单继续使用 PopularPoster.metaLine。
struct PopularHeroMetadata {
    let visible: String
    let spoken: String

    init(poster: PopularPoster, locale: Locale) {
        let visibleScore: String
        let spokenScore: String
        if poster.rating > 0, poster.rating.isFinite {
            let score = poster.rating.formatted(.number.precision(.fractionLength(1)).locale(locale))
            visibleScore = "★ \(score)"
            spokenScore = String(localized: LocalizedStringResource("评分 \(score)", locale: locale))
        } else {
            let missingScore = String(localized: LocalizedStringResource("暂无评分", locale: locale))
            visibleScore = missingScore
            spokenScore = missingScore
        }
        var details: [String] = []
        let year = poster.airDate.prefix(4)
        if year.count == 4, year.allSatisfy(\.isNumber) { details.append(String(year)) }
        if poster.totalEpisodes > 0 {
            let count = String(poster.totalEpisodes)
            details.append(String(localized: LocalizedStringResource("\(count) 集", locale: locale)))
        }
        visible = ([visibleScore] + details).joined(separator: " · ")
        spoken = ([spokenScore] + details).joined(separator: "，")
    }
}

private struct PopularCoverPlaceholder: View {
    let isLoading: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if isLoading {
                PopularColors.skeleton(for: colorScheme)
            } else {
                Rectangle().fill(.quinary)
            }
            Image(systemName: "movieclapper")
                .font(.title3)
                .foregroundStyle(.tertiary)
        }
    }
}

/// 严格按横向视口裁剪轮播，纵向保留足够的溢出空间给底部镜像倒影。
private struct HorizontalClipShape: Shape {
    let verticalBleed: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(
            x: rect.minX,
            y: rect.minY - verticalBleed,
            width: rect.width,
            height: rect.height + 2 * verticalBleed
        ))
    }
}
