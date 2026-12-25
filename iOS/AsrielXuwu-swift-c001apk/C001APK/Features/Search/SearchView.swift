import CoolapkKit
import SwiftUI

public struct SearchView: View {
    @Environment(AppState.self) private var appState
    @State private var viewModel = SearchViewModel()
    @State private var scrolledCategory: SearchCategory? = .all
    @State private var frozenSuggestionQuery = ""
    @State private var frozenSuggestions: [String] = []

    public init() {}

    private var isShowingResults: Bool {
        let trimmedQuery = appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return !viewModel.submittedKeyword.isEmpty && viewModel.submittedKeyword == trimmedQuery
    }

    public var body: some View {
        @Bindable var state = appState

        let trimmedQuery = state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let showLanding = trimmedQuery.isEmpty && viewModel.submittedKeyword.isEmpty
        let showSuggestions = !showLanding && (viewModel.submittedKeyword.isEmpty || viewModel.submittedKeyword != trimmedQuery)
        let activeSuggestionQuery = showSuggestions ? trimmedQuery : frozenSuggestionQuery
        let activeSuggestions = showSuggestions ? viewModel.suggestions : frozenSuggestions

        SearchStageContainer(
            showLanding: showLanding,
            showSuggestions: showSuggestions
        ) {
            discoveryLanding
        } suggestions: {
            suggestionsList(query: activeSuggestionQuery, suggestions: activeSuggestions)
        } results: {
            resultsView
        }
        .c001PageBackground()
        .navigationTitle(isShowingResults ? "" : "搜索")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $state.searchQuery,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: searchPrompt
        )
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        .onSubmit(of: .search) {
            Task {
                await viewModel.submitSearch(
                    appState.searchQuery,
                    category: viewModel.category,
                    appState: appState,
                    force: true
                )
            }
        }
        .toolbar {
            if isShowingResults {
                ToolbarItem(placement: .topBarLeading) {
                    ToolbarCategoryStrip(
                        items: SearchCategory.allCases,
                        selection: viewModel.category,
                        titleProvider: { $0.label },
                        budget: ToolbarStripBudget(
                            hasBackButton: false,
                            trailingIconCount: 1
                        ),
                        onSelect: { cat in
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            withAnimation(.snappy(duration: 0.24)) {
                                viewModel.category = cat
                            }
                        }
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("搜索范围", selection: $viewModel.category) {
                        ForEach(SearchCategory.allCases) { cat in
                            Text(cat.label).tag(cat)
                        }
                    }

                    if viewModel.category == .all {
                        Picker("动态类型", selection: $viewModel.feedFilter) {
                            ForEach(SearchFeedFilter.allCases) { filter in
                                Text(filter.label).tag(filter)
                            }
                        }

                        Picker("排序方式", selection: $viewModel.sortOrder) {
                            ForEach(SearchSortOrder.allCases) { sort in
                                Text(sort.label).tag(sort)
                            }
                        }
                    }
                } label: {
                    let isFiltered = viewModel.feedFilter != .all || viewModel.category != .all || viewModel.sortOrder != .defaultOrder
                    Label("筛选与排序", systemImage: "line.3.horizontal.decrease")
                        .foregroundStyle(isFiltered ? Color.accentColor : Color.primary)
                }
                .accessibilityLabel("搜索类型与排序")
            }
        }
        .onAppear {
            if let pending = appState.pendingSearchQuery, !pending.isEmpty {
                appState.pendingSearchQuery = nil
                appState.searchQuery = pending
                Task {
                    await viewModel.submitSearch(pending, category: viewModel.category, appState: appState, force: true)
                }
            }
        }
        .onChange(of: appState.pendingSearchQuery) { _, pending in
            if let pending, !pending.isEmpty {
                appState.pendingSearchQuery = nil
                appState.searchQuery = pending
                Task {
                    await viewModel.submitSearch(pending, category: viewModel.category, appState: appState, force: true)
                }
            }
        }
        .onChange(of: appState.searchQuery) { _, newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                frozenSuggestionQuery = trimmed
            }
            if trimmed.isEmpty {
                viewModel.submittedKeyword = ""
            }
            viewModel.updateSuggestions(for: newValue)
        }
        .onChange(of: viewModel.suggestions) { _, newSuggestions in
            let trimmed = appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                frozenSuggestions = newSuggestions
            }
        }
        .onChange(of: viewModel.feedFilter) { _, _ in
            if viewModel.category == .all && !viewModel.submittedKeyword.isEmpty {
                Task { await viewModel.submitSearch(viewModel.submittedKeyword, category: .all, appState: appState, force: true) }
            }
        }
        .onChange(of: viewModel.sortOrder) { _, _ in
            if viewModel.category == .all && !viewModel.submittedKeyword.isEmpty {
                Task { await viewModel.submitSearch(viewModel.submittedKeyword, category: .all, appState: appState, force: true) }
            }
        }
        .task(id: appState.isSessionBootstrapped) {
            guard appState.isSessionBootstrapped else { return }
            await viewModel.loadDiscoveryIfNeeded(
                loadHotWords: appState.settings.showSearchHotWords,
                loadHotRanking: appState.settings.showSearchHotRanking
            )
        }
        .onChange(of: appState.settings.showSearchHotWords) { _, enabled in
            guard appState.isSessionBootstrapped else { return }
            Task {
                await viewModel.loadDiscoveryIfNeeded(
                    loadHotWords: enabled,
                    loadHotRanking: appState.settings.showSearchHotRanking
                )
            }
        }
        .onChange(of: appState.settings.showSearchHotRanking) { _, enabled in
            guard appState.isSessionBootstrapped else { return }
            Task {
                await viewModel.loadDiscoveryIfNeeded(
                    loadHotWords: appState.settings.showSearchHotWords,
                    loadHotRanking: enabled
                )
            }
        }
    }

    private var searchPrompt: String {
        if viewModel.category == .all {
            if viewModel.feedFilter != .all {
                return "在「\(viewModel.feedFilter.label)」中搜索"
            }
            return "搜索动态、话题、用户、应用"
        }
        return "搜索\(viewModel.category.label)"
    }

    private var discoveryLanding: some View {
        List {
            Section("按类型搜索（可先指定范围）") {
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(SearchCategory.allCases) { cat in
                                let selected = viewModel.category == cat
                                Button {
                                    withAnimation(.snappy(duration: 0.24)) {
                                        viewModel.category = cat
                                    }
                                } label: {
                                    Text(cat.label)
                                        .font(.subheadline.weight(selected ? .semibold : .medium))
                                        .lineLimit(1)
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 8)
                                        .foregroundStyle(selected ? Color.accentColor : Color.primary)
                                        .glassEffect(.regular.interactive(), in: .capsule)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
                .scrollClipDisabled()
                .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))

                if viewModel.category == .all {
                    ScrollView(.horizontal, showsIndicators: false) {
                        GlassEffectContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                ForEach(SearchFeedFilter.allCases) { filter in
                                    let selected = viewModel.feedFilter == filter
                                    Button {
                                        withAnimation(.snappy(duration: 0.24)) {
                                            viewModel.feedFilter = filter
                                        }
                                    } label: {
                                        Text(filter.label)
                                            .font(.subheadline.weight(selected ? .semibold : .medium))
                                            .lineLimit(1)
                                            .padding(.horizontal, 16)
                                            .padding(.vertical, 8)
                                            .foregroundStyle(selected ? Color.accentColor : Color.primary)
                                            .glassEffect(.regular.interactive(), in: .capsule)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 8)
                        }
                    }
                    .scrollClipDisabled()
                    .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
                }
            }

            if !appState.settings.searchHistory.isEmpty {
                Section {
                    ForEach(appState.settings.searchHistory, id: \.self) { term in
                        Button {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            appState.searchQuery = term
                            Task { await viewModel.submitSearch(term, category: viewModel.category, appState: appState, force: true) }
                        } label: {
                            Label(term, systemImage: "clock")
                        }
                        .swipeActions {
                            Button("删除", role: .destructive) {
                                appState.settings.removeSearchHistory(term)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("搜索历史")
                        Spacer()
                        Button("清空") {
                            appState.settings.clearSearchHistory()
                        }
                        .font(.caption)
                    }
                }
            }

            if appState.settings.showSearchHotWords && !viewModel.hotWords.isEmpty {
                Section("热门搜索") {
                    ForEach(Array(viewModel.hotWords.enumerated()), id: \.offset) { idx, word in
                        Button {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            appState.searchQuery = word
                            Task { await viewModel.submitSearch(word, category: viewModel.category, appState: appState, force: true) }
                        } label: {
                            HStack(spacing: 10) {
                                Text("\(idx + 1)")
                                    .font(.caption.weight(.bold))
                                    .monospacedDigit()
                                    .foregroundStyle(idx < 3 ? Color.orange : Color.secondary)
                                    .frame(width: 20)
                                Text(word)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "magnifyingglass")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }

            if appState.settings.showSearchHotRanking {
                Section {
                    if viewModel.isLoadingDiscovery && viewModel.hotRankingRows.isEmpty {
                        HStack {
                            Spacer()
                            ProgressView()
                            Spacer()
                        }
                    } else if viewModel.hotRankingRows.isEmpty {
                        Text("下拉或稍后刷新加载热榜")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(viewModel.hotRankingRows.prefix(20).enumerated()), id: \.element.id) { idx, row in
                            hotRankingRowView(row: row, rank: idx + 1)
                        }
                    }
                } header: {
                    HStack {
                        Text("酷安热榜")
                        Spacer()
                        Button("完整热榜") {
                            appState.push(.page(link: "V9_HOME_TAB_RANKING", title: "热榜"))
                        }
                        .font(.caption)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.immediately)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .refreshable {
            await viewModel.loadDiscoveryIfNeeded(
                force: true,
                loadHotWords: appState.settings.showSearchHotWords,
                loadHotRanking: appState.settings.showSearchHotRanking
            )
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
    }

    @ViewBuilder
    private func hotRankingRowView(row: HomeFeedRow, rank: Int) -> some View {
        switch row {
        case let .feed(feed):
            let headline = !feed.messageTitle.isEmpty
                ? feed.messageTitle
                : FeedHTMLParser.plainText(feed.message).trimmingCharacters(in: .whitespacesAndNewlines)
            Button {
                let targetID = feed.effectiveFeedID
                if feed.isDeleted || targetID.isEmpty {
                    appState.showToast("该动态已被删除或不存在")
                } else {
                    appState.push(.feed(id: targetID, initial: feed))
                }
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Text("\(rank)")
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(rank <= 3 ? Color.red : Color.secondary)
                        .frame(width: 22, alignment: .center)

                    VStack(alignment: .leading, spacing: 4) {
                        EmojiBundleStore.richEmojiText(
                            headline.isEmpty ? feed.username : headline,
                            emojiPointSize: 16,
                            showEmoji: appState.settings.showEmoji,
                            enableLinks: false
                        )
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)

                        HStack(spacing: 8) {
                            if !feed.username.isEmpty {
                                Text(feed.username)
                            }
                            if feed.replyNum > 0 {
                                Text("\(Formatting.count(feed.replyNum)) 评")
                            }
                            if feed.likeNum > 0 {
                                Text("\(Formatting.count(feed.likeNum)) 赞")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
            }
        case let .topic(topic):
            Button {
                appState.cacheTopicDetail(topic)
                appState.push(.topic(tag: topic.title))
            } label: {
                HStack(spacing: 10) {
                    Text("\(rank)")
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(rank <= 3 ? Color.red : Color.secondary)
                        .frame(width: 22)
                    Text(TopicItem.cleanTitle(topic.title))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(
                        topic.feedNum > 0
                            ? "\(Formatting.count(topic.feedNum)) 讨论"
                            : (!topic.feedNumText.isEmpty
                                ? "\(topic.feedNumText) 讨论"
                                : (!topic.hotNumText.isEmpty ? "\(topic.hotNumText) 热度" : "0 讨论"))
                    )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        case let .product(product):
            Button {
                appState.cacheProductDetail(product)
                appState.push(.product(id: product.id, initialTitle: product.title))
            } label: {
                HStack(spacing: 10) {
                    Text("\(rank)")
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(rank <= 3 ? Color.red : Color.secondary)
                        .frame(width: 22)
                    Text(product.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Spacer()
                }
            }
        default:
            EmptyView()
        }
    }

    private func suggestionsList(query: String, suggestions: [String]) -> some View {
        SearchSuggestionsListView(
            query: query,
            suggestions: suggestions,
            onSearchCurrent: {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                Task { await viewModel.submitSearch(query, category: viewModel.category, appState: appState, force: true) }
            },
            onSelectSuggestion: { word in
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                appState.searchQuery = word
                Task { await viewModel.submitSearch(word, category: viewModel.category, appState: appState, force: true) }
            }
        )
    }

    private var resultsView: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 0) {
                ForEach(SearchCategory.allCases) { cat in
                    categoryResultPage(for: cat)
                        .containerRelativeFrame(.horizontal)
                        .frame(maxHeight: .infinity)
                        .id(cat)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $scrolledCategory)
        .scrollClipDisabled()
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onAppear {
            if scrolledCategory != viewModel.category {
                scrolledCategory = viewModel.category
            }
        }
        .onChange(of: scrolledCategory) { _, newCat in
            if let newCat, newCat != viewModel.category {
                viewModel.category = newCat
            }
        }
        .onChange(of: viewModel.category) { _, newCat in
            if scrolledCategory != newCat {
                withAnimation(.snappy(duration: 0.24)) {
                    scrolledCategory = newCat
                }
            }
            if !viewModel.submittedKeyword.isEmpty {
                Task { await viewModel.submitSearch(viewModel.submittedKeyword, category: newCat, appState: appState) }
            }
        }
    }

    @ViewBuilder
    private func categoryResultPage(for cat: SearchCategory) -> some View {
        let isSearching = viewModel.searchingCategories.contains(cat)
        let expectedKey = viewModel.currentQueryKey(for: viewModel.submittedKeyword, category: cat)
        let hasLoaded = viewModel.searchedQueryKeyByCategory[cat] == expectedKey && !viewModel.submittedKeyword.isEmpty
        let rows = viewModel.rowsByCategory[cat] ?? []
        let isEmpty = cat == .dyh ? viewModel.dyhResults.isEmpty : rows.isEmpty

        if (!hasLoaded || isSearching) && isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isEmpty {
            ContentUnavailableView.search(text: viewModel.submittedKeyword)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    if cat == .dyh {
                        ForEach(Array(viewModel.dyhResults.enumerated()), id: \.element.id) { idx, dyh in
                            DyhRowView(dyh: dyh)
                                .onAppear {
                                    if idx >= viewModel.dyhResults.count - 4 {
                                        Task { await viewModel.loadMore(category: .dyh, appState: appState) }
                                    }
                                }
                        }
                    } else {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                            HomeRowRenderer(row: row)
                                .onAppear {
                                    if idx >= rows.count - 4 {
                                        Task { await viewModel.loadMore(category: cat, appState: appState) }
                                    }
                                }
                        }
                    }
                    if viewModel.loadingMoreCategories.contains(cat) {
                        ProgressView().padding(.vertical, 16)
                    }
                }
                .padding(.bottom, 16)
        }
        .refreshable {
            await viewModel.submitSearch(viewModel.submittedKeyword, category: cat, appState: appState, force: true)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
    }
    }
}

public struct ScopedSearchToolbarButton: View {
    public let context: ScopedSearchContext

    @Environment(AppState.self) private var appState

    public init(context: ScopedSearchContext) {
        self.context = context
    }

    public var body: some View {
        Button {
            appState.push(.scopedSearch(context: context, transitionID: nil))
        } label: {
            Label("搜索\(context.kind.scopeLabel)", systemImage: "magnifyingglass")
        }
        .accessibilityLabel("搜索\(context.kind.scopeLabel)")
    }
}

public struct ScopedSearchView: View {
    public let context: ScopedSearchContext

    @Environment(AppState.self) private var appState
    @State private var viewModel: ScopedSearchViewModel
    @State private var scrolledFilter: SearchFeedFilter? = .all
    @State private var frozenSuggestionQuery = ""
    @State private var frozenSuggestions: [String] = []

    public init(context: ScopedSearchContext) {
        self.context = context
        self._viewModel = State(initialValue: ScopedSearchViewModel(context: context))
    }

    private var availableFilters: [SearchFeedFilter] {
        SearchFeedFilter.options(for: context.kind)
    }

    private var isShowingResults: Bool {
        let trimmed = viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return !viewModel.submittedKeyword.isEmpty && viewModel.submittedKeyword == trimmed
    }

    private var searchPrompt: String {
        let targetName = context.title.isEmpty ? context.kind.scopeLabel : "「\(context.title)」"
        if !isShowingResults && viewModel.feedFilter != .all {
            return "在\(targetName)中搜索\(viewModel.feedFilter.label)"
        }
        return "在\(targetName)中搜索"
    }

    public var body: some View {
        let trimmed = viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let showLanding = trimmed.isEmpty && viewModel.submittedKeyword.isEmpty
        let showSuggestions = !showLanding && (viewModel.submittedKeyword.isEmpty || viewModel.submittedKeyword != trimmed)
        let activeSuggestionQuery = showSuggestions ? trimmed : frozenSuggestionQuery
        let activeSuggestions = showSuggestions ? viewModel.suggestions : frozenSuggestions

        SearchStageContainer(
            showLanding: showLanding,
            showSuggestions: showSuggestions
        ) {
            landingView
        } suggestions: {
            suggestionsView(query: activeSuggestionQuery, suggestions: activeSuggestions)
        } results: {
            resultsView
        }
        .c001PageBackground()
        .navigationTitle(isShowingResults ? "" : (context.title.isEmpty ? "搜索\(context.kind.scopeLabel)" : "\(context.kind.scopeLabel)：\(context.title)"))
        .navigationBarTitleDisplayMode(.inline)
        .c001MinimalBackButton(isActive: isShowingResults)
        .searchable(
            text: $viewModel.query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: searchPrompt
        )
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        .onSubmit(of: .search) {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            Task {
                await viewModel.submitSearch(viewModel.query, filter: viewModel.feedFilter, appState: appState, force: true)
            }
        }
        .toolbar {
            if isShowingResults {
                ToolbarItem(placement: .topBarLeading) {
                    ToolbarCategoryStrip(
                        items: availableFilters,
                        selection: viewModel.feedFilter,
                        titleProvider: { $0.label },
                        budget: ToolbarStripBudget(
                            hasBackButton: true,
                            trailingIconCount: 1
                        ),
                        onSelect: { filter in
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            withAnimation(.snappy(duration: 0.24)) {
                                viewModel.feedFilter = filter
                            }
                        }
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("内容类型", selection: $viewModel.feedFilter) {
                        ForEach(availableFilters) { filter in
                            Text(filter.label).tag(filter)
                        }
                    }

                    Picker("排序方式", selection: $viewModel.sortOrder) {
                        ForEach(SearchSortOrder.allCases) { sort in
                            Text(sort.label).tag(sort)
                        }
                    }
                } label: {
                    let isFiltered = viewModel.feedFilter != .all || viewModel.sortOrder != .defaultOrder
                    Label("筛选与排序", systemImage: "line.3.horizontal.decrease")
                        .foregroundStyle(isFiltered ? Color.accentColor : Color.primary)
                }
                .accessibilityLabel("搜索筛选与排序")
            }
        }
        .onChange(of: viewModel.query) { _, newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                frozenSuggestionQuery = trimmed
            }
            if trimmed.isEmpty {
                viewModel.submittedKeyword = ""
            }
            viewModel.updateSuggestions(for: newValue)
        }
        .onChange(of: viewModel.suggestions) { _, newSuggestions in
            let trimmed = viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                frozenSuggestions = newSuggestions
            }
        }
        .onChange(of: viewModel.sortOrder) { _, _ in
            if !viewModel.submittedKeyword.isEmpty {
                Task { await viewModel.submitSearch(viewModel.submittedKeyword, filter: viewModel.feedFilter, appState: appState, force: true) }
            }
        }
    }

    private var landingView: some View {
        List {
            Section("内容类型（在\(context.kind.scopeLabel)内筛选）") {
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(availableFilters) { filter in
                                let selected = viewModel.feedFilter == filter
                                Button {
                                    withAnimation(.snappy(duration: 0.24)) {
                                        viewModel.feedFilter = filter
                                    }
                                } label: {
                                    Text(filter.label)
                                        .font(.subheadline.weight(selected ? .semibold : .medium))
                                        .lineLimit(1)
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 8)
                                        .foregroundStyle(selected ? Color.accentColor : Color.primary)
                                        .glassEffect(.regular.interactive(), in: .capsule)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
                .scrollClipDisabled()
                .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
            }

            Section("排序方式") {
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(SearchSortOrder.allCases) { sort in
                                let selected = viewModel.sortOrder == sort
                                Button {
                                    withAnimation(.snappy(duration: 0.24)) {
                                        viewModel.sortOrder = sort
                                    }
                                } label: {
                                    Text(sort.label)
                                        .font(.subheadline.weight(selected ? .semibold : .medium))
                                        .lineLimit(1)
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 8)
                                        .foregroundStyle(selected ? Color.accentColor : Color.primary)
                                        .glassEffect(.regular.interactive(), in: .capsule)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
                .scrollClipDisabled()
                .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
            }

            if !appState.settings.searchHistory.isEmpty {
                Section {
                    ForEach(appState.settings.searchHistory, id: \.self) { term in
                        Button {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            viewModel.query = term
                            Task { await viewModel.submitSearch(term, filter: viewModel.feedFilter, appState: appState, force: true) }
                        } label: {
                            Label(term, systemImage: "clock")
                        }
                        .swipeActions {
                            Button("删除", role: .destructive) {
                                appState.settings.removeSearchHistory(term)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("搜索历史")
                        Spacer()
                        Button("清空") {
                            appState.settings.clearSearchHistory()
                        }
                        .font(.caption)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.immediately)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .scrollEdgeEffectStyle(.soft, for: .top)
    }

    private func suggestionsView(query: String, suggestions: [String]) -> some View {
        SearchSuggestionsListView(
            query: query,
            suggestions: suggestions,
            onSearchCurrent: {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                Task { await viewModel.submitSearch(query, filter: viewModel.feedFilter, appState: appState, force: true) }
            },
            onSelectSuggestion: { word in
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                viewModel.query = word
                Task { await viewModel.submitSearch(word, filter: viewModel.feedFilter, appState: appState, force: true) }
            }
        )
    }

    private var resultsView: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 0) {
                ForEach(availableFilters) { filter in
                    filterResultPage(for: filter)
                        .containerRelativeFrame(.horizontal)
                        .frame(maxHeight: .infinity)
                        .id(filter)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $scrolledFilter)
        .scrollClipDisabled()
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onAppear {
            if scrolledFilter != viewModel.feedFilter {
                scrolledFilter = viewModel.feedFilter
            }
        }
        .onChange(of: scrolledFilter) { _, newFilter in
            if let newFilter, newFilter != viewModel.feedFilter {
                viewModel.feedFilter = newFilter
            }
        }
        .onChange(of: viewModel.feedFilter) { _, newFilter in
            if scrolledFilter != newFilter {
                withAnimation(.snappy(duration: 0.24)) {
                    scrolledFilter = newFilter
                }
            }
            if !viewModel.submittedKeyword.isEmpty {
                Task { await viewModel.submitSearch(viewModel.submittedKeyword, filter: newFilter, appState: appState) }
            }
        }
    }

    @ViewBuilder
    private func filterResultPage(for filter: SearchFeedFilter) -> some View {
        let isSearching = viewModel.searchingFilters.contains(filter)
        let expectedKey = viewModel.currentQueryKey(for: viewModel.submittedKeyword, filter: filter)
        let hasLoaded = viewModel.searchedQueryKeyByFilter[filter] == expectedKey && !viewModel.submittedKeyword.isEmpty
        let rows = viewModel.rowsByFilter[filter] ?? []

        if (!hasLoaded || isSearching) && rows.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if rows.isEmpty {
            ContentUnavailableView.search(text: viewModel.submittedKeyword)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                        HomeRowRenderer(row: row)
                            .onAppear {
                                ImagePipeline.shared.preheatRows(rows, from: idx)
                                if idx >= rows.count - 5 {
                                    Task { await viewModel.loadMore(filter: filter, appState: appState) }
                                }
                            }
                    }
                    if viewModel.loadingMoreFilters.contains(filter) {
                        ProgressView().padding(.vertical, 16)
                    }
                }
                .padding(.bottom, 16)
            }
            .refreshable {
                await viewModel.submitSearch(viewModel.submittedKeyword, filter: filter, appState: appState, force: true)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
    }
}

private struct SearchStageContainer<Landing: View, Suggestions: View, Results: View>: View {
    @Environment(\.isSearching) private var isSearching

    let showLanding: Bool
    let showSuggestions: Bool
    @ViewBuilder let landing: () -> Landing
    @ViewBuilder let suggestions: () -> Suggestions
    @ViewBuilder let results: () -> Results

    @State private var wasSearching = false

    var body: some View {
        let isEndingSearchSession = wasSearching && !isSearching

        ZStack {
            landing()
                .allowsHitTesting(showLanding)
                .accessibilityHidden(!showLanding)

            Group {
                if showSuggestions {
                    suggestions()
                        .c001PageBackground()
                        .transition(isEndingSearchSession ? .identity : .opacity)
                } else if !showLanding {
                    results()
                        .c001PageBackground()
                        .transition(isEndingSearchSession ? .identity : .opacity)
                }
            }
            .transaction { transaction in
                if isEndingSearchSession {
                    transaction.animation = nil
                }
            }
            .animation(isEndingSearchSession ? nil : .easeOut(duration: 0.16), value: showSuggestions)
            .animation(isEndingSearchSession ? nil : .easeOut(duration: 0.16), value: showLanding)
        }
        .onAppear {
            wasSearching = isSearching
        }
        .onChange(of: isSearching) { _, newValue in
            wasSearching = newValue
        }
    }
}

private struct SearchSuggestionsListView: View {
    let query: String
    let suggestions: [String]
    let onSearchCurrent: () -> Void
    let onSelectSuggestion: (String) -> Void

    var body: some View {
        List {
            Section {
                Button(action: onSearchCurrent) {
                    Label("搜索「\(query)」", systemImage: "magnifyingglass")
                        .fontWeight(.medium)
                        .foregroundStyle(.primary)
                }
            }

            if !suggestions.isEmpty {
                Section("搜索建议") {
                    ForEach(suggestions, id: \.self) { word in
                        Button {
                            onSelectSuggestion(word)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "magnifyingglass")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Text(word)
                                    .foregroundStyle(.primary)
                                Spacer()
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.immediately)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .scrollEdgeEffectStyle(.soft, for: .top)
    }
}
