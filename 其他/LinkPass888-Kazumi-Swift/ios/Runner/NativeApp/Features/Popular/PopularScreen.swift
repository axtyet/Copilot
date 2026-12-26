import SwiftUI
import UIKit

struct PopularScreen: View {
    var zoomNamespace: Namespace.ID?

    @State private var controller = PopularController()
    @State private var selectedHeroID: Int?
    @State private var visibleFeedTarget: FeedTarget?
    @State private var windowMetrics = PopularWindowProbe.Metrics()
    @State private var usesVerticalToolbar = false
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(AppRouter.self) private var router
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.locale) private var locale

    private static let tags: [(query: String, traditional: String)] = [
        ("日常", "日常"), ("原创", "原創"), ("校园", "校園"), ("搞笑", "搞笑"),
        ("奇幻", "奇幻"), ("百合", "百合"), ("恋爱", "戀愛"), ("悬疑", "懸疑"),
        ("热血", "熱血"), ("后宫", "後宮"), ("机战", "機戰"), ("轻改", "輕改"),
        ("偶像", "偶像"), ("治愈", "治癒"), ("异世界", "異世界"),
    ]

    var body: some View {
        GeometryReader { proxy in
            let showsTextTabs = proxy.size.width < FeedLayout.wideThreshold && windowMetrics.usesPadTabs
                && horizontalSizeClass == .regular && !usesVerticalToolbar

            GeometryReader { feedViewport in
                let insets = feedViewport.safeAreaInsets
                let rawSize = feedViewport.size
                let viewport = FeedLayout.horizontalViewport(
                    width: rawSize.width,
                    leftInset: layoutDirection == .leftToRight ? insets.leading : insets.trailing,
                    rightInset: layoutDirection == .leftToRight ? insets.trailing : insets.leading,
                    localSafeX: windowMetrics.safeX(for: rawSize.width),
                    respectsHorizontalSafeArea: usesVerticalToolbar || proxy.size.width > proxy.size.height
                )
                let viewportSize = CGSize(width: viewport.contentWidth, height: rawSize.height)
                let rightInset = layoutDirection == .leftToRight ? insets.trailing : insets.leading
                let shelfTrailingBleed = usesVerticalToolbar
                    ? max(0, rawSize.width - (viewport.contentOffsetX + viewport.contentWidth), rightInset)
                    : 0
                feed(FeedLayout(size: viewportSize, posterViewportWidth: viewport.posterWidth,
                                posterViewportOffsetX: viewport.posterOffsetX,
                                usesVerticalToolbar: usesVerticalToolbar,
                                shelfTrailingBleed: shelfTrailingBleed))
                    .frame(width: viewportSize.width, height: viewportSize.height)
                    .modifier(ShelfBleedClip(trailingBleed: shelfTrailingBleed))
                    .position(x: viewport.contentOffsetX + viewportSize.width / 2, y: viewportSize.height / 2)
                    .frame(width: rawSize.width, height: rawSize.height)
                    .background {
                        PopularWindowProbe(
                            isActive: router.selectedDestination == .popular && router.popularPath.isEmpty,
                            layoutSize: rawSize,
                            safeAreaInsets: insets
                        ) { windowMetrics = $0 }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if showsTextTabs { narrowTabs }
            }
            .toolbar(showsTextTabs ? .hidden : .automatic, for: .tabBar)
        }
        .ignoresSafeArea(.keyboard)
        .background(PopularColors.background(for: colorScheme).ignoresSafeArea())
        .modifier(PopularToolbarEdgeObserver { usesVerticalToolbar = $0 })
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            #if !targetEnvironment(macCatalyst)
            if #available(iOS 27.1, *) {
                tagToolbarItem.axisBehavior(.horizontalOnly)
            } else {
                tagToolbarItem
            }
            #else
            tagToolbarItem
            #endif
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    router.push(.search(keyword: ""))
                } label: {
                    Label("搜索", systemImage: "magnifyingglass")
                        .labelStyle(.iconOnly)
                }
                .accessibilityLabel("搜索")
                .tint(.primary)
                Button {
                    router.push(.history)
                } label: {
                    Label("观看历史", systemImage: "clock")
                        .labelStyle(.iconOnly)
                }
                .accessibilityLabel("观看历史")
                .tint(.primary)
            }
        }
        .onAppear {
            controller.paintFromCache()
            Task { await controller.load() }
        }
    }

    private var tagToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                tagMenuItems
            } label: {
                HStack(spacing: 4) {
                    Text("推荐")
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                        .layoutPriority(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.primary)
            }
            .menuOrder(.fixed)
            .menuIndicator(.hidden)
            .tint(.primary)
            .accessibilityLabel("推荐")
            .accessibilityHint("选标签")
        }
    }

    @ViewBuilder private var tagMenuItems: some View {
        let isTraditional = PopularCopy.usesTraditionalChinese(locale)
        ForEach(Self.tags.indices, id: \.self) { index in
            let tag = Self.tags[index]
            Button(isTraditional ? tag.traditional : tag.query) {
                router.push(.popularList(.tag(tag.query)))
            }
        }
    }

    @ViewBuilder
    private func feed(_ layout: FeedLayout) -> some View {
        if controller.rows.isEmpty && controller.heroItems.isEmpty && !controller.isLoading {
            ScrollView {
                Group {
                    if controller.isFailed {
                        failureView
                    } else {
                        ContentUnavailableView("暂无推荐", systemImage: "movieclapper")
                    }
                }
                .containerRelativeFrame([.horizontal, .vertical])
            }
            .scrollIndicators(.hidden)
            .refreshable {
                await controller.refresh()
            }
        } else if layout.mode == .columns {
            HStack(alignment: .top, spacing: Self.columnSpacing) {
                heroScroll {
                    hero(layout)
                        .padding(.top, layout.columnsHeroTopInset)
                }
                .frame(width: layout.cardWidth)

                ScrollView {
                    LazyVStack(spacing: 0) { shelves(layout, firstSpacing: 0) }
                        .scrollTargetLayout()
                        .padding(.top, 12)
                        .padding(.bottom, 16)
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled(layout.shelfTrailingBleed > 0)
                .scrollPosition(id: $visibleFeedTarget)
                .refreshable {
                    await controller.refresh()
                }
                .frame(width: layout.shelfWidth)
            }
            .padding(.horizontal, Self.sidePadding)
        } else {
            heroScroll {
                LazyVStack(spacing: 0) {
                    if showsHero { hero(layout).id(FeedTarget.hero) }
                    shelves(layout, firstSpacing: showsHero ? 14 : 0)
                }
                .scrollTargetLayout()
                .padding(.top, 12)
                .padding(.bottom, 16)
            }
            .scrollClipDisabled(layout.shelfTrailingBleed > 0)
            .scrollPosition(id: $visibleFeedTarget)
        }
    }

    private func heroScroll<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView { content() }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.always, axes: .vertical)
            .refreshable {
                await controller.refresh()
            }
    }

    private var showsHero: Bool { !controller.heroItems.isEmpty || isShowingSkeleton }

    @ViewBuilder
    private func hero(_ layout: FeedLayout) -> some View {
        if showsHero {
            PopularHero(
                items: controller.heroItems,
                size: layout.heroSize,
                posterViewportWidth: layout.mode == .narrow ? layout.posterViewportWidth : nil,
                posterViewportOffsetX: layout.mode == .narrow ? layout.posterViewportOffsetX : 0,
                coverFlowMode: layout.coverFlowMode,
                layoutFit: layout.heroFit,
                maxSummaryLines: layout.maxSummaryLines,
                selectedID: $selectedHeroID
            )
        }
    }

    @ViewBuilder
    private func shelves(_ layout: FeedLayout, firstSpacing: CGFloat) -> some View {
        let tileWidth = dynamicTypeSize.isAccessibilitySize
            ? max(PopularPosterTile.width, min(180, 0.4 * layout.shelfWidth))
            : layout.defaultTileWidth
        if isShowingSkeleton {
            loadingShelf(width: layout.shelfWidth, trailingBleed: layout.shelfBleedWidth, tileWidth: tileWidth)
                .padding(.top, firstSpacing)
        } else {
            if !controller.failedRowTitles.isEmpty {
                failureBanner
                    .padding(.top, firstSpacing)
            }
            let rows = controller.rows.filter { !$0.items.isEmpty }
            ForEach(rows) { row in
                PopularShelf(
                    row: row,
                    tileWidth: tileWidth,
                    viewportWidth: layout.shelfWidth,
                    trailingBleed: layout.shelfBleedWidth,
                    zoomNamespace: zoomNamespace,
                    suppressedZoomIDs: controller.shelfSuppressedZoomIDs[row.id] ?? [],
                    onMore: { router.push(.popularList($0)) }
                )
                .padding(.top, row.id == rows.first?.id && controller.failedRowTitles.isEmpty ? firstSpacing : 18)
                .id(FeedTarget.shelf(row.id))
            }
        }
    }

    private var isShowingSkeleton: Bool {
        controller.isLoading && controller.rows.isEmpty && controller.heroItems.isEmpty
    }

    private func loadingShelf(width: CGFloat, trailingBleed: CGFloat, tileWidth: CGFloat) -> some View {
        let count = max(1, Int(ceil(max(0, width + trailingBleed - Self.sidePadding) / (tileWidth + 12))))
        return VStack(alignment: .leading, spacing: 4) {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, Self.sidePadding)
            HStack(spacing: 12) {
                ForEach(0..<count, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: PopularPosterTile.cornerRadius, style: .continuous)
                        .fill(PopularColors.skeleton(for: colorScheme))
                        .frame(width: tileWidth, height: tileWidth * 1.5)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.leading, Self.sidePadding)
            .frame(width: width + trailingBleed, alignment: .leading)
            .clipped()
            .frame(width: width, alignment: .leading)
            .accessibilityHidden(true)
        }
    }

    private var narrowTabs: some View {
        ViewThatFits(in: .horizontal) {
            tabButtons
            ScrollView(.horizontal) { tabButtons }
                .scrollIndicators(.hidden)
        }
        .frame(maxWidth: .infinity)
        .background { PopularColors.background(for: colorScheme) }
        .accessibilityElement(children: .contain)
    }

    private var tabButtons: some View {
        HStack(spacing: 12) {
            ForEach(AppDestination.allCases) { destination in
                let selected = router.selectedDestination == destination
                Button {
                    router.selectedDestination = destination
                } label: {
                    Text(destination.title)
                        .font(.callout.weight(selected ? .semibold : .medium))
                        .foregroundStyle(selected ? KazumiPalette.accent(for: colorScheme)
                                                   : PopularColors.secondary(for: colorScheme))
                        .fixedSize()
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, Self.sidePadding)
    }

    private var failureBanner: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            Text(String(localized: "\(controller.failedRowTitles.joined(separator: "、"))加载失败。当前镜像可能不可用，请更换镜像或检查网络。"))
                .font(.footnote)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            Button("重新加载") {
                Task { await controller.refresh() }
            }
            .font(.footnote.weight(.semibold))
        }
        .padding(.horizontal, Self.sidePadding)
        .accessibilityElement(children: .combine)
    }

    private var failureView: some View {
        ContentUnavailableView {
            Label("推荐没能加载", systemImage: "wifi.exclamationmark")
        } description: {
            Text("当前镜像可能不可用，请更换镜像或检查网络。")
        } actions: {
            Button {
                Task { await controller.load() }
            } label: {
                Text("重新加载")
                    .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(KazumiPalette.accent(for: colorScheme))
        }
    }

    private static let sidePadding: CGFloat = 16
    private static let columnSpacing: CGFloat = 24

    private enum FeedTarget: Hashable {
        case hero
        case shelf(String)
    }

    @MainActor
    struct FeedLayout {
        enum Mode { case narrow, columns, wideStack }
        static let wideThreshold: CGFloat = 700
        let size: CGSize
        let posterViewportWidth: CGFloat
        let posterViewportOffsetX: CGFloat
        let usesVerticalToolbar: Bool
        let shelfTrailingBleed: CGFloat

        init(size: CGSize, posterViewportWidth: CGFloat? = nil, posterViewportOffsetX: CGFloat = 0,
             usesVerticalToolbar: Bool = false, shelfTrailingBleed: CGFloat = 0) {
            self.size = size
            self.posterViewportWidth = posterViewportWidth ?? size.width
            self.posterViewportOffsetX = posterViewportOffsetX
            self.usesVerticalToolbar = usesVerticalToolbar
            self.shelfTrailingBleed = shelfTrailingBleed
        }

        struct HorizontalViewport {
            let contentWidth: CGFloat
            let contentOffsetX: CGFloat
            let posterWidth: CGFloat
            let posterOffsetX: CGFloat
        }

        static func localWindowSafeX(_ safe: CGRect, viewportInWindow: CGRect) -> ClosedRange<CGFloat>? {
            guard safe.width > 0, viewportInWindow.width > 0 else { return nil }
            return (safe.minX - viewportInWindow.minX)...(safe.maxX - viewportInWindow.minX)
        }

        static func horizontalViewport(width: CGFloat, leftInset: CGFloat, rightInset: CGFloat,
                                       localSafeX: ClosedRange<CGFloat>?, respectsHorizontalSafeArea: Bool) -> HorizontalViewport {
            if respectsHorizontalSafeArea {
                let left = max(0, localSafeX?.lowerBound ?? 0)
                let right = min(width, localSafeX?.upperBound ?? width)
                if right > left {
                    return HorizontalViewport(contentWidth: right - left, contentOffsetX: left,
                                              posterWidth: right - left, posterOffsetX: -sidePadding)
                }
            }
            let left = respectsHorizontalSafeArea ? 0 : leftInset
            let right = respectsHorizontalSafeArea ? 0 : rightInset
            return HorizontalViewport(contentWidth: width, contentOffsetX: 0,
                                      posterWidth: width + left + right, posterOffsetX: -sidePadding - left)
        }

        var isLandscape: Bool { size.width > size.height }

        var mode: Mode {
            if size.width < Self.wideThreshold { return .narrow }
            return isLandscape ? .columns : .wideStack
        }

        var isStackedWithShelves: Bool { mode != .columns }

        var maxSummaryLines: Int? { isStackedWithShelves ? 4 : nil }

        var coverFlowMode: PopularHeroCarousel.LayoutMode {
            isLandscape || usesVerticalToolbar ? .wide : .automatic
        }

        var heroFit: PopularHeroLayout.Fit {
            if isLandscape { return .landscape }
            return mode == .wideStack ? .tabletPortrait : .stacked
        }

        var columnsHeroTopInset: CGFloat {
            guard mode == .columns else { return 0 }
            let titleLine = UIFont.preferredFont(forTextStyle: .title3).lineHeight
            let shelfTitleTop = 12 + max(0, (44 - titleLine) / 2)
            let artworkTopSlack: CGFloat = 6
            return max(0, (shelfTitleTop - artworkTopSlack).rounded())
        }

        private var insetWidth: CGFloat { max(0, size.width - 2 * sidePadding) }

        var cardWidth: CGFloat {
            guard mode == .columns else { return insetWidth }
            return floor((insetWidth - columnSpacing) / 3)
        }

        var heroSize: CGSize {
            let topInset = mode == .columns ? columnsHeroTopInset : 12
            let available = max(1, size.height - topInset)
            if mode == .columns { return CGSize(width: cardWidth, height: available) }
            let fullShelfPreview = defaultTileWidth * 1.5 + 14 + 44 + 4
            let shelfPreview = (usesVerticalToolbar && mode == .narrow)
                ? min(fullShelfPreview, max(120, available - 404))
                : fullShelfPreview
            let height = max(min(240, available), available - shelfPreview)
            return CGSize(width: cardWidth, height: height)
        }

        var shelfWidth: CGFloat {
            mode == .columns ? insetWidth - columnSpacing - cardWidth : size.width
        }

        var shelfBleedWidth: CGFloat {
            guard shelfTrailingBleed > 0 else { return 0 }
            return shelfTrailingBleed + (mode == .columns ? sidePadding : 0)
        }

        var defaultTileWidth: CGFloat { mode == .wideStack ? 132 : PopularPosterTile.width }
    }
}

private struct ShelfBleedClip: ViewModifier {
    let trailingBleed: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if trailingBleed > 0 {
            content.clipShape(ShelfBleedClipShape(trailingBleed: trailingBleed))
        } else {
            content
        }
    }
}

private struct ShelfBleedClipShape: Shape {
    let trailingBleed: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY,
                    width: rect.width + trailingBleed, height: rect.height))
    }
}

enum PopularCopy {
    static func usesTraditionalChinese(_ locale: Locale) -> Bool {
        locale.language.maximalIdentifier.hasPrefix("zh-Hant")
            || Bundle.main.preferredLocalizations.first == "zh-Hant"
    }
}

enum PopularColors {
    static func background(for scheme: ColorScheme) -> Color {
        if scheme == .dark {
            return KazumiThemeColor.oledEnhance ? .black : Color(white: 0.07)
        }
        return KazumiPalette.groupedBackground(for: scheme)
    }

    static func surface(for scheme: ColorScheme) -> Color { KazumiPalette.groupedRow(for: scheme) }

    static func primary(for scheme: ColorScheme) -> Color {
        scheme == .dark ? .white : Color(red: 21.0 / 255, green: 21.0 / 255, blue: 26.0 / 255)
    }

    static func secondary(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 181.0 / 255, green: 181.0 / 255, blue: 189.0 / 255)
            : Color(red: 96.0 / 255, green: 96.0 / 255, blue: 103.0 / 255)
    }

    static func skeleton(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 43.0 / 255, green: 43.0 / 255, blue: 46.0 / 255)
            : Color(red: 222.0 / 255, green: 222.0 / 255, blue: 229.0 / 255)
    }
}

private struct PopularWindowProbe: UIViewRepresentable {
    struct Metrics: Equatable {
        var usesPadTabs = false
        var viewportWidth: CGFloat = 0
        var localSafeX: ClosedRange<CGFloat>? = nil

        func safeX(for width: CGFloat) -> ClosedRange<CGFloat>? {
            abs(viewportWidth - width) <= 0.5 ? localSafeX : nil
        }
    }

    let isActive: Bool
    let layoutSize: CGSize
    let safeAreaInsets: EdgeInsets
    let onChange: (Metrics) -> Void

    func makeUIView(context: Context) -> ProbeView { ProbeView() }

    func updateUIView(_ view: ProbeView, context: Context) {
        let becameActive = !view.isActive && isActive
        let geometryChanged = view.trackedLayoutSize != layoutSize || view.trackedSafeAreaInsets != safeAreaInsets
        view.isActive = isActive
        view.trackedLayoutSize = layoutSize
        view.trackedSafeAreaInsets = safeAreaInsets
        view.onChange = onChange
        view.reportMetrics()
        if becameActive || geometryChanged {
            view.scheduleSettledReport()
        }
    }

    final class ProbeView: UIView {
        var isActive = true
        var trackedLayoutSize: CGSize = .zero
        var trackedSafeAreaInsets: EdgeInsets = .init()
        var onChange: ((Metrics) -> Void)?
        private var lastValue: Metrics?
        private var settledTask: Task<Void, Never>?

        deinit {
            settledTask?.cancel()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            reportMetrics()
            scheduleSettledReport()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            reportMetrics()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            reportMetrics()
            scheduleSettledReport()
        }

        func scheduleSettledReport() {
            settledTask?.cancel()
            settledTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(380))
                guard let self, !Task.isCancelled else { return }
                self.reportMetrics()
            }
        }

        func reportMetrics() {
            guard isActive, let window, onChange != nil else { return }
            guard bounds.width > 0, window.bounds.width > 0 else { return }
            let viewportInWindow = convert(bounds, to: window)
            guard viewportInWindow.width > 0,
                  viewportInWindow.minX >= -1,
                  viewportInWindow.maxX <= window.bounds.width + 1 else { return }
            let safe = window.bounds.inset(by: window.safeAreaInsets)
            let value = Metrics(
                usesPadTabs: traitCollection.userInterfaceIdiom == .pad,
                viewportWidth: viewportInWindow.width,
                localSafeX: PopularScreen.FeedLayout.localWindowSafeX(safe, viewportInWindow: viewportInWindow)
            )
            guard value != lastValue else { return }
            lastValue = value
            Task { @MainActor [weak self] in
                guard let self, self.isActive, self.lastValue == value else { return }
                onChange?(value)
            }
        }
    }
}

private struct PopularToolbarEdgeObserver: ViewModifier {
    let onChange: (Bool) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content
        #else
        if #available(iOS 27.1, *) {
            content.modifier(AvailablePopularToolbarEdgeObserver(onChange: onChange))
        } else {
            content
        }
        #endif
    }
}

#if !targetEnvironment(macCatalyst)
@available(iOS 27.1, *)
private struct AvailablePopularToolbarEdgeObserver: ViewModifier {
    let onChange: (Bool) -> Void
    @Environment(\.toolbarVerticalEdge) private var edge

    func body(content: Content) -> some View {
        content.onChange(of: edge, initial: true) { _, edge in onChange(edge != nil) }
    }
}
#endif
