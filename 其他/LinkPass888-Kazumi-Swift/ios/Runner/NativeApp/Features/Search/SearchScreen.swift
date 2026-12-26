import SwiftUI

struct SearchScreen: View {
    var initialKeyword: String = ""
    var zoomNamespace: Namespace.ID?

    @State private var controller = SearchController()
    @State private var searchTask: Task<Void, Never>?
    @State private var imageSearchLifetime = SearchSessionImageLifetime()
    @State private var submittedQuery: String?
    @State private var input = ""
    @State private var didHandleInitialKeyword = false
    @State private var isShowingFilters = false
    @State private var isShowingImageSearch = false
    @State private var notShowWatched = UserDefaults.standard.bool(forKey: "kazumi.settings.searchNotShowWatched")
    @State private var notShowAbandoned = UserDefaults.standard.bool(forKey: "kazumi.settings.searchNotShowAbandoned")
    @State private var recentItems: [RecentSearchItem] = []
    @State private var cachedFilterState = SearchFilterState()
    @State private var hiddenIDs: Set<Int> = []
    @State private var cachedVisibleItems: [BangumiItem] = []
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(AppRouter.self) private var router
    @Environment(LibraryStore.self) private var library
    @State private var containerSize: CGSize = .zero

    private var isWideTier: Bool {
        containerSize.width >= 700 && containerSize.height >= 600
    }

    private var hasSearched: Bool { submittedQuery != nil }


    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if containerSize.width > 0 {
                    if hasSearched {
                        results
                    } else {
                        discovery
                    }
                }
            }
            .padding(.top, hasSearched ? 8 : 16)
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            if size.width > 0 { containerSize = size }
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollDismissesKeyboard(.immediately)
        .background(KazumiPalette.background(for: colorScheme).ignoresSafeArea())
        .navigationTitle("搜索")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $input,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "搜索番剧名称"
        )
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onSubmit(of: .search) { submit(input) }
        .onChange(of: input) { oldValue, newValue in
            if newValue.isEmpty, !oldValue.isEmpty {
                clearSearch()
            }
        }
        .onChange(of: submittedQuery, initial: true) { _, newValue in
            refreshFilterState(for: newValue)
        }
        .onChange(of: library.entries, initial: true) { _, _ in
            refreshVisibility()
        }
        .onChange(of: controller.bangumiList, initial: true) { _, _ in
            refreshVisibleItems()
        }
        .onChange(of: notShowWatched) { _, _ in
            refreshVisibility()
        }
        .onChange(of: notShowAbandoned) { _, _ in
            refreshVisibility()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    openImageSearch()
                } label: {
                    Label("以图搜番", systemImage: "photo.on.rectangle")
                        .foregroundStyle(.primary)
                }
                .tint(.primary)
                .accessibilityLabel("以图搜番")
            }
        }
        .sheet(isPresented: $isShowingFilters) {
            SearchFilterSheet(
                initial: SearchParser(input).toFilterState(),
                notShowWatched: notShowWatched,
                notShowAbandoned: notShowAbandoned
            ) { result in
                notShowWatched = result.notShowWatched
                notShowAbandoned = result.notShowAbandoned
                UserDefaults.standard.set(notShowWatched, forKey: "kazumi.settings.searchNotShowWatched")
                UserDefaults.standard.set(notShowAbandoned, forKey: "kazumi.settings.searchNotShowAbandoned")
                submit(SearchParser.fromFilterState(result.state))
            }
        }
        .navigationDestination(isPresented: $isShowingImageSearch) {
            ImageSearchScreen { keyword in
                submit(keyword)
            }
        }
        .onAppear {
            reloadRecentItems()
            submitIncomingSearch()
        }
        .onChange(of: router.pendingSearchKeyword) {
            submitIncomingSearch()
        }
    }

    // MARK: - 发现态

    private var discovery: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                isShowingFilters = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.secondary.opacity(0.14))
                        )
                        .fixedSize()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("按条件查找")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("题材、放送时间与评分")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .background(
                    KazumiPalette.cardShape(cornerRadius: 16, scheme: colorScheme)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.1 : 0.06), lineWidth: 0.5)
                )
            }
            .buttonStyle(SearchCardButtonStyle())
            .padding(.horizontal, 16)

            recentSearches
        }
        .frame(maxWidth: isWideTier ? 700 : .infinity)
        .frame(maxWidth: .infinity)
    }

    private struct RecentSearchItem: Identifiable, Hashable {
        let query: String
        let label: String
        var id: String { query }
    }

    private func reloadRecentItems() {
        recentItems = SearchHistoryStore.load().prefix(8).map { keyword in
            RecentSearchItem(query: keyword, label: readable(keyword))
        }
    }

    @ViewBuilder
    private var recentSearches: some View {
        if !recentItems.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("最近搜索")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("查看全部") { router.push(.webSearchHistory) }
                        .font(.caption)
                }
                .padding(.horizontal, 20)

                KazumiFlowLayout(spacing: 8, rowSpacing: 8) {
                    ForEach(recentItems) { item in
                        Button {
                            submit(item.query)
                        } label: {
                            Text(item.label)
                                .font(.footnote)
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(Color.secondary.opacity(0.12))
                                )
                                .foregroundStyle(.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.top, 28)
        }
    }

    // MARK: - 结果

    private func refreshFilterState(for query: String?) {
        cachedFilterState = SearchParser(query ?? "").toFilterState()
    }

    private func refreshVisibility() {
        var hidden: Set<Int> = []
        if notShowWatched || notShowAbandoned {
            for entry in library.entries {
                let type = CollectType(rawValue: entry.type)
                if notShowWatched, type == .watched { hidden.insert(entry.id) }
                if notShowAbandoned, type == .dropped { hidden.insert(entry.id) }
            }
        }
        if hidden != hiddenIDs { hiddenIDs = hidden }
        applyVisibleFilter(hidden)
    }

    private func refreshVisibleItems() {
        applyVisibleFilter(hiddenIDs)
    }

    private func applyVisibleFilter(_ hidden: Set<Int>) {
        let list = controller.bangumiList
        let visible = hidden.isEmpty ? list : list.filter { !hidden.contains($0.id) }
        if visible != cachedVisibleItems { cachedVisibleItems = visible }
    }

    private func resultsHeader(shownCount: Int) -> some View {
        let state = cachedFilterState
        let countLabel = countText(shownCount: shownCount)
        return VStack(alignment: .leading, spacing: 6) {
            if dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: 4) {
                    Text("搜索结果")
                        .font(.headline)
                    Text(countLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                }
                HStack(spacing: 4) {
                    Spacer(minLength: 8)
                    sortControl(state)
                    filterButton(state)
                }
            } else {
                HStack(spacing: 4) {
                    Text("搜索结果")
                        .font(.headline)
                    Text(countLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.leading, 4)
                    Spacer(minLength: 8)
                    sortControl(state)
                    filterButton(state)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private func sortControl(_ state: SearchFilterState) -> some View {
        if !state.isIdSearch {
            sortMenu(current: state.sort)
                .padding(.trailing, 4)
        }
    }

    private func filterButton(_ state: SearchFilterState) -> some View {
        Button {
            isShowingFilters = true
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .overlay(alignment: .topTrailing) {
                    if state.hasAdvancedFilters {
                        Circle()
                            .fill(KazumiPalette.accent(for: colorScheme))
                            .frame(width: 7, height: 7)
                            .padding(.top, 8)
                            .padding(.trailing, 8)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("筛选番剧")
    }

    private func countText(shownCount: Int) -> String {
        let allCount = controller.bangumiList.count
        if controller.isLoading && allCount == 0 { return String(localized: "正在搜索…") }
        if shownCount < allCount {
            return String(localized: "\(String(describing: shownCount)) 部番剧 · 隐藏 \(String(describing: allCount - shownCount)) 部")
        }
        return String(localized: "\(String(describing: shownCount)) 部番剧")
    }

    private func sortMenu(current: String) -> some View {
        Menu {
            ForEach(["heat", "rank", "score", "match"], id: \.self) { value in
                Button {
                    var state = cachedFilterState
                    state.sort = value
                    submit(SearchParser.fromFilterState(state))
                } label: {
                    if value == current {
                        Label(String(localized: "按\(String(describing: SearchFilterState.sortLabel(value)))排序"), systemImage: "checkmark")
                    } else {
                        Text(String(localized: "按\(String(describing: SearchFilterState.sortLabel(value)))排序"))
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(SearchFilterState.sortLabel(current))
                    .font(.subheadline.weight(.medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 17, weight: .semibold))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
    }

    private func readable(_ query: String) -> String {
        let text = SearchParser(query).toFilterState().readableQuery
        return text.isEmpty ? query : text
    }

    @ViewBuilder
    private var results: some View {
        let items = cachedVisibleItems
        resultsHeader(shownCount: items.count)

        if controller.isLoading && controller.bangumiList.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
        } else if controller.bangumiList.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Text("没有找到番剧")
                    .font(.headline)
                Button("修改条件") { isShowingFilters = true }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 60)
        } else {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                ForEach(items) { item in
                    SearchResultCard(item: item, width: cardWidth, zoomNamespace: zoomNamespace)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)

            Color.clear
                .frame(height: 1)
                .task(id: "\(controller.bangumiList.count)/\(items.count)") {
                    await loadMoreIfNeeded()
                }
        }
    }

    private var availableWidth: CGFloat {
        max(0, containerSize.width - 32)
    }

    private var columnCount: Int {
        if dynamicTypeSize.isAccessibilitySize { return 1 }
        let count = max(2, Int(floor(availableWidth / 180)))
        return isWideTier ? min(count, 6) : count
    }

    private var cardWidth: CGFloat {
        guard availableWidth > 0 else { return 0 }
        let width = (availableWidth - CGFloat(columnCount - 1) * 12) / CGFloat(columnCount)
        if isWideTier && dynamicTypeSize.isAccessibilitySize {
            return min(width, 218)
        }
        return width
    }

    private var columns: [GridItem] {
        Array(
            repeating: GridItem(.fixed(cardWidth), spacing: 12, alignment: .top),
            count: columnCount
        )
    }

    // MARK: - 行为

    private func openImageSearch() {
        isShowingImageSearch = true
    }

    private func submitIncomingSearch() {
        let prefill = didHandleInitialKeyword ? "" : initialKeyword
        didHandleInitialKeyword = true
        if let picked = router.pendingSearchKeyword {
            router.pendingSearchKeyword = nil
            submit(picked)
        } else if !prefill.isEmpty {
            submit(prefill)
        }
    }

    private func clearSearch() {
        searchTask?.cancel()
        searchTask = nil
        submittedQuery = nil
        cachedFilterState = SearchFilterState()
        controller.clear()
    }

    private func submit(_ value: String) {
        searchTask?.cancel()
        let state = SearchParser(value).toFilterState()
        let query = SearchParser.fromFilterState(state)
        input = query
        submittedQuery = query
        cachedFilterState = state
        if !query.isEmpty {
            SearchHistoryStore.record(query)
            reloadRecentItems()
        }
        searchTask = Task {
            guard submittedQuery == query else { return }
            await controller.searchBangumi(query, type: "init")
        }
    }

    private func loadMoreIfNeeded() async {
        guard !controller.isLoading, controller.hasMoreSearchResults,
              let query = submittedQuery else { return }
        await controller.searchBangumi(query)
    }
}


private struct SearchCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

private final class SearchSessionImageLifetime {
    deinit {
        Task { @MainActor in
            ImageSearchSession.shared.reset()
        }
    }
}
