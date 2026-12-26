import SwiftUI
import UIKit

struct PopularHero: View {
    let items: [PopularPoster]
    let size: CGSize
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
    @State private var continuousIndex: Double = 0
    @State private var isRecentr = false
    @State private var recentrGeneration = 0
    @State private var isScrolling = false
    @State private var loadedImages: [String: UIImage] = [:]
    @State private var isPageVisible = false
    @State private var isCoverVisible = false
    @State private var isAppActive = UIApplication.shared.applicationState == .active
    @State private var lastPageChangeAt = Date()
    @State private var readerPoster: PopularPoster?
    @State private var cachedPages: [PopularHeroCarousel.Page] = []
    @State private var cachedPosterIDs: [Int] = []
    @State private var cachedFirstRealPage: Int = 0
    @State private var cachedCoverURLs: [String] = []

    private let initialImage: UIImage?
    private let posterViewportWidth: CGFloat
    private let coverFlowMode: PopularHeroCarousel.LayoutMode
    private let layoutFit: PopularHeroLayout.Fit
    private let maxSummaryLines: Int?

    init(items: [PopularPoster], size: CGSize, posterViewportWidth: CGFloat? = nil,
         posterViewportOffsetX: CGFloat = 0,
         coverFlowMode: PopularHeroCarousel.LayoutMode = .automatic,
         layoutFit: PopularHeroLayout.Fit = .fixed,
         maxSummaryLines: Int? = nil,
         initialImage: UIImage? = nil, selectedID: Binding<Int?>) {
        self.items = items
        self.size = size
        self.posterViewportWidth = posterViewportWidth ?? size.width
        self.posterViewportOffsetX = posterViewportOffsetX
        self.coverFlowMode = coverFlowMode
        self.layoutFit = layoutFit
        self.maxSummaryLines = maxSummaryLines
        self.initialImage = initialImage
        _selectedID = selectedID
        let initial = items.first { $0.id == selectedID.wrappedValue } ?? items.first
        let derived = Self.derivedState(for: items)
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
            ZStack {
                if let current { heading(current) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            ZStack {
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
        .frame(width: size.width)
        .onChange(of: items) { _, newItems in
            refreshDerived(for: newItems)
        }
        .onChange(of: items.map(\.id), initial: true) { _, _ in
            restoreSelection()
        }
        .onChange(of: coverFlowMode) { _, _ in restoreSelection() }
        .onChange(of: size) { _, _ in restoreSelection() }
        .onChange(of: posterViewportWidth) { _, _ in restoreSelection() }
        .onChange(of: isScrolling) { _, scrolling in
            guard !scrolling else { return }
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
        let imageSizes = PopularHeroCarousel.resolvedImageSizes(artworks.map(\.image?.size))
        let layout = PopularHeroCarousel.layout(
            in: size.width, imageSizes: imageSizes,
            availableHeight: size.height, mode: coverFlowMode, reduceMotion: reduceMotion
        )
        let side = layout.isWide ? PopularHeroCarousel.wideSideOffset : 0
        let depth = $continuousIndex
        return ScrollView(.horizontal) {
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
        .scrollClipDisabled()
        .contentMargins(.horizontal, layout.horizontalMargin, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne, anchor: .center))
        .scrollPosition(id: $pageIndex, anchor: .center)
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
            continuousIndex = PopularHeroCarousel.continuousIndex(
                visibleMidX: focus.visibleMidX, contentInsetX: focus.contentInsetX,
                cardWidth: focus.cardWidth, step: focus.step
            )
            recentreIfNeeded(focus: focus)
            recenterToMiddleGroup()
        }
        .onScrollPhaseChange { _, phase, _ in
            isScrolling = phase != .idle
        }
        .environment(\.layoutDirection, .leftToRight)
    }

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
        .padding(.bottom, bottomInset)
        .frame(width: slotWidth, height: availableHeight, alignment: bottomInset > 0 ? .bottom : .center)
    }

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
        router.push(.bangumiInfo(bangumiID: poster.id, zoom: false))
    }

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
            heading(poster, lines: 1, metadata: metadata, showsMetadata: false)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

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
        if PopularCopy.usesTraditionalChinese(locale) {
            return Text("第 \(position) 張，共 \(items.count) 張")
        }
        return Text("第 \(position) 张，共 \(items.count) 张")
    }

    // MARK: - 循环分页（参考 main 的 Int 分页状态机）

    private var pages: [PopularHeroCarousel.Page] { cachedPages }

    private var firstRealPage: Int { cachedFirstRealPage }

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
            let page = PopularHeroCarousel.realPage(of: current.id, in: cachedPosterIDs)
            if page != pageIndex || !pages.indices.contains(pageIndex ?? -1) {
                landSilently(on: page)
            }
        } else {
            currentID = items.first?.id
            selectedID = currentID
            pageIndex = items.isEmpty ? nil : firstRealPage
        }
    }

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

    private func recenterToMiddleGroup() {
        guard !isRecentr, !isScrolling, readerPoster == nil, let index = pageIndex else { return }
        let ids = cachedPosterIDs
        guard ids.count > 1, !isInMiddleGroup(index) else { return }
        guard let target = PopularHeroCarousel.centeredPage(for: index, in: ids), target != index else { return }
        landSilently(on: target)
    }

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
            withAnimation(.easeInOut(duration: 0.25)) { pageIndex = adjacent }
        } else {
            let count = items.count
            let target = firstRealPage + ((base - firstRealPage + offset) % count + count) % count
            jump(to: target)
        }
    }

    // MARK: - 自动轮播与图片预取（参考 main）

    private var isHeroActive: Bool {
        isPageVisible && isCoverVisible && isAppActive && !reduceMotion && readerPoster == nil
            && router.selectedDestination == .popular && router.popularPath.isEmpty
    }

    private var canAutoAdvance: Bool {
        isHeroActive && !isScrolling
    }

    private var autoAdvanceKey: String {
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

enum PopularHeroSummaryCopy {
    static func readableText(for poster: PopularPoster) -> String? {
        let text = poster.heroSummary
        return text.isEmpty ? nil : text
    }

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
