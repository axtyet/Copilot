import SwiftUI

struct PopularListScreen: View {
    let source: PopularListSource
    var zoomNamespace: Namespace.ID?

    @State private var controller: Controller
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(source: PopularListSource, zoomNamespace: Namespace.ID? = nil) {
        self.source = source
        self.zoomNamespace = zoomNamespace
        _controller = State(initialValue: Controller(source: source))
    }

    var body: some View {
        GeometryReader { outer in
            let usableWidth = outer.size.width
            let count = columnCount(for: outer.size)
            let itemWidth = posterWidth(for: usableWidth, columns: count)
            let gridColumns = Array(
                repeating: GridItem(.fixed(itemWidth), spacing: Self.columnSpacing, alignment: .top),
                count: count
            )

            ScrollView {
                if usableWidth > 0 {
                    LazyVStack(spacing: 0) {
                        LazyVGrid(columns: gridColumns, alignment: .leading, spacing: Self.rowSpacing) {
                            ForEach(controller.items) { item in
                                BangumiPosterCard(
                                    item: item,
                                    width: itemWidth,
                                    zoomNamespace: zoomNamespace
                                )
                                .frame(width: itemWidth, alignment: .top)
                            }
                        }
                        .id(count)
                        .padding(.horizontal, Self.horizontalPadding)
                        .padding(.top, 12)
                        .padding(.bottom, 24)

                        Color.clear
                            .frame(height: 1)
                            .task(id: controller.items.count) {
                                await controller.loadMoreIfNeeded()
                            }
                    }
                }

                if controller.isLoadingMore {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 16)
                }
            }
            .scrollIndicators(.hidden)
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
        .navigationTitle(source.title)
        .navigationBarTitleDisplayMode(.inline)
        .background(KazumiPalette.background(for: colorScheme).ignoresSafeArea())
        .overlay {
            if controller.items.isEmpty && controller.isFailed {
                failureView
            }
        }
        .task {
            await controller.loadFirstPage()
        }
    }

    private var failureView: some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("列表没能加载")
                .font(.headline)
            Text("当前镜像可能不可用，请更换镜像或检查网络。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("重新加载") {
                Task { await controller.loadFirstPage() }
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
        }
    }

    // MARK: - 网格尺寸（对齐追番页 §四 / §6.2 规格）

    private static let horizontalPadding: CGFloat = 16
    private static let columnSpacing: CGFloat = 10
    private static let rowSpacing: CGFloat = 14

    private func columnCount(for size: CGSize) -> Int {
        if dynamicTypeSize >= .accessibility4 { return 1 }
        if dynamicTypeSize >= .accessibility1 { return 2 }
        let step: CGFloat = (size.height > 0 && size.height < 600 && size.width > size.height) ? 120 : 160
        return max(3, Int(floor((size.width - Self.horizontalPadding * 2 + Self.columnSpacing) / step)))
    }

    private func posterWidth(for width: CGFloat, columns: Int) -> CGFloat {
        let each = KazumiLayout.posterColumnWidth(
            containerWidth: width,
            columns: columns,
            spacing: Self.columnSpacing,
            padding: Self.horizontalPadding
        )
        return width >= 700 ? min(each, 200) : each
    }
}

// MARK: - 控制器

extension PopularListScreen {
    @MainActor
    @Observable
    final class Controller {
        private(set) var items: [BangumiItem] = []
        private(set) var isLoadingMore = false
        private(set) var isFailed = false

        private let source: PopularListSource
        private var offset = 0
        private var reachedEnd = false
        private static let pageSize = 24

        init(source: PopularListSource) {
            self.source = source
        }

        func loadFirstPage() async {
            guard Self.shouldReloadFirstPage(itemCount: items.count) else { return }
            items.removeAll()
            offset = 0
            reachedEnd = false
            isFailed = false
            await loadNext()
        }

        nonisolated static func shouldReloadFirstPage(itemCount: Int) -> Bool {
            itemCount == 0
        }

        func loadMoreIfNeeded() async {
            guard !isLoadingMore, !reachedEnd, !items.isEmpty else { return }
            await loadNext()
        }

        private func loadNext() async {
            guard !isLoadingMore, !reachedEnd else { return }
            isLoadingMore = true
            let page: [BangumiItem]?
            switch source {
            case .trending:
                page = BangumiAcceleration.usesKazumiCache
                    ? await BangumiAPI.mirrorPopular(limit: Self.pageSize, offset: offset)
                    : await BangumiAPI.trends(limit: Self.pageSize, offset: offset)
            case .ranked:
                page = await BangumiAPI.ranked(limit: Self.pageSize, offset: offset)
            case .collected:
                page = await BangumiAPI.collected(limit: Self.pageSize, offset: offset)
            case .season:
                let range = AnimeSeason.seasonRange(for: Date())
                let groups = BangumiAcceleration.usesKazumiCache
                    ? await BangumiAPI.mirrorSeasonCalendar(start: range.start, end: range.end)
                    : await BangumiAPI.seasonCalendarBySearch(start: range.start, end: range.end)
                page = groups.flatMap { $0 }
                reachedEnd = true
            case .tag(let tag):
                page = BangumiAcceleration.usesKazumiCache
                    ? await BangumiAPI.mirrorPopular(tag: tag, limit: Self.pageSize, offset: offset)
                    : await BangumiAPI.listByTag(rank: Int.random(in: 1...8000), tag: tag)
            }

            guard let page else {
                isLoadingMore = false
                isFailed = items.isEmpty
                return
            }
            if page.isEmpty {
                reachedEnd = true
            } else {
                var existing = Set(items.map(\.id))
                for item in page where existing.insert(item.id).inserted {
                    items.append(item)
                }
                offset += page.count
            }
            if case .tag = source, !BangumiAcceleration.usesKazumiCache { reachedEnd = true }
            isLoadingMore = false
            isFailed = items.isEmpty
        }
    }
}
