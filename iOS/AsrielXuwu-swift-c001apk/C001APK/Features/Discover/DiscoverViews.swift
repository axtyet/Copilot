import CoolapkKit
import SwiftUI
import UIKit
import WebKit

private struct ChoiceChip: Identifiable, Hashable {
    let id: String
    let title: String
}

private enum SortBarExtractor {
    struct Result {
        let filteredRows: [HomeFeedRow]
        let options: [HomeSection]
        let selectedTitle: String
    }

    static func extract(from rows: [HomeFeedRow]) -> Result {
        var filtered: [HomeFeedRow] = []
        filtered.reserveCapacity(rows.count)
        var foundOptions: [HomeSection] = []
        var foundSelectedTitle = ""

        for row in rows {
            if case let .linkBar(id, links) = row, id.hasPrefix("sortbar-") {
                if foundOptions.isEmpty, !links.isEmpty {
                    foundOptions = links
                    let parts = id.split(separator: "-", maxSplits: 2, omittingEmptySubsequences: false)
                    if parts.count == 3 {
                        foundSelectedTitle = String(parts[2])
                    }
                }
                continue
            }
            filtered.append(row)
        }

        return Result(filteredRows: filtered, options: foundOptions, selectedTitle: foundSelectedTitle)
    }
}

// MARK: - Topic Detail

public struct TopicDetailView: View {
    public let tag: String

    @Environment(AppState.self) private var appState
    @State private var topic: TopicItem?
    @State private var activeTabID = "lastupdate_desc"
    @State private var scrolledTabID: String? = "lastupdate_desc"
    @State private var sortOptionsByTab: [String: [HomeSection]] = [:]
    @State private var selectedSortIDByTab: [String: String] = [:]
    @State private var rowsByTab: [String: [HomeFeedRow]] = [:]
    @State private var recentTopicTabOrder: [String] = []
    @State private var loadedTabs: Set<String> = []
    @State private var loadingTabs: Set<String> = []
    @State private var failedTabs: Set<String> = []
    @State private var loadingMoreTabs: Set<String> = []
    @State private var pageByTab: [String: Int] = [:]
    @State private var hasMoreByTab: [String: Bool] = [:]
    @State private var isTogglingFollow = false
    @State private var headerScroll = EntityHeaderScrollCoordinator<String>(initialHeaderHeight: 100, initialStripHeight: 52)
    @State private var pagerAligner = HorizontalPagerAligner()
    @State private var hasInitialized = false
    @State private var didResolveTopicMetadata = false

    private var showCollapsedNavToolbar: Bool {
        topic != nil && headerScroll.isNavCollapsed
    }

    private let fallbackSortOptions: [HomeSection] = [
        HomeSection(id: "lastupdate_desc", title: "最新回复", subtitle: "lastupdate_desc", url: "", style: ""),
        HomeSection(id: "dateline_desc", title: "最新发布", subtitle: "dateline_desc", url: "", style: ""),
        HomeSection(id: "popular", title: "热门", subtitle: "popular", url: "", style: "")
    ]

    private let singleDefaultTopicTab = HomeSection(
        id: "all_topic_feeds",
        title: "讨论",
        subtitle: "lastupdate_desc",
        url: "",
        style: ""
    )

    public init(tag: String) { self.tag = tag }

    private var activeTabs: [HomeSection] {
        if let apiTabs = (topic ?? appState.cachedTopicDetail(tag: tag))?.tabs, !apiTabs.isEmpty {
            return apiTabs
        }
        if didResolveTopicMetadata {
            return [singleDefaultTopicTab]
        }
        return []
    }

    private var selectedTabItem: HomeSection {
        activeTabs.first { $0.id == activeTabID }
            ?? activeTabs.first
            ?? singleDefaultTopicTab
    }

    private func resolveInitialTab(from resolvedTabs: [HomeSection], topic: TopicItem?) -> HomeSection? {
        let saved = appState.pageTabSelections["topic-\(tag)"]
        if let saved, let matchedSaved = resolvedTabs.first(where: { $0.id == saved }) {
            return matchedSaved
        }
        if let apiSel = topic?.selectedTab, !apiSel.isEmpty,
           let matchedAPI = resolvedTabs.first(where: { $0.subtitle == apiSel || $0.id == apiSel || $0.title == apiSel }) {
            return matchedAPI
        }
        return resolvedTabs.first
    }

    private func sortOptions(for tabItem: HomeSection) -> [HomeSection] {
        if let dynamic = sortOptionsByTab[tabItem.id], !dynamic.isEmpty {
            return dynamic
        }
        if tabItem.id == singleDefaultTopicTab.id || tabItem.title == "讨论" || tabItem.url.isEmpty {
            return fallbackSortOptions
        }
        return []
    }

    private var currentSortOptions: [HomeSection] {
        sortOptions(for: selectedTabItem)
    }

    private func selectedSortOption(for tabItem: HomeSection) -> HomeSection? {
        let options = sortOptions(for: tabItem)
        guard !options.isEmpty else { return nil }
        if let chosenID = selectedSortIDByTab[tabItem.id],
           let matched = options.first(where: { $0.id == chosenID }) {
            return matched
        }
        return options.first
    }

    public var body: some View {
        ScrollViewReader { proxy in
            Group {
                if !didResolveTopicMetadata && activeTabs.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let activeTopicIdx = activeTabs.firstIndex(where: { $0.id == activeTabID }) ?? 0
                    ZStack(alignment: .top) {
                        ScrollViewReader { horizontalProxy in
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 0) {
                                    ForEach(Array(activeTabs.enumerated()), id: \.element.id) { idx, tabItem in
                                        Group {
                                            if headerScroll.isTabMounted(tabItem.id, index: idx, activeIndex: activeTopicIdx) {
                                                topicFeedScrollPage(for: tabItem)
                                            } else {
                                                Color.clear
                                            }
                                        }
                                        .containerRelativeFrame(.horizontal)
                                        .frame(maxHeight: .infinity)
                                        .id(tabItem.id)
                                    }
                                }
                                .scrollTargetLayout()
                            }
                            .scrollTargetBehavior(.paging)
                            .scrollPosition(id: $scrolledTabID)
                            .scrollClipDisabled()
                            .onAppear {
                                var tx = Transaction(animation: nil)
                                tx.disablesAnimations = true
                                withTransaction(tx) {
                                    horizontalProxy.scrollTo(activeTabID, anchor: .leading)
                                }
                            }
                            .onScrollGeometryChange(for: HorizontalPagerGeometry.self) { geo in
                                HorizontalPagerGeometry(
                                    containerWidth: geo.containerSize.width,
                                    contentWidth: geo.contentSize.width,
                                    offsetX: geo.contentOffset.x + geo.contentInsets.leading
                                )
                            } action: { _, pagerGeo in
                                pagerAligner.syncIfNeeded(
                                    geometry: pagerGeo,
                                    tabIDs: activeTabs.map(\.id),
                                    proxy: horizontalProxy
                                ) { scrolledTabID = $0 }
                            }
                        }

                        PinnedEntityHeaderOverlay(
                            coordinator: headerScroll,
                            hasHeader: true
                        ) {
                            if let currentTopic = topic ?? appState.cachedTopicDetail(tag: tag) {
                                topicHeaderCard(currentTopic)
                                    .padding(.top, 8)
                            } else {
                                topicPlaceholderHeaderCard
                                    .padding(.top, 8)
                            }
                        } tabStrip: {
                            EmptyView()
                        }
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !appState.settings.hideHomePublishButton {
                    FloatingPublishButton(accessibilityLabel: "在话题中发布") {
                        if appState.accounts.isLoggedIn {
                            let currentTopic = topic ?? appState.cachedTopicDetail(tag: tag)
                            appState.composeMode = .contextualFeed(
                                ComposeContextResolver.forTopic(
                                    tag: tag,
                                    topic: currentTopic,
                                    activeTab: selectedTabItem,
                                    allTabs: activeTabs
                                )
                            )
                        } else {
                            appState.showLoginSheet = true
                        }
                    }
                    .padding(.trailing, 16)
                    .padding(.bottom, 12)
                }
            }
            .bottomCategoryWheel(
                items: activeTabs,
                selection: selectedTabItem,
                titleProvider: \.title,
                isEdgeMinimized: headerScroll.isWheelEdgeMinimized,
                bottomInset: appState.settings.hideHomePublishButton ? 12 : 70,
                onSelect: { option in
                    pagerAligner.clear()
                    activeTabID = option.id
                },
                onReselect: { option in
                    withAnimation(.snappy) {
                        proxy.scrollTo("topic-top-\(option.id)", anchor: .top)
                    }
                },
                onExpandFromEdge: {
                    headerScroll.expandWheel()
                },
                onMinimizeToEdge: {
                    headerScroll.minimizeWheel()
                }
            )
            .c001PageBackground()
            .navigationTitle(topic?.title.isEmpty == false ? TopicItem.cleanTitle(topic!.title) : TopicItem.cleanTitle(tag))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let topic, showCollapsedNavToolbar {
                    let navLines = topicNavLines(topic)
                    CollapsedNavEntityToolbar(
                        avatarURL: topic.logo,
                        primaryLine: navLines.primary,
                        secondaryLine: navLines.secondary,
                        isFollowed: topic.isFollowed,
                        showFollowButton: true,
                        isDisabled: isTogglingFollow,
                        fallbackSystemImage: "number",
                        onTapAvatar: {
                            withAnimation(.snappy) {
                                proxy.scrollTo("topic-top-\(selectedTabItem.id)", anchor: .top)
                            }
                        },
                        onTapFollow: {
                            Task { await toggleFollow(topic) }
                        }
                    )
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    let cleanTag = TopicItem.cleanTitle(topic?.title.isEmpty == false ? topic!.title : tag)
                    Button {
                        appState.push(.scopedSearch(
                            context: ScopedSearchContext(
                                kind: .topic,
                                title: cleanTag,
                                pageType: "tag",
                                pageParam: cleanTag
                            ),
                            transitionID: nil
                        ))
                    } label: {
                        Label("搜索话题", systemImage: "magnifyingglass")
                    }
                    .accessibilityLabel("搜索话题")

                    if !currentSortOptions.isEmpty {
                        let tab = selectedTabItem
                        let options = currentSortOptions
                        let selectedID = selectedSortOption(for: tab)?.id ?? options[0].id
                        Menu {
                            ForEach(options) { opt in
                                Button {
                                    selectedSortIDByTab[tab.id] = opt.id
                                    Task { await reloadFeeds(for: tab, force: true) }
                                } label: {
                                    HStack {
                                        Text(opt.title)
                                        if opt.id == selectedID {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            Label("排序方式", systemImage: "arrow.up.arrow.down")
                        }
                        .accessibilityLabel("排序方式")
                    }
                }
            }
            .animation(.snappy(duration: 0.24), value: !currentSortOptions.isEmpty)
            .onChange(of: scrolledTabID) { _, newValue in
                guard !pagerAligner.shouldIgnoreScrolledChange(newValue) else { return }
                if let newValue, newValue != activeTabID {
                    activeTabID = newValue
                }
            }
            .onChange(of: activeTabID) { _, newValue in
                appState.pageTabSelections["topic-\(tag)"] = newValue
                headerScroll.switchToTab(newValue)
                failedTabs.remove(newValue)
                if scrolledTabID != newValue, pagerAligner.pendingTabID == nil {
                    withAnimation(.snappy(duration: 0.24)) {
                        scrolledTabID = newValue
                    }
                }
                if didResolveTopicMetadata,
                   let target = activeTabs.first(where: { $0.id == newValue }) {
                    Task { await reloadFeeds(for: target, force: false) }
                }
            }
            .onAppear {
                if topic == nil, let cached = appState.cachedTopicDetail(tag: tag) {
                    topic = cached
                    let resolvedTabs = cached.tabs.isEmpty ? [singleDefaultTopicTab] : cached.tabs
                    if let initialTab = resolveInitialTab(from: resolvedTabs, topic: cached) {
                        activeTabID = initialTab.id
                        scrolledTabID = initialTab.id
                        pagerAligner.expectInitialTab(initialTab.id, firstTabID: resolvedTabs.first?.id)
                        headerScroll.activateInitialTab(initialTab.id, replacingPlaceholder: true)
                    } else {
                        headerScroll.activateInitialTab(activeTabID, replacingPlaceholder: true)
                    }
                    didResolveTopicMetadata = true
                }
            }
            .task(id: tag) {
                if topic == nil, let cached = appState.cachedTopicDetail(tag: tag) {
                    topic = cached
                }
                guard !hasInitialized || topic == nil else {
                    headerScroll.activateInitialTab(activeTabID, replacingPlaceholder: true)
                    return
                }
                var loadedTopic = try? await API.topicDetail(tag: tag)
                if var fetched = loadedTopic {
                    if !fetched.isFollowed && (topic?.isFollowed == true || appState.isEntityKnownFollowed(kind: "topic", keys: [fetched.id, tag, fetched.title])) {
                        fetched.isFollowed = true
                    }
                    appState.cacheTopicDetail(fetched, forTag: tag)
                    loadedTopic = appState.cachedTopicDetail(tag: tag) ?? fetched
                }
                hasInitialized = (loadedTopic != nil)
                let effectiveTopic = loadedTopic ?? topic
                let resolvedTabs = (effectiveTopic?.tabs.isEmpty == false) ? effectiveTopic!.tabs : [singleDefaultTopicTab]
                let initialTab = resolveInitialTab(from: resolvedTabs, topic: effectiveTopic)
                if let loadedTopic {
                    topic = loadedTopic
                }
                if let initialTab {
                    pagerAligner.expectInitialTab(initialTab.id, firstTabID: resolvedTabs.first?.id)
                    activeTabID = initialTab.id
                    scrolledTabID = initialTab.id
                    headerScroll.activateInitialTab(initialTab.id, replacingPlaceholder: true)
                }
                didResolveTopicMetadata = true
                if let initialTab {
                    let shouldForce = !loadedTabs.contains(initialTab.id) && !loadingTabs.contains(initialTab.id)
                    Task { await reloadFeeds(for: initialTab, force: shouldForce) }
                }
            }
        }
    }

    private var topicPlaceholderHeaderCard: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.secondarySystemFill))
                .frame(width: 58, height: 58)
                .overlay {
                    Image(systemName: "number")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(TopicItem.cleanTitle(tag))
                    .font(.headline)
                Text("正在加载话题信息…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
        }
        .padding(16)
        .c001CardStyle(cornerRadius: 22)
        .padding(.horizontal, 12)
    }

    private func topicHeaderCard(_ topic: TopicItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                RemoteImageView(url: topic.logo, maxPixelSize: 180)
                    .frame(width: 58, height: 58)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(TopicItem.cleanTitle(topic.title)).font(.headline)
                        if !topic.ratingScore.isEmpty {
                            Label("\(topic.ratingScore) 分", systemImage: "star.fill")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.15), in: Capsule())
                                .foregroundStyle(Color.orange)
                        }
                    }
                    Text(topicStatsText(topic))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !topic.description.isEmpty {
                        Text(topic.description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                Button(topic.isFollowed ? "已关注" : "关注") {
                    Task { await toggleFollow(topic) }
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .foregroundStyle(topic.isFollowed ? Color.primary : Color.white)
                .background(topic.isFollowed ? Color(uiColor: .tertiarySystemFill) : Color.accentColor, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(
                            topic.isFollowed ? Color(uiColor: .separator).opacity(0.45) : Color.white.opacity(0.28),
                            lineWidth: 0.8
                        )
                }
                .buttonStyle(.plain)
                .disabled(isTogglingFollow)
            }

            if !topic.ratingDimensions.isEmpty {
                VStack(spacing: 5) {
                    ForEach(topic.ratingDimensions.prefix(4)) { dim in
                        HStack(spacing: 8) {
                            Text(dim.name)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .frame(width: 56, alignment: .leading)
                                .lineLimit(1)
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.primary.opacity(0.08))
                                    Capsule()
                                        .fill(Color.orange)
                                        .frame(width: max(4, geo.size.width * min(1.0, max(0, dim.score / 10.0))))
                                }
                            }
                            .frame(height: 5)
                            Text(String(format: "%.1f", dim.score))
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .frame(width: 26, alignment: .trailing)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(16)
        .c001CardStyle(cornerRadius: 22)
        .padding(.horizontal, 12)
    }

    private func topicFeedScrollPage(for tabItem: HomeSection) -> some View {
        let rows = rowsByTab[tabItem.id] ?? []
        let isLoadingTab = loadingTabs.contains(tabItem.id)
        let hasLoaded = loadedTabs.contains(tabItem.id)
        let hasFailed = failedTabs.contains(tabItem.id)
        let isCurrentTab = (tabItem.id == selectedTabItem.id)

        let topInsetHeight = headerScroll.topSpacerHeight(hasHeader: true, hasStrip: false)

        return ScrollView {
            VStack(spacing: 0) {
                Color.clear
                    .frame(height: max(0, topInsetHeight))
                    .id("topic-top-\(tabItem.id)")
                LazyVStack(alignment: .leading, spacing: 10) {
                    if ((!hasLoaded && !hasFailed) || isLoadingTab) && rows.isEmpty {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                            .task(id: "\(tabItem.id)-\(isCurrentTab)-\(didResolveTopicMetadata)-\(isLoadingTab)") {
                                guard isCurrentTab,
                                      didResolveTopicMetadata,
                                      !loadedTabs.contains(tabItem.id),
                                      !loadingTabs.contains(tabItem.id),
                                      !failedTabs.contains(tabItem.id) else { return }
                                Task { await reloadFeeds(for: tabItem, force: false) }
                            }
                    } else if hasFailed && rows.isEmpty {
                        ContentUnavailableView {
                            Label("加载失败", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text("未能加载该分类内容")
                        } actions: {
                            Button("重试") {
                                Task { await reloadFeeds(for: tabItem, force: true) }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity, minHeight: 200)
                    } else if rows.isEmpty {
                        ContentUnavailableView("暂无话题动态", systemImage: "number")
                            .frame(maxWidth: .infinity, minHeight: 200)
                    } else {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                            HomeRowRenderer(row: row)
                                .onAppear {
                                    ImagePipeline.shared.preheatRows(rows, from: idx)
                                    if idx >= rows.count - 8 { Task { await loadMore(for: tabItem) } }
                                }
                        }
                    }
                }
                .padding(.bottom, 16)
            }
            .background {
                ActiveContentScrollViewBinder(isActive: isCurrentTab)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .onScrollGeometryChange(for: VerticalScrollMetrics.self) { geo in
            VerticalScrollMetrics(geometry: geo)
        } action: { _, metrics in
            headerScroll.recordScrollMetrics(metrics, for: tabItem.id)
        }
        .task(id: "\(tabItem.id)-\(isCurrentTab)-\(didResolveTopicMetadata)") {
            guard isCurrentTab,
                  didResolveTopicMetadata,
                  !loadedTabs.contains(tabItem.id),
                  !loadingTabs.contains(tabItem.id),
                  !failedTabs.contains(tabItem.id) else { return }
            Task { await reloadFeeds(for: tabItem, force: false) }
        }
        .refreshable {
            if var fetched = try? await API.topicDetail(tag: tag) {
                if !fetched.isFollowed && (topic?.isFollowed == true || appState.isEntityKnownFollowed(kind: "topic", keys: [fetched.id, tag, fetched.title])) {
                    fetched.isFollowed = true
                }
                appState.cacheTopicDetail(fetched, forTag: tag)
                topic = appState.cachedTopicDetail(tag: tag) ?? fetched
            }
            await reloadFeeds(for: tabItem, force: true)
        }
    }

    private func topicNavLines(_ topic: TopicItem) -> (primary: String, secondary: String) {
        let primary: String
        if !topic.hotNumText.isEmpty {
            primary = "\(topic.hotNumText) 热度"
        } else if topic.hotNum > 0 {
            primary = "\(Formatting.count(topic.hotNum)) 热度"
        } else if topic.feedNum > 0 {
            primary = "\(Formatting.count(topic.feedNum)) 讨论"
        } else if !topic.feedNumText.isEmpty {
            primary = "\(topic.feedNumText) 讨论"
        } else {
            primary = TopicItem.cleanTitle(topic.title)
        }
        let discussPart = topic.feedNum > 0
            ? "\(Formatting.count(topic.feedNum)) 讨论"
            : (!topic.feedNumText.isEmpty ? "\(topic.feedNumText) 讨论" : "")
        let followPart = "\(Formatting.count(topic.followNum)) 关注"
        let secondary = discussPart.isEmpty || primary.contains("讨论")
            ? followPart
            : "\(discussPart) · \(followPart)"
        return (primary, secondary)
    }

    private func topicStatsText(_ topic: TopicItem) -> String {
        let primary: String
        if topic.feedNum > 0 {
            primary = "\(Formatting.count(topic.feedNum)) 讨论"
        } else if !topic.feedNumText.isEmpty {
            primary = "\(topic.feedNumText) 讨论"
        } else if !topic.hotNumText.isEmpty {
            primary = "\(topic.hotNumText) 热度"
        } else if topic.hotNum > 0 {
            primary = "\(Formatting.count(topic.hotNum)) 热度"
        } else {
            primary = "0 讨论"
        }
        return "\(primary) · \(Formatting.count(topic.followNum)) 关注"
    }

    private func touchTopicTab(_ id: String) {
        recentTopicTabOrder.removeAll { $0 == id }
        recentTopicTabOrder.append(id)
        while recentTopicTabOrder.count > 8 {
            let evicted = recentTopicTabOrder.removeFirst()
            guard evicted != id, evicted != activeTabID else { continue }
            rowsByTab.removeValue(forKey: evicted)
            loadedTabs.remove(evicted)
            pageByTab.removeValue(forKey: evicted)
            hasMoreByTab.removeValue(forKey: evicted)
            headerScroll.evictTab(evicted)
        }
    }

    private func reloadFeeds(for tabItem: HomeSection, force: Bool) async {
        touchTopicTab(tabItem.id)
        if !force && (loadedTabs.contains(tabItem.id) || loadingTabs.contains(tabItem.id)) { return }
        failedTabs.remove(tabItem.id)
        loadingTabs.insert(tabItem.id)
        defer {
            loadingTabs.remove(tabItem.id)
        }
        pageByTab[tabItem.id] = 1
        hasMoreByTab[tabItem.id] = true
        let activeTag = topic?.title.isEmpty == false ? topic!.title : tag
        let chosenSort = selectedSortOption(for: tabItem)
        do {
            let fetched: [HomeFeedRow]
            if let chosenSort, !chosenSort.url.isEmpty {
                fetched = try await API.linkFeed(link: chosenSort.url, page: 1)
            } else {
                let listType = chosenSort?.id ?? "lastupdate_desc"
                fetched = try await API.topicTabFeeds(
                    tag: activeTag,
                    topicID: topic?.id,
                    tab: tabItem,
                    listType: listType,
                    page: 1
                )
            }
            let extracted = SortBarExtractor.extract(from: fetched)
            if !extracted.options.isEmpty {
                sortOptionsByTab[tabItem.id] = extracted.options
                if selectedSortIDByTab[tabItem.id] == nil,
                   !extracted.selectedTitle.isEmpty,
                   let matched = extracted.options.first(where: { $0.title == extracted.selectedTitle }) {
                    selectedSortIDByTab[tabItem.id] = matched.id
                }
            }
            withAnimation(.smooth(duration: 0.24)) {
                rowsByTab[tabItem.id] = extracted.filteredRows
                loadedTabs.insert(tabItem.id)
            }
            hasMoreByTab[tabItem.id] = !extracted.filteredRows.isEmpty
        } catch {
            if !(error is CancellationError) {
                failedTabs.insert(tabItem.id)
                _ = await appState.handleAPIError(error)
            }
        }
    }

    private func loadMore(for tabItem: HomeSection) async {
        guard hasMoreByTab[tabItem.id] != false,
              !loadingTabs.contains(tabItem.id),
              !loadingMoreTabs.contains(tabItem.id) else { return }
        loadingMoreTabs.insert(tabItem.id)
        defer { loadingMoreTabs.remove(tabItem.id) }
        let next = (pageByTab[tabItem.id] ?? 1) + 1
        let activeTag = topic?.title.isEmpty == false ? topic!.title : tag
        let chosenSort = selectedSortOption(for: tabItem)
        let fetched: [HomeFeedRow]?
        if let chosenSort, !chosenSort.url.isEmpty {
            fetched = try? await API.linkFeed(link: chosenSort.url, page: next)
        } else {
            let listType = chosenSort?.id ?? "lastupdate_desc"
            fetched = try? await API.topicTabFeeds(
                tag: activeTag,
                topicID: topic?.id,
                tab: tabItem,
                listType: listType,
                page: next
            )
        }
        if let fetched {
            let cleaned = SortBarExtractor.extract(from: fetched).filteredRows
            let current = rowsByTab[tabItem.id] ?? []
            var seen = Set(current.map(\.id))
            let unique = cleaned.filter { seen.insert($0.id).inserted }
            rowsByTab[tabItem.id] = current + unique
            hasMoreByTab[tabItem.id] = !unique.isEmpty
            if unique.isEmpty {
                appState.showToast("没有更多内容了")
            } else {
                pageByTab[tabItem.id] = next
            }
        }
    }

    private func toggleFollow(_ current: TopicItem) async {
        guard appState.accounts.isLoggedIn else { appState.showLoginSheet = true; return }
        guard !isTogglingFollow else { return }
        let rawTitle = current.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetTag = rawTitle.isEmpty ? tag.trimmingCharacters(in: .whitespacesAndNewlines) : rawTitle
        guard !targetTag.isEmpty else {
            appState.showToast("话题标签为空")
            return
        }
        isTogglingFollow = true
        defer { isTogglingFollow = false }
        let next = !current.isFollowed
        let prevCount = current.followNum
        topic?.isFollowed = next
        if next {
            topic?.followNum += 1
        } else if (topic?.followNum ?? 0) > 0 {
            topic?.followNum -= 1
        }
        do {
            try await API.followTopic(tag: targetTag, follow: next)
            if let updated = topic {
                appState.cacheTopicDetail(updated, forTag: tag, explicitFollowChange: true)
            }
            appState.showToast(next ? "已关注话题" : "已取消关注")
        } catch {
            let msg = error.localizedDescription
            if next && (msg.contains("已经关注") || msg.contains("不能重复") || msg.contains("已关注")) {
                topic?.isFollowed = true
                topic?.followNum = prevCount
                if let updated = topic {
                    appState.cacheTopicDetail(updated, forTag: tag, explicitFollowChange: true)
                }
                appState.showToast("已关注话题")
            } else if !next && (msg.contains("未关注") || msg.contains("还没有关注")) {
                topic?.isFollowed = false
                topic?.followNum = prevCount
                if let updated = topic {
                    appState.cacheTopicDetail(updated, forTag: tag, explicitFollowChange: true)
                }
            } else {
                topic?.isFollowed = !next
                topic?.followNum = prevCount
                _ = await appState.handleAPIError(error)
            }
        }
    }
}

// MARK: - Product Detail

public struct ProductDetailView: View {
    public let productID: String
    public let initialTitle: String?

    @Environment(AppState.self) private var appState
    @State private var product: ProductItem?
    @State private var apiTabs: [HomeSection] = []
    @State private var activeTabID = "all_product_feeds"
    @State private var scrolledTabID: String? = "all_product_feeds"
    @State private var sortOptionsByTab: [String: [HomeSection]] = [:]
    @State private var selectedSortIDByTab: [String: String] = [:]
    @State private var rowsByTab: [String: [HomeFeedRow]] = [:]
    @State private var recentProductTabOrder: [String] = []
    @State private var loadedTabs: Set<String> = []
    @State private var loadingTabs: Set<String> = []
    @State private var failedTabs: Set<String> = []
    @State private var loadingMoreTabs: Set<String> = []
    @State private var pageByTab: [String: Int] = [:]
    @State private var hasMoreByTab: [String: Bool] = [:]
    @State private var isLoadingHeader = true
    @State private var isTogglingFollow = false
    @State private var headerScroll = EntityHeaderScrollCoordinator<String>(initialHeaderHeight: 112, initialStripHeight: 52)
    @State private var pagerAligner = HorizontalPagerAligner()
    @State private var hasInitialized = false
    @State private var didResolveProductTabs = false

    private var showCollapsedNavToolbar: Bool {
        product != nil && headerScroll.isNavCollapsed
    }
    @State private var productVariants: [ProductConfigVariant] = []
    @State private var productSpecs: [ProductSpecEntry] = []
    @State private var variantSpecSectionsByID: [String: [ProductSpecSection]] = [:]
    @State private var loadingVariantSpecIDs: Set<String> = []
    @State private var selectedVariantID: String = ""
    @State private var isLoadingSpecs = false
    @State private var showCompareSheet = false

    private let fallbackTabs: [ChoiceChip] = [
        ChoiceChip(id: "all_product_feeds", title: "讨论"),
        ChoiceChip(id: "__specs__", title: "参数")
    ]

    private let fallbackSortOptions: [HomeSection] = [
        HomeSection(id: "lastupdate_desc", title: "最新回复", subtitle: "lastupdate_desc", url: "", style: ""),
        HomeSection(id: "dateline_desc", title: "最新发布", subtitle: "dateline_desc", url: "", style: ""),
        HomeSection(id: "popular", title: "热门讨论", subtitle: "popular", url: "", style: "")
    ]

    public init(productID: String, initialTitle: String? = nil) {
        self.productID = productID
        self.initialTitle = initialTitle
    }

    private func isConfigTab(id: String, title: String) -> Bool {
        let lowerID = id.lowercased()
        return id == "__specs__"
            || title.contains("参数")
            || title.contains("配置")
            || lowerID.contains("config")
            || lowerID.contains("param")
    }

    private func resolvedChoices(from effectiveTabs: [HomeSection]) -> [ChoiceChip] {
        var base: [ChoiceChip] = !effectiveTabs.isEmpty
            ? effectiveTabs.map { ChoiceChip(id: $0.url, title: $0.title) }
            : fallbackTabs
        if !base.contains(where: { isConfigTab(id: $0.id, title: $0.title) }) {
            base.append(ChoiceChip(id: "__specs__", title: "参数"))
        }
        return base
    }

    private func preferredInitialTabID(from choices: [ChoiceChip]) -> String? {
        choices.first(where: {
            !isConfigTab(id: $0.id, title: $0.title) && ($0.title.contains("讨论") || $0.id == "all_product_feeds")
        })?.id
            ?? choices.first(where: { !isConfigTab(id: $0.id, title: $0.title) })?.id
            ?? choices.first?.id
    }

    private var activeChips: [ChoiceChip] {
        let effectiveTabs = !apiTabs.isEmpty ? apiTabs : (product?.tabs ?? appState.cachedProductDetail(id: productID)?.tabs ?? [])
        if !effectiveTabs.isEmpty {
            return resolvedChoices(from: effectiveTabs)
        }
        if didResolveProductTabs {
            return fallbackTabs
        }
        return []
    }

    private var selectedChip: ChoiceChip {
        activeChips.first { $0.id == activeTabID }
            ?? activeChips.first
            ?? fallbackTabs[0]
    }

    private func sortOptions(for chip: ChoiceChip) -> [HomeSection] {
        if isConfigTab(id: chip.id, title: chip.title) { return [] }
        if let dynamic = sortOptionsByTab[chip.id], !dynamic.isEmpty {
            return dynamic
        }
        if chip.title == "讨论" || chip.id == "all_product_feeds" || apiTabs.isEmpty {
            return fallbackSortOptions
        }
        return []
    }

    private var currentSortOptions: [HomeSection] {
        sortOptions(for: selectedChip)
    }

    private func selectedSortOption(for tabID: String) -> HomeSection? {
        guard let chip = activeChips.first(where: { $0.id == tabID }) else { return nil }
        let options = sortOptions(for: chip)
        guard !options.isEmpty else { return nil }
        if let chosenID = selectedSortIDByTab[tabID],
           let matched = options.first(where: { $0.id == chosenID }) {
            return matched
        }
        return options.first
    }

    public var body: some View {
        ScrollViewReader { proxy in
            Group {
                if !didResolveProductTabs && activeChips.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let activeProdIdx = activeChips.firstIndex(where: { $0.id == activeTabID }) ?? 0
                    ZStack(alignment: .top) {
                        ScrollViewReader { horizontalProxy in
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 0) {
                                    ForEach(Array(activeChips.enumerated()), id: \.element.id) { idx, chip in
                                        Group {
                                            if headerScroll.isTabMounted(chip.id, index: idx, activeIndex: activeProdIdx) {
                                                productFeedPage(for: chip)
                                            } else {
                                                Color.clear
                                            }
                                        }
                                        .containerRelativeFrame(.horizontal)
                                        .frame(maxHeight: .infinity)
                                        .id(chip.id)
                                    }
                                }
                                .scrollTargetLayout()
                            }
                            .scrollTargetBehavior(.paging)
                            .scrollPosition(id: $scrolledTabID)
                            .scrollClipDisabled()
                            .onAppear {
                                var tx = Transaction(animation: nil)
                                tx.disablesAnimations = true
                                withTransaction(tx) {
                                    horizontalProxy.scrollTo(activeTabID, anchor: .leading)
                                }
                            }
                            .onScrollGeometryChange(for: HorizontalPagerGeometry.self) { geo in
                                HorizontalPagerGeometry(
                                    containerWidth: geo.containerSize.width,
                                    contentWidth: geo.contentSize.width,
                                    offsetX: geo.contentOffset.x + geo.contentInsets.leading
                                )
                            } action: { _, pagerGeo in
                                pagerAligner.syncIfNeeded(
                                    geometry: pagerGeo,
                                    tabIDs: activeChips.map(\.id),
                                    proxy: horizontalProxy
                                ) { scrolledTabID = $0 }
                            }
                        }

                        PinnedEntityHeaderOverlay(
                            coordinator: headerScroll,
                            hasHeader: true
                        ) {
                            if let currentProduct = product ?? appState.cachedProductDetail(id: productID) {
                                productHeaderCard(currentProduct)
                                    .padding(.top, 8)
                            } else {
                                HStack(spacing: 12) {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(Color(.secondarySystemFill))
                                        .frame(width: 60, height: 60)
                                        .overlay {
                                            Image(systemName: "iphone")
                                                .font(.title3.weight(.semibold))
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(initialTitle?.isEmpty == false ? initialTitle! : "数码详情")
                                            .font(.headline)
                                        Text("正在加载数码详情…")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 8)
                                }
                                .padding(16)
                                .c001CardStyle(cornerRadius: 22)
                                .padding(.horizontal, 12)
                                .padding(.top, 8)
                            }
                        } tabStrip: {
                            EmptyView()
                        }
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !appState.settings.hideHomePublishButton {
                    FloatingPublishButton(accessibilityLabel: "在数码设备页发布") {
                        if appState.accounts.isLoggedIn {
                            let currentProduct = product ?? appState.cachedProductDetail(id: productID)
                            appState.composeMode = .contextualFeed(
                                ComposeContextResolver.forProduct(
                                    productID: productID,
                                    initialTitle: initialTitle,
                                    product: currentProduct,
                                    selectedChipTitle: selectedChip.title,
                                    selectedChipID: selectedChip.id
                                )
                            )
                        } else {
                            appState.showLoginSheet = true
                        }
                    }
                    .padding(.trailing, 16)
                    .padding(.bottom, 12)
                }
            }
            .bottomCategoryWheel(
                items: activeChips,
                selection: selectedChip,
                titleProvider: \.title,
                isEdgeMinimized: headerScroll.isWheelEdgeMinimized,
                bottomInset: appState.settings.hideHomePublishButton ? 12 : 70,
                onSelect: { chip in
                    pagerAligner.clear()
                    activeTabID = chip.id
                },
                onReselect: { chip in
                    withAnimation(.snappy) {
                        proxy.scrollTo("product-top-\(chip.id)", anchor: .top)
                    }
                },
                onExpandFromEdge: {
                    headerScroll.expandWheel()
                },
                onMinimizeToEdge: {
                    headerScroll.minimizeWheel()
                }
            )
            .c001PageBackground()
            .navigationTitle(product?.title.isEmpty == false ? product!.title : (initialTitle ?? ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let product, showCollapsedNavToolbar {
                    let line1 = [
                        product.score.isEmpty ? nil : "评分 \(product.score)",
                        product.priceText.isEmpty ? nil : product.priceText
                    ].compactMap { $0 }.joined(separator: " · ")
                    let line2 = "\(Formatting.count(product.followNum)) 关注"
                        + (product.feedNum > 0 ? " · \(Formatting.count(product.feedNum)) 讨论" : "")
                    CollapsedNavEntityToolbar(
                        avatarURL: product.logo,
                        primaryLine: line1.isEmpty ? product.subtitle : line1,
                        secondaryLine: line2,
                        isFollowed: product.isFollowed,
                        showFollowButton: true,
                        isDisabled: isTogglingFollow,
                        fallbackSystemImage: "iphone",
                        onTapAvatar: {
                            withAnimation(.snappy) {
                                proxy.scrollTo("product-top-\(activeTabID)", anchor: .top)
                            }
                        },
                        onTapFollow: {
                            Task { await toggleFollow(product) }
                        }
                    )
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    let scopedTitle = product?.title.isEmpty == false ? product!.title : (initialTitle ?? "数码设备")
                    let scopedID = (product?.id.isEmpty == false ? product!.id : productID)
                    Button {
                        appState.push(.scopedSearch(
                            context: ScopedSearchContext(
                                kind: .product,
                                title: scopedTitle,
                                pageType: "product_phone",
                                pageParam: scopedID
                            ),
                            transitionID: nil
                        ))
                    } label: {
                        Label("搜索数码", systemImage: "magnifyingglass")
                    }
                    .accessibilityLabel("搜索数码")

                    if !currentSortOptions.isEmpty {
                        let chip = selectedChip
                        let options = currentSortOptions
                        let selectedID = selectedSortOption(for: chip.id)?.id ?? options[0].id
                        Menu {
                            ForEach(options) { opt in
                                Button {
                                    selectedSortIDByTab[chip.id] = opt.id
                                    Task { await reloadFeeds(for: chip.id, force: true) }
                                } label: {
                                    HStack {
                                        Text(opt.title)
                                        if opt.id == selectedID {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            Label("排序方式", systemImage: "arrow.up.arrow.down")
                        }
                        .accessibilityLabel("排序方式")
                    }
                }
            }
            .animation(.snappy(duration: 0.24), value: !currentSortOptions.isEmpty)
            .onChange(of: scrolledTabID) { _, newValue in
                guard !pagerAligner.shouldIgnoreScrolledChange(newValue) else { return }
                if let newValue, newValue != activeTabID {
                    activeTabID = newValue
                }
            }
            .onChange(of: activeTabID) { _, newValue in
                headerScroll.switchToTab(newValue)
                failedTabs.remove(newValue)
                if scrolledTabID != newValue, pagerAligner.pendingTabID == nil {
                    withAnimation(.snappy(duration: 0.24)) {
                        scrolledTabID = newValue
                    }
                }
                if didResolveProductTabs {
                    Task { await reloadFeeds(for: newValue, force: false) }
                }
            }
            .onAppear {
                if product == nil, let cached = appState.cachedProductDetail(id: productID) {
                    product = cached
                    if !cached.tabs.isEmpty {
                        apiTabs = cached.tabs
                        let choices = resolvedChoices(from: cached.tabs)
                        if let initialID = preferredInitialTabID(from: choices) {
                            activeTabID = initialID
                            scrolledTabID = initialID
                            pagerAligner.expectInitialTab(initialID, firstTabID: choices.first?.id)
                            headerScroll.activateInitialTab(initialID, replacingPlaceholder: true)
                        } else {
                            headerScroll.activateInitialTab(activeTabID, replacingPlaceholder: true)
                        }
                        didResolveProductTabs = true
                    }
                }
            }
            .task(id: productID) {
                if product == nil, let cached = appState.cachedProductDetail(id: productID) {
                    product = cached
                    if !cached.tabs.isEmpty { apiTabs = cached.tabs }
                }
                guard !hasInitialized || product == nil else {
                    headerScroll.activateInitialTab(activeTabID, replacingPlaceholder: true)
                    return
                }
                hasInitialized = true
                await reloadAll()
            }
            .sheet(isPresented: $showCompareSheet) {
                let variants = !productVariants.isEmpty ? productVariants : (product?.configVariants ?? [])
                ProductCompareSheet(
                    productTitle: product?.title ?? initialTitle ?? "机型对比",
                    variants: variants,
                    preloadedSectionsByID: variantSpecSectionsByID
                )
            }
        }
    }

    private func productFeedPage(for chip: ChoiceChip) -> some View {
        let rows = rowsByTab[chip.id] ?? []
        let isLoadingTab = loadingTabs.contains(chip.id)
        let hasLoaded = loadedTabs.contains(chip.id)
        let hasFailed = failedTabs.contains(chip.id)
        let isSpecsTab = isConfigTab(id: chip.id, title: chip.title)
        let isCurrentTab = (chip.id == selectedChip.id)

        let topInsetHeight = headerScroll.topSpacerHeight(hasHeader: true, hasStrip: false)

        return ScrollView {
            VStack(spacing: 0) {
                Color.clear
                    .frame(height: max(0, topInsetHeight))
                    .id("product-top-\(chip.id)")
                LazyVStack(alignment: .leading, spacing: 10) {
                    if isSpecsTab {
                        productSpecsSection()
                    } else if ((!hasLoaded && !hasFailed) || isLoadingTab) && rows.isEmpty {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                            .task(id: "\(chip.id)-\(isCurrentTab)-\(didResolveProductTabs)-\(isLoadingTab)") {
                                guard isCurrentTab,
                                      didResolveProductTabs,
                                      !loadedTabs.contains(chip.id),
                                      !loadingTabs.contains(chip.id),
                                      !failedTabs.contains(chip.id) else { return }
                                Task { await reloadFeeds(for: chip.id, force: false) }
                            }
                    } else if hasFailed && rows.isEmpty {
                        ContentUnavailableView {
                            Label("加载失败", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text("未能加载该分类内容")
                        } actions: {
                            Button("重试") {
                                Task { await reloadFeeds(for: chip.id, force: true) }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity, minHeight: 200)
                    } else if rows.isEmpty {
                        ContentUnavailableView("暂无该机型动态", systemImage: "iphone")
                            .frame(maxWidth: .infinity, minHeight: 200)
                    } else {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                            HomeRowRenderer(row: row)
                                .onAppear {
                                    ImagePipeline.shared.preheatRows(rows, from: idx)
                                    if idx >= rows.count - 8 { Task { await loadMore(for: chip.id) } }
                                }
                        }
                    }
                }
                .padding(.bottom, 16)
            }
            .background {
                ActiveContentScrollViewBinder(isActive: isCurrentTab)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .onScrollGeometryChange(for: VerticalScrollMetrics.self) { geo in
            VerticalScrollMetrics(geometry: geo)
        } action: { _, metrics in
            headerScroll.recordScrollMetrics(metrics, for: chip.id)
        }
        .task(id: "\(chip.id)-\(isCurrentTab)-\(didResolveProductTabs)") {
            guard isCurrentTab,
                  didResolveProductTabs,
                  !loadedTabs.contains(chip.id),
                  !loadingTabs.contains(chip.id),
                  !failedTabs.contains(chip.id) else { return }
            Task { await reloadFeeds(for: chip.id, force: false) }
        }
        .refreshable {
            await reloadAll()
        }
    }

    private func productHeaderCard(_ product: ProductItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                RemoteImageView(url: product.logo, maxPixelSize: 180)
                    .frame(width: 60, height: 60)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }
                VStack(alignment: .leading, spacing: 4) {
                    Text(product.title).font(.headline)
                    let stats = [
                        product.score.isEmpty ? nil : "评分 \(product.score)",
                        "\(Formatting.count(product.followNum)) 关注",
                        product.feedNum > 0 ? "\(Formatting.count(product.feedNum)) 讨论" : nil
                    ].compactMap { $0 }.joined(separator: " · ")
                    Text(stats)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !product.priceText.isEmpty || !product.releaseTime.isEmpty {
                        let meta = [product.priceText, product.releaseTime].filter { !$0.isEmpty }.joined(separator: " · ")
                        Text(meta)
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                    }
                }
                Spacer(minLength: 8)
                Button(product.isFollowed ? "已关注" : "关注") {
                    Task { await toggleFollow(product) }
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .foregroundStyle(product.isFollowed ? Color.primary : Color.white)
                .background(product.isFollowed ? Color(uiColor: .tertiarySystemFill) : Color.accentColor, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(
                            product.isFollowed ? Color(uiColor: .separator).opacity(0.45) : Color.white.opacity(0.28),
                            lineWidth: 0.8
                        )
                }
                .buttonStyle(.plain)
                .disabled(isTogglingFollow)
            }

            if !product.specTags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(product.specTags, id: \.self) { tagText in
                            Text(tagText)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color(.tertiarySystemFill), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .scrollEdgeEffectHidden(true)
            }

            if !product.ratingDimensions.isEmpty {
                VStack(spacing: 5) {
                    ForEach(product.ratingDimensions.prefix(4)) { dim in
                        HStack(spacing: 8) {
                            Text(dim.name)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .frame(width: 56, alignment: .leading)
                                .lineLimit(1)
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.primary.opacity(0.08))
                                    Capsule()
                                        .fill(Color.orange)
                                        .frame(width: max(4, geo.size.width * min(1.0, max(0, dim.score / 10.0))))
                                }
                            }
                            .frame(height: 5)
                            Text(String(format: "%.1f", dim.score))
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .frame(width: 26, alignment: .trailing)
                        }
                    }
                }
            }

            if !product.recommendReason.isEmpty {
                Text(product.recommendReason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !product.description.isEmpty {
                Text(FeedHTMLParser.plainText(product.description))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .padding(16)
        .c001CardStyle(cornerRadius: 22)
        .padding(.horizontal, 12)
    }

    @ViewBuilder
    private func productSpecsSection() -> some View {
        let variants = !productVariants.isEmpty ? productVariants : (product?.configVariants ?? [])
        let activeVariant = variants.first { $0.id == selectedVariantID } ?? variants.first
        let generalSpecs = !productSpecs.isEmpty ? productSpecs : (product?.specEntries ?? [])
        let activeSections = activeVariant.flatMap { variantSpecSectionsByID[$0.id] } ?? []
        let isLoadingActiveVariant = activeVariant.map { loadingVariantSpecIDs.contains($0.id) } ?? false

        if isLoadingSpecs && variants.isEmpty && generalSpecs.isEmpty {
            ProgressView("正在加载版本配置与参数…")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
        } else if variants.isEmpty && generalSpecs.isEmpty {
            ContentUnavailableView("暂无公开参数与版本配置", systemImage: "cpu")
                .frame(maxWidth: .infinity, minHeight: 200)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if !variants.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("版本配置")
                                .font(.headline)
                            Spacer()
                            if variants.count >= 2 {
                                Button {
                                    showCompareSheet = true
                                } label: {
                                    Label("多版本参数对比", systemImage: "rectangle.split.2x1")
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                                        .foregroundStyle(Color.accentColor)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(variants) { variant in
                                    let isSelected = activeVariant?.id == variant.id
                                    Button {
                                        withAnimation(.snappy(duration: 0.2)) {
                                            selectedVariantID = variant.id
                                        }
                                        Task { await loadVariantSpecsIfNeeded(variant.id) }
                                    } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(variant.title)
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                            if !variant.priceText.isEmpty {
                                                Text(variant.priceText)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(
                                            isSelected ? Color.accentColor.opacity(0.16) : Color(.tertiarySystemGroupedBackground),
                                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        )
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .strokeBorder(isSelected ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: 1)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        if let activeVariant {
                            VStack(alignment: .leading, spacing: 6) {
                                if !activeVariant.priceText.isEmpty {
                                    specRow(label: "参考价格", value: activeVariant.priceText)
                                }
                                if !activeVariant.releaseTime.isEmpty {
                                    specRow(label: "发布日期", value: activeVariant.releaseTime)
                                }
                                if !activeVariant.keywords.isEmpty {
                                    specRow(label: "配置要点", value: activeVariant.keywords)
                                }
                                if !activeVariant.description.isEmpty {
                                    specRow(label: "版本说明", value: FeedHTMLParser.plainText(activeVariant.description))
                                }
                                ForEach(activeVariant.specs) { item in
                                    specRow(label: item.label, value: item.value)
                                }
                            }
                            .padding(.top, 4)
                            .task(id: activeVariant.id) {
                                await loadVariantSpecsIfNeeded(activeVariant.id)
                            }
                        }
                    }
                    .padding(14)
                    .c001CardStyle(cornerRadius: 22)
                    .padding(.horizontal, 12)

                    if isLoadingActiveVariant && activeSections.isEmpty {
                        ProgressView("正在加载该版本详细参数…")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 20)
                    }

                    ForEach(activeSections) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section.title)
                                .font(.headline)

                            ForEach(Array(section.items.enumerated()), id: \.element.id) { idx, entry in
                                let showGroup = !entry.group.isEmpty && (idx == 0 || section.items[idx - 1].group != entry.group)
                                if showGroup {
                                    Text(entry.group)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.top, idx == 0 ? 0 : 6)
                                }
                                specRow(label: entry.label, value: entry.value)
                            }
                        }
                        .padding(14)
                        .c001CardStyle(cornerRadius: 22)
                        .padding(.horizontal, 12)
                    }
                }

                if !generalSpecs.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("详细规格")
                            .font(.headline)
                        ForEach(generalSpecs) { entry in
                            specRow(label: entry.label, value: entry.value)
                        }
                    }
                    .padding(14)
                    .c001CardStyle(cornerRadius: 22)
                    .padding(.horizontal, 12)
                }
            }
        }
    }

    private func specRow(label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 88, alignment: .leading)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 3)
    }

    private func reloadAll() async {
        isLoadingHeader = true
        var detail = try? await API.productDetail(id: productID)
        if var fetched = detail {
            if !fetched.isFollowed && (product?.isFollowed == true || appState.isEntityKnownFollowed(kind: "product", keys: [productID, fetched.id, fetched.title])) {
                fetched.isFollowed = true
            }
            appState.cacheProductDetail(fetched)
            detail = appState.cachedProductDetail(id: fetched.id) ?? fetched
        }
        withAnimation(.smooth(duration: 0.24)) {
            if let detail {
                product = detail
            }
            isLoadingHeader = false
        }
        if let detail {
            if !detail.configVariants.isEmpty {
                productVariants = detail.configVariants
                if selectedVariantID.isEmpty, let firstVar = detail.configVariants.first?.id {
                    selectedVariantID = firstVar
                }
            }
            if !detail.specEntries.isEmpty {
                productSpecs = detail.specEntries
            }
            if !detail.tabs.isEmpty {
                apiTabs = detail.tabs
            }
        }
        let resolved = resolvedChoices(from: apiTabs)
        let targetID = preferredInitialTabID(from: resolved)
        if let targetID {
            let needsAlign = !didResolveProductTabs || activeTabID != targetID
            if needsAlign {
                pagerAligner.expectInitialTab(targetID, firstTabID: resolved.first?.id)
                activeTabID = targetID
                scrolledTabID = targetID
            }
        }
        didResolveProductTabs = true
        headerScroll.activateInitialTab(activeTabID, replacingPlaceholder: true)
        if !loadedTabs.contains(activeTabID) && !loadingTabs.contains(activeTabID) {
            await reloadFeeds(for: activeTabID, force: false)
        }
    }

    private func touchProductTab(_ id: String) {
        recentProductTabOrder.removeAll { $0 == id }
        recentProductTabOrder.append(id)
        while recentProductTabOrder.count > 8 {
            let evicted = recentProductTabOrder.removeFirst()
            guard evicted != id, evicted != activeTabID, evicted != "__specs__" else { continue }
            rowsByTab.removeValue(forKey: evicted)
            loadedTabs.remove(evicted)
            pageByTab.removeValue(forKey: evicted)
            hasMoreByTab.removeValue(forKey: evicted)
            headerScroll.evictTab(evicted)
        }
    }

    private func reloadFeeds(for tabID: String, force: Bool) async {
        touchProductTab(tabID)
        if !force && (loadedTabs.contains(tabID) || loadingTabs.contains(tabID)) { return }
        let chipTitle = activeChips.first(where: { $0.id == tabID })?.title ?? ""
        if isConfigTab(id: tabID, title: chipTitle) {
            isLoadingSpecs = true
            let variants = !productVariants.isEmpty ? productVariants : (product?.configVariants ?? [])
            if variants.isEmpty || productSpecs.isEmpty {
                let result = await API.productConfig(productID: productID, tabURL: tabID == "__specs__" ? nil : tabID)
                if productVariants.isEmpty && !result.variants.isEmpty {
                    productVariants = result.variants
                    if selectedVariantID.isEmpty, let firstID = result.variants.first?.id {
                        selectedVariantID = firstID
                    }
                }
                if !result.specs.isEmpty {
                    var merged = productSpecs
                    for s in result.specs where !merged.contains(where: { $0.label == s.label }) {
                        merged.append(s)
                    }
                    productSpecs = merged
                }
            }
            let targetVariantID = !selectedVariantID.isEmpty ? selectedVariantID : (productVariants.first?.id ?? "")
            if !targetVariantID.isEmpty {
                await loadVariantSpecsIfNeeded(targetVariantID)
            }
            isLoadingSpecs = false
            loadedTabs.insert(tabID)
            hasMoreByTab[tabID] = false
            return
        }

        failedTabs.remove(tabID)
        loadingTabs.insert(tabID)
        defer {
            loadingTabs.remove(tabID)
        }
        pageByTab[tabID] = 1
        hasMoreByTab[tabID] = true
        let chosenSort = selectedSortOption(for: tabID)
        let tabURL: String? = (apiTabs.isEmpty || tabID == "all_product_feeds") ? nil : tabID
        let sort = chosenSort?.id ?? "lastupdate_desc"
        do {
            let fetched: [HomeFeedRow]
            if let chosenSort, !chosenSort.url.isEmpty {
                fetched = try await API.linkFeed(link: chosenSort.url, page: 1)
            } else {
                fetched = try await API.productFeeds(
                    productID: productID,
                    title: product?.title ?? "",
                    tabURL: tabURL,
                    listType: sort,
                    page: 1
                )
            }
            let extracted = SortBarExtractor.extract(from: fetched)
            if !extracted.options.isEmpty {
                sortOptionsByTab[tabID] = extracted.options
                if selectedSortIDByTab[tabID] == nil,
                   !extracted.selectedTitle.isEmpty,
                   let matched = extracted.options.first(where: { $0.title == extracted.selectedTitle }) {
                    selectedSortIDByTab[tabID] = matched.id
                }
            }
            withAnimation(.smooth(duration: 0.24)) {
                rowsByTab[tabID] = extracted.filteredRows
                loadedTabs.insert(tabID)
            }
            hasMoreByTab[tabID] = !extracted.filteredRows.isEmpty
        } catch {
            if !(error is CancellationError) {
                failedTabs.insert(tabID)
                _ = await appState.handleAPIError(error)
            }
        }
    }

    private func loadMore(for tabID: String) async {
        let chipTitle = activeChips.first(where: { $0.id == tabID })?.title ?? ""
        guard !isConfigTab(id: tabID, title: chipTitle) else { return }
        guard hasMoreByTab[tabID] != false,
              !loadingTabs.contains(tabID),
              !loadingMoreTabs.contains(tabID) else { return }
        loadingMoreTabs.insert(tabID)
        defer { loadingMoreTabs.remove(tabID) }
        let next = (pageByTab[tabID] ?? 1) + 1
        let chosenSort = selectedSortOption(for: tabID)
        let tabURL: String? = (apiTabs.isEmpty || tabID == "all_product_feeds") ? nil : tabID
        let sort = chosenSort?.id ?? "lastupdate_desc"
        let fetched: [HomeFeedRow]?
        if let chosenSort, !chosenSort.url.isEmpty {
            fetched = try? await API.linkFeed(link: chosenSort.url, page: next)
        } else {
            fetched = try? await API.productFeeds(
                productID: productID,
                title: product?.title ?? "",
                tabURL: tabURL,
                listType: sort,
                page: next
            )
        }
        if let fetched {
            let cleaned = SortBarExtractor.extract(from: fetched).filteredRows
            let current = rowsByTab[tabID] ?? []
            var seen = Set(current.map(\.id))
            let unique = cleaned.filter { seen.insert($0.id).inserted }
            rowsByTab[tabID] = current + unique
            hasMoreByTab[tabID] = !unique.isEmpty
            if unique.isEmpty {
                appState.showToast("没有更多内容了")
            } else {
                pageByTab[tabID] = next
            }
        }
    }

    private func loadVariantSpecsIfNeeded(_ variantID: String) async {
        guard !variantID.isEmpty,
              !variantID.hasPrefix("cfg-"),
              variantSpecSectionsByID[variantID] == nil,
              !loadingVariantSpecIDs.contains(variantID) else {
            return
        }
        loadingVariantSpecIDs.insert(variantID)
        defer { loadingVariantSpecIDs.remove(variantID) }
        let fetched = await API.productConfigInfo(configID: variantID)
        variantSpecSectionsByID[variantID] = fetched
    }

    private func toggleFollow(_ current: ProductItem) async {
        guard appState.accounts.isLoggedIn else { appState.showLoginSheet = true; return }
        guard !isTogglingFollow else { return }
        isTogglingFollow = true
        defer { isTogglingFollow = false }
        let next = !current.isFollowed
        let prevCount = current.followNum
        product?.isFollowed = next
        if next {
            product?.followNum += 1
        } else if (product?.followNum ?? 0) > 0 {
            product?.followNum -= 1
        }
        do {
            try await API.followProduct(id: current.id, follow: next)
            if let updated = product {
                appState.cacheProductDetail(updated, explicitFollowChange: true)
            }
            appState.showToast(next ? "已关注机型" : "已取消关注")
        } catch {
            let msg = error.localizedDescription
            if next && (msg.contains("已经关注") || msg.contains("不能重复") || msg.contains("已关注")) {
                product?.isFollowed = true
                product?.followNum = prevCount
                if let updated = product {
                    appState.cacheProductDetail(updated, explicitFollowChange: true)
                }
                appState.showToast("已关注机型")
            } else if !next && (msg.contains("未关注") || msg.contains("还没有关注")) {
                product?.isFollowed = false
                product?.followNum = prevCount
                if let updated = product {
                    appState.cacheProductDetail(updated, explicitFollowChange: true)
                }
            } else {
                product?.isFollowed = !next
                product?.followNum = prevCount
                _ = await appState.handleAPIError(error)
            }
        }
    }
}

// MARK: - App Detail

public struct AppDetailView: View {
    public let appID: String
    public let initialTitle: String?

    @Environment(AppState.self) private var appState
    @Environment(\.zoomNamespace) private var zoomNamespace
    @State private var transitionSeed = UUID().uuidString
    @State private var app: AppItem?
    @State private var comments: [HomeFeedRow] = []
    @State private var sortMode = "lastupdate_desc"
    @State private var hasLoaded = false
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var isTogglingFollow = false
    @State private var showCollapsedNavToolbar = false
    @State private var page = 1
    @State private var hasMore = true

    public init(appID: String, initialTitle: String? = nil) {
        self.appID = appID
        self.initialTitle = initialTitle
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 0).id("app-top")
                    LazyVStack(alignment: .leading, spacing: 10) {
                    if let app {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 12) {
                                RemoteImageView(url: app.logo, maxPixelSize: 200)
                                    .frame(width: 64, height: 64)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(app.title).font(.title3.weight(.semibold))
                                    let metaParts = [app.version, app.size, app.developer].filter { !$0.isEmpty }
                                    if !metaParts.isEmpty {
                                        Text(metaParts.joined(separator: " · "))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    HStack(spacing: 8) {
                                        if !app.score.isEmpty {
                                            Label("\(app.score) 分", systemImage: "star.fill")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.orange)
                                        }
                                        let followLabel = app.followNum > 0
                                            ? "\(Formatting.count(app.followNum)) 关注"
                                            : (!app.followCount.isEmpty ? "\(app.followCount) 关注" : "")
                                        if !followLabel.isEmpty {
                                            Text(followLabel)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                Spacer(minLength: 8)
                                Button(app.isFollowed ? "已关注" : "关注") {
                                    Task { await toggleFollow(app) }
                                }
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .foregroundStyle(app.isFollowed ? Color.primary : Color.white)
                                .background(
                                    app.isFollowed ? Color(uiColor: .tertiarySystemFill) : Color.accentColor,
                                    in: Capsule()
                                )
                                .overlay {
                                    Capsule()
                                        .strokeBorder(
                                            app.isFollowed
                                                ? Color(uiColor: .separator).opacity(0.45)
                                                : Color.white.opacity(0.28),
                                            lineWidth: 0.8
                                        )
                                }
                                .buttonStyle(.plain)
                                .disabled(isTogglingFollow)
                            }

                            if !app.screenshots.isEmpty {
                                let shotPrefix = "appshots-\(transitionSeed)"
                                let shotMedia = app.screenshots.map { FeedMedia(sourceUrl: $0) }
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 10) {
                                        ForEach(Array(app.screenshots.enumerated()), id: \.offset) { idx, url in
                                            Button {
                                                appState.openMedia(shotMedia, at: idx, sourcePrefix: shotPrefix)
                                            } label: {
                                                RemoteImageView(url: url, maxPixelSize: 540)
                                                    .frame(width: 140, height: 240)
                                                    .clipped()
                                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                                    .overlay {
                                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                            .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                                                    }
                                                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                                    .applyZoomSource(id: "\(shotPrefix)-\(idx)", in: zoomNamespace, cornerRadius: 14)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }

                            if !app.description.isEmpty {
                                Text(FeedHTMLParser.plainText(app.description))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(14)
                        .c001CardStyle(cornerRadius: 22)
                        .padding(.horizontal, 12)
                    }

                    if (!hasLoaded || isLoading) && comments.isEmpty {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                    } else if comments.isEmpty {
                        ContentUnavailableView("暂无应用评价", systemImage: "bubble.right")
                            .frame(maxWidth: .infinity, minHeight: 160)
                    } else {
                        ForEach(Array(comments.enumerated()), id: \.element.id) { idx, row in
                            HomeRowRenderer(row: row)
                                .onAppear {
                                    if idx >= comments.count - 8 { Task { await loadMore() } }
                                }
                        }
                    }
                }
                    .padding(.top, 8)
                    .padding(.bottom, 12)
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top
            } action: { _, offset in
                if !showCollapsedNavToolbar && offset > 60 {
                    showCollapsedNavToolbar = true
                } else if showCollapsedNavToolbar && offset < 36 {
                    showCollapsedNavToolbar = false
                }
            }
            .refreshable {
                await reload()
            }
            .scrollClipDisabled()
            .c001PageBackground()
            .navigationTitle(app?.title.isEmpty == false ? app!.title : (initialTitle ?? ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let app, showCollapsedNavToolbar {
                    let primaryText = !app.score.isEmpty ? "\(app.score) 分" : (app.version.isEmpty ? app.title : app.version)
                    let secondaryText = app.followNum > 0
                        ? "\(Formatting.count(app.followNum)) 关注"
                        : (!app.downloadCount.isEmpty ? "\(app.downloadCount) 下载" : "应用")
                    CollapsedNavEntityToolbar(
                        avatarURL: app.logo,
                        primaryLine: primaryText,
                        secondaryLine: secondaryText,
                        isFollowed: app.isFollowed,
                        showFollowButton: true,
                        isDisabled: isTogglingFollow,
                        fallbackSystemImage: "app.fill",
                        onTapAvatar: {
                            withAnimation(.snappy) { proxy.scrollTo("app-top", anchor: .top) }
                        },
                        onTapFollow: {
                            Task { await toggleFollow(app) }
                        }
                    )
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    let scopedTitle = app?.title.isEmpty == false ? app!.title : (initialTitle ?? "应用")
                    let scopedID = (app?.id.isEmpty == false ? app!.id : appID)
                    Button {
                        appState.push(.scopedSearch(
                            context: ScopedSearchContext(
                                kind: .app,
                                title: scopedTitle,
                                pageType: "apk",
                                pageParam: scopedID
                            ),
                            transitionID: nil
                        ))
                    } label: {
                        Label("搜索应用", systemImage: "magnifyingglass")
                    }
                    .accessibilityLabel("搜索应用")

                    let sortOptions: [(id: String, title: String)] = [
                        ("lastupdate_desc", "最近回复"),
                        ("dateline_desc", "最新发布"),
                        ("popular", "热度排序")
                    ]
                    Menu {
                        ForEach(sortOptions, id: \.id) { opt in
                            Button {
                                if sortMode != opt.id {
                                    sortMode = opt.id
                                    Task { await reloadComments() }
                                }
                            } label: {
                                HStack {
                                    Text(opt.title)
                                    if sortMode == opt.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Label("排序方式", systemImage: "arrow.up.arrow.down")
                    }
                    .accessibilityLabel("排序方式")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !appState.settings.hideHomePublishButton {
                    FloatingPublishButton(accessibilityLabel: "发布应用评价") {
                        if appState.accounts.isLoggedIn {
                            let currentApp = app ?? appState.cachedAppDetail(id: appID)
                            appState.composeMode = .contextualFeed(
                                ComposeContextResolver.forApp(
                                    appID: effectiveCommentAppID,
                                    initialTitle: initialTitle,
                                    app: currentApp
                                )
                            )
                        } else {
                            appState.showLoginSheet = true
                        }
                    }
                    .padding(.trailing, 16)
                    .padding(.bottom, 12)
                }
            }
            .onAppear {
                if app == nil, let cached = appState.cachedAppDetail(id: appID) {
                    app = cached
                }
            }
            .animation(.easeInOut(duration: 0.18), value: showCollapsedNavToolbar)
            .task(id: appID) {
                if app == nil, let cached = appState.cachedAppDetail(id: appID) {
                    app = cached
                }
                await reload()
            }
        }
    }

    private var effectiveCommentAppID: String {
        if let id = app?.id, !id.isEmpty, id != "0" {
            return id
        }
        return appID
    }

    private func reload() async {
        isLoading = true
        defer {
            isLoading = false
            hasLoaded = true
        }
        page = 1
        var loadedApp = try? await API.appDetail(id: appID)
        if var fetched = loadedApp {
            if !fetched.isFollowed && (app?.isFollowed == true || appState.isEntityKnownFollowed(kind: "app", keys: [appID, fetched.id, fetched.packageName, fetched.title])) {
                fetched.isFollowed = true
            }
            appState.cacheAppDetail(fetched)
            loadedApp = appState.cachedAppDetail(id: fetched.id) ?? fetched
        }
        let targetCommentID = (loadedApp?.id.isEmpty == false && loadedApp?.id != "0") ? loadedApp!.id : effectiveCommentAppID
        let loadedComments = (try? await API.appComments(id: targetCommentID, page: 1, listType: sortMode)) ?? []
        withAnimation(.smooth(duration: 0.24)) {
            if let loadedApp { app = loadedApp }
            comments = loadedComments
        }
        hasMore = !comments.isEmpty
    }

    private func reloadComments() async {
        isLoading = true
        defer {
            isLoading = false
            hasLoaded = true
        }
        page = 1
        hasMore = true
        let targetID = effectiveCommentAppID
        do {
            let fetched = try await API.appComments(id: targetID, page: 1, listType: sortMode)
            withAnimation(.snappy(duration: 0.22)) {
                comments = fetched
            }
            hasMore = !fetched.isEmpty
        } catch {
            _ = await appState.handleAPIError(error)
        }
    }

    private func loadMore() async {
        guard hasMore, !isLoading, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let next = page + 1
        let targetID = effectiveCommentAppID
        if let fetched = try? await API.appComments(id: targetID, page: next, listType: sortMode) {
            var seen = Set(comments.map(\.id))
            let unique = fetched.filter { seen.insert($0.id).inserted }
            comments.append(contentsOf: unique)
            hasMore = !unique.isEmpty
            if hasMore { page = next }
        }
    }

    private func toggleFollow(_ current: AppItem) async {
        guard appState.accounts.isLoggedIn else { appState.showLoginSheet = true; return }
        guard !isTogglingFollow else { return }
        isTogglingFollow = true
        defer { isTogglingFollow = false }
        let next = !current.isFollowed
        let prevCount = current.followNum
        let targetID = (!current.id.isEmpty && current.id != "0") ? current.id : appID
        withAnimation(.snappy(duration: 0.2)) {
            app?.isFollowed = next
            if next {
                app?.followNum += 1
            } else if (app?.followNum ?? 0) > 0 {
                app?.followNum -= 1
            }
        }
        do {
            try await API.followApp(id: targetID, follow: next)
            if let updated = app {
                appState.cacheAppDetail(updated, explicitFollowChange: true)
            }
            appState.showToast(next ? "已关注应用" : "已取消关注")
        } catch {
            let msg = error.localizedDescription
            if next && (msg.contains("已经关注") || msg.contains("不能重复") || msg.contains("已关注")) {
                withAnimation(.snappy(duration: 0.2)) {
                    app?.isFollowed = true
                    app?.followNum = prevCount
                }
                if let updated = app {
                    appState.cacheAppDetail(updated, explicitFollowChange: true)
                }
                appState.showToast("已关注应用")
            } else if !next && (msg.contains("未关注") || msg.contains("还没有关注")) {
                withAnimation(.snappy(duration: 0.2)) {
                    app?.isFollowed = false
                    app?.followNum = prevCount
                }
                if let updated = app {
                    appState.cacheAppDetail(updated, explicitFollowChange: true)
                }
            } else {
                withAnimation(.snappy(duration: 0.2)) {
                    app?.isFollowed = !next
                    app?.followNum = prevCount
                }
                _ = await appState.handleAPIError(error)
            }
        }
    }
}

// MARK: - Dyh (看看号)

public struct DyhDetailView: View {
    public let dyhID: String
    public let initialTitle: String?

    @Environment(AppState.self) private var appState
    @State private var dyh: DyhItem?
    @State private var rows: [HomeFeedRow] = []
    @State private var hasLoaded = false
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var isTogglingFollow = false
    @State private var showCollapsedNavToolbar = false
    @State private var page = 1
    @State private var hasMore = true

    public init(dyhID: String, initialTitle: String? = nil) {
        self.dyhID = dyhID
        self.initialTitle = initialTitle
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 0).id("dyh-top")
                    LazyVStack(alignment: .leading, spacing: 10) {
                    if let dyh {
                        HStack(spacing: 12) {
                            RemoteImageView(url: dyh.logo, maxPixelSize: 180)
                                .frame(width: 56, height: 56)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(dyh.title).font(.headline)
                                Text(dyh.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            Button(dyh.isFollowed ? "已订阅" : "订阅") {
                                Task { await toggleFollow(dyh) }
                            }
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .foregroundStyle(dyh.isFollowed ? Color.primary : Color.white)
                            .background(dyh.isFollowed ? Color(uiColor: .tertiarySystemFill) : Color.accentColor, in: Capsule())
                            .overlay {
                                Capsule()
                                    .strokeBorder(
                                        dyh.isFollowed ? Color(uiColor: .separator).opacity(0.45) : Color.white.opacity(0.28),
                                        lineWidth: 0.8
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(isTogglingFollow)
                        }
                        .padding(14)
                        .c001CardStyle(cornerRadius: 22)
                        .padding(.horizontal, 12)
                    }

                    if (!hasLoaded || isLoading) && rows.isEmpty {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                    } else if rows.isEmpty {
                        ContentUnavailableView("暂无看看号文章", systemImage: "newspaper")
                            .frame(maxWidth: .infinity, minHeight: 200)
                    } else {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                            HomeRowRenderer(row: row)
                                .onAppear {
                                    ImagePipeline.shared.preheatRows(rows, from: idx)
                                    if idx >= rows.count - 8 { Task { await loadMore() } }
                                }
                        }
                    }
                }
                    .padding(.top, 8)
                    .padding(.bottom, 12)
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top
            } action: { _, offset in
                if !showCollapsedNavToolbar && offset > 60 {
                    showCollapsedNavToolbar = true
                } else if showCollapsedNavToolbar && offset < 36 {
                    showCollapsedNavToolbar = false
                }
            }
            .refreshable {
                await reload()
            }
            .scrollClipDisabled()
            .c001PageBackground()
            .navigationTitle(dyh?.title.isEmpty == false ? dyh!.title : (initialTitle ?? ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let dyh, showCollapsedNavToolbar {
                    CollapsedNavEntityToolbar(
                        avatarURL: dyh.logo,
                        primaryLine: "\(Formatting.count(dyh.followNum)) 订阅",
                        secondaryLine: dyh.likeNum > 0 ? "\(Formatting.count(dyh.likeNum)) 获赞" : "看看号",
                        isFollowed: dyh.isFollowed,
                        showFollowButton: true,
                        isDisabled: isTogglingFollow,
                        fallbackSystemImage: "newspaper.fill",
                        onTapAvatar: {
                            withAnimation(.snappy) { proxy.scrollTo("dyh-top", anchor: .top) }
                        },
                        onTapFollow: {
                            Task { await toggleFollow(dyh) }
                        }
                    )
                }

                ToolbarItem(placement: .topBarTrailing) {
                    let scopedTitle = dyh?.title.isEmpty == false ? dyh!.title : (initialTitle ?? "")
                    let scopedParam = !scopedTitle.isEmpty ? scopedTitle : dyhID
                    Button {
                        appState.push(.scopedSearch(
                            context: ScopedSearchContext(
                                kind: .dyh,
                                title: scopedTitle.isEmpty ? "看看号" : scopedTitle,
                                pageType: "tag",
                                pageParam: scopedParam
                            ),
                            transitionID: nil
                        ))
                    } label: {
                        Label("搜索看看号", systemImage: "magnifyingglass")
                    }
                    .accessibilityLabel("搜索看看号")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !appState.settings.hideHomePublishButton {
                    FloatingPublishButton(accessibilityLabel: "发布到看看号") {
                        if appState.accounts.isLoggedIn {
                            let currentDyh = dyh ?? appState.cachedDyhDetail(id: dyhID)
                            appState.composeMode = .contextualFeed(
                                ComposeContextResolver.forDyh(
                                    dyhID: dyhID,
                                    initialTitle: initialTitle,
                                    dyh: currentDyh
                                )
                            )
                        } else {
                            appState.showLoginSheet = true
                        }
                    }
                    .padding(.trailing, 16)
                    .padding(.bottom, 12)
                }
            }
            .onAppear {
                if dyh == nil, let cached = appState.cachedDyhDetail(id: dyhID) {
                    dyh = cached
                }
            }
            .animation(.easeInOut(duration: 0.18), value: showCollapsedNavToolbar)
            .task(id: dyhID) {
                if dyh == nil, let cached = appState.cachedDyhDetail(id: dyhID) {
                    dyh = cached
                }
                await reload()
            }
        }
    }

    private func reload() async {
        isLoading = true
        defer {
            isLoading = false
            hasLoaded = true
        }
        page = 1
        async let detailTask = try? API.dyhDetail(id: dyhID)
        async let rowsTask = (try? API.dyhArticles(id: dyhID, page: 1)) ?? []
        var loadedDyh = await detailTask
        let loadedRows = await rowsTask
        if var fetched = loadedDyh {
            if !fetched.isFollowed && (dyh?.isFollowed == true || appState.isEntityKnownFollowed(kind: "dyh", keys: [dyhID, fetched.id, fetched.title])) {
                fetched.isFollowed = true
            }
            appState.cacheDyhDetail(fetched)
            loadedDyh = appState.cachedDyhDetail(id: fetched.id) ?? fetched
        }
        withAnimation(.smooth(duration: 0.24)) {
            if let loadedDyh { dyh = loadedDyh }
            rows = loadedRows
        }
        hasMore = !rows.isEmpty
    }

    private func loadMore() async {
        guard hasMore, !isLoading, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let next = page + 1
        if let fetched = try? await API.dyhArticles(id: dyhID, page: next) {
            var seen = Set(rows.map(\.id))
            let unique = fetched.filter { seen.insert($0.id).inserted }
            rows.append(contentsOf: unique)
            hasMore = !unique.isEmpty
            if hasMore { page = next }
        }
    }

    private func toggleFollow(_ current: DyhItem) async {
        guard appState.accounts.isLoggedIn else { appState.showLoginSheet = true; return }
        guard !isTogglingFollow else { return }
        isTogglingFollow = true
        defer { isTogglingFollow = false }
        let next = !current.isFollowed
        let targetID = (!current.id.isEmpty && current.id != "0") ? current.id : dyhID
        withAnimation(.snappy(duration: 0.2)) {
            dyh?.isFollowed = next
            if next {
                dyh?.followNum += 1
            } else if (dyh?.followNum ?? 0) > 0 {
                dyh?.followNum -= 1
            }
        }
        do {
            try await API.followDyh(id: targetID, follow: next)
            if let updated = dyh {
                appState.cacheDyhDetail(updated, explicitFollowChange: true)
            }
            appState.showToast(next ? "已订阅" : "已取消订阅")
        } catch {
            let msg = error.localizedDescription
            if next && (msg.contains("已经关注") || msg.contains("不能重复") || msg.contains("已关注") || msg.contains("已订阅")) {
                withAnimation(.snappy(duration: 0.2)) {
                    dyh?.isFollowed = true
                }
                if let updated = dyh {
                    appState.cacheDyhDetail(updated, explicitFollowChange: true)
                }
                appState.showToast("已订阅")
            } else if !next && (msg.contains("未关注") || msg.contains("还没有关注") || msg.contains("未订阅")) {
                withAnimation(.snappy(duration: 0.2)) {
                    dyh?.isFollowed = false
                }
                if let updated = dyh {
                    appState.cacheDyhDetail(updated, explicitFollowChange: true)
                }
            } else {
                withAnimation(.snappy(duration: 0.2)) {
                    dyh?.isFollowed = !next
                    if next, (dyh?.followNum ?? 0) > 0 {
                        dyh?.followNum -= 1
                    } else if !next {
                        dyh?.followNum += 1
                    }
                }
                _ = await appState.handleAPIError(error)
            }
        }
    }
}

// MARK: - Collection (收藏夹)

private enum CollectionFilterTab: String, CaseIterable, Identifiable, Hashable {
    case all = "全部"
    case feed = "动态"
    case article = "图文"
    case question = "提问"
    case answer = "回答"
    case video = "视频"
    case comment = "评论"
    case rating = "点评"
    case goods = "好物"
    case ershou = "二手"
    case apk = "应用"
    case discovery = "发现"
    case coolpic = "酷图"

    var id: String { rawValue }

    var apiType: String {
        switch self {
        case .all: return ""
        case .feed: return "feed"
        case .article: return "feedArticle"
        case .question: return "question"
        case .answer: return "answer"
        case .video: return "video"
        case .comment: return "comment"
        case .rating: return "rating"
        case .goods: return "goods"
        case .ershou: return "ershou"
        case .apk: return "apk"
        case .discovery: return "discovery"
        case .coolpic: return "picture"
        }
    }

    func matches(_ feed: FeedItem) -> Bool {
        let fType = feed.feedType.lowercased()
        switch self {
        case .all:
            return true
        case .article:
            return feed.kind == .feedArticle || fType == "feedarticle" || feed.feedTypeName.contains("图文")
        case .question:
            return (feed.kind == .question || fType == "question" || feed.questionAnswerNum > 0 || feed.feedTypeName.contains("提问"))
                && feed.kind != .answer && fType != "answer" && !feed.feedTypeName.contains("回答")
        case .answer:
            return feed.kind == .answer
                || fType == "answer"
                || fType.contains("answer")
                || feed.feedTypeName.contains("回答")
                || (!CollectionFilterTab.question.matches(feed)
                    && (!feed.questionID.isEmpty
                        || !feed.questionTitle.isEmpty
                        || feed.extraURL.lowercased().contains("/question/")
                        || feed.targetURL.lowercased().contains("/question/")
                        || feed.sourceFeed?.feedType.lowercased() == "question"))
        case .video:
            return feed.videoInfo != nil || fType == "video" || feed.feedTypeName.contains("视频")
        case .comment:
            return fType == "comment" || fType == "apkcomment" || fType.contains("comment")
                || (feed.feedTypeName.contains("评论") && !feed.feedTypeName.contains("点评"))
        case .rating:
            return feed.ratingInfo != nil || fType == "rating" || fType == "ratingfeed" || fType == "feed_rating"
                || feed.feedTypeName.contains("点评") || feed.feedTypeName.contains("评分")
        case .goods:
            return fType == "goods" || fType == "feedgoods" || feed.feedTypeName.contains("好物")
        case .ershou:
            return feed.kind == .ershou || fType == "ershou" || !feed.xianyuURL.isEmpty || feed.feedTypeName.contains("二手")
        case .apk:
            return fType == "apk" || fType == "app" || fType == "apkalbum"
                || feed.feedTypeName.contains("应用") || feed.feedTypeName.contains("游戏")
        case .discovery:
            return fType == "discovery" || feed.feedTypeName.contains("发现")
        case .coolpic:
            return fType == "picture" || fType == "coolpic" || feed.feedTypeName.contains("酷图")
        case .feed:
            return !CollectionFilterTab.article.matches(feed)
                && !CollectionFilterTab.question.matches(feed)
                && !CollectionFilterTab.answer.matches(feed)
                && !CollectionFilterTab.video.matches(feed)
                && !CollectionFilterTab.comment.matches(feed)
                && !CollectionFilterTab.rating.matches(feed)
                && !CollectionFilterTab.goods.matches(feed)
                && !CollectionFilterTab.ershou.matches(feed)
                && !CollectionFilterTab.apk.matches(feed)
                && !CollectionFilterTab.discovery.matches(feed)
                && !CollectionFilterTab.coolpic.matches(feed)
        }
    }
}

private struct CollectionDynamicTab: Identifiable, Hashable {
    let id: String
    let title: String
    let url: String?
    let fallbackFilter: CollectionFilterTab?
}

public struct CollectionDetailView: View {
    public let collectionID: String
    public let initialTitle: String?

    @Environment(AppState.self) private var appState
    @State private var collection: CollectionItem?
    @State private var serverTabs: [CollectionDynamicTab] = []
    @State private var rowsByTab: [String: [HomeFeedRow]] = [:]
    @State private var recentCollectionTabOrder: [String] = []
    @State private var loadedTabs: Set<String> = []
    @State private var loadingTabs: Set<String> = []
    @State private var loadingMoreTabs: Set<String> = []
    @State private var pageByTab: [String: Int] = [:]
    @State private var hasMoreByTab: [String: Bool] = [:]
    @State private var isTogglingFollow = false
    @State private var headerScroll = EntityHeaderScrollCoordinator<String>(initialHeaderHeight: 96, initialStripHeight: 52)
    @State private var selectedTabID: String = CollectionFilterTab.all.rawValue
    @State private var scrolledTabID: String? = CollectionFilterTab.all.rawValue

    private static let defaultFallbackTabs: [CollectionDynamicTab] = CollectionFilterTab.allCases.map {
        CollectionDynamicTab(id: $0.rawValue, title: $0.rawValue, url: nil, fallbackFilter: $0)
    }

    private var activeTabs: [CollectionDynamicTab] {
        if isLocalOnlyRoute {
            return Self.defaultFallbackTabs
        }
        return serverTabs.isEmpty ? Self.defaultFallbackTabs : serverTabs
    }

    private var selectedTabItem: CollectionDynamicTab {
        activeTabs.first { $0.id == selectedTabID }
            ?? activeTabs.first
            ?? CollectionDynamicTab(id: CollectionFilterTab.all.rawValue, title: "全部", url: nil, fallbackFilter: .all)
    }

    private var allTabID: String {
        activeTabs.first(where: { $0.fallbackFilter == .all || $0.title == "全部" })?.id ?? CollectionFilterTab.all.rawValue
    }

    private var rows: [HomeFeedRow] {
        rowsByTab[allTabID] ?? rowsByTab[CollectionFilterTab.all.rawValue] ?? []
    }

    private var showCollapsedNavToolbar: Bool {
        headerScroll.isNavCollapsed
    }

    public init(collectionID: String, initialTitle: String? = nil) {
        self.collectionID = collectionID
        self.initialTitle = initialTitle
    }

    private var isLocalOnlyRoute: Bool {
        collectionID.hasPrefix("local:")
    }

    private var effectiveTitle: String {
        if let colTitle = collection?.title, !colTitle.isEmpty { return colTitle }
        if let initialTitle, !initialTitle.isEmpty { return initialTitle }
        if let lf = matchedLocalFolder { return lf.title }
        return "收藏夹"
    }

    private var matchedLocalFolder: LocalCollectionFolder? {
        guard isLocalOnlyRoute else { return nil }
        let localID = String(collectionID.dropFirst("local:".count))
        return appState.historyAndFav.folders.first { $0.id == localID }
    }

    private var matchingLocalEntries: [LocalFavoriteEntry] {
        guard isLocalOnlyRoute else { return [] }
        let localFolderID = matchedLocalFolder?.id
        return appState.historyAndFav.favorites.filter { entry in
            guard !entry.resolvedIsCloudSynced else { return false }
            if let localFolderID, entry.resolvedCollectionID == localFolderID {
                return true
            }
            return false
        }
    }

    private var cloudFeedIDSet: Set<String> {
        var ids = Set<String>()
        for row in rows {
            if case let .feed(feed) = row, !feed.id.isEmpty {
                ids.insert(feed.id)
            }
        }
        return ids
    }

    private var localFeedByID: [String: LocalFavoriteEntry] {
        var dict: [String: LocalFavoriteEntry] = [:]
        for entry in matchingLocalEntries where dict[entry.id] == nil {
            dict[entry.id] = entry
        }
        return dict
    }

    private var localOnlyEntries: [LocalFavoriteEntry] {
        let local = matchingLocalEntries
        guard !local.isEmpty else { return [] }
        let cIDs = cloudFeedIDSet
        return local.filter { !cIDs.contains($0.id) }
    }

    private var resolvedCollectionLogoURL: String {
        if let logo = collection?.logo, !logo.isEmpty { return logo }
        if !isLocalOnlyRoute {
            if let cachedLogo = appState.cachedCollectionDetail(id: collectionID)?.logo, !cachedLogo.isEmpty {
                return cachedLogo
            }
            if let cloudCachedLogo = appState.historyAndFav.cachedCloudCollections.first(where: { $0.id == collectionID })?.logo, !cloudCachedLogo.isEmpty {
                return cloudCachedLogo
            }
        }
        return ""
    }

    public var body: some View {
        let localEntries = matchingLocalEntries
        let localOnly = localEntries.isEmpty ? [] : localOnlyEntries
        let localMap = localEntries.isEmpty ? [:] : localFeedByID
        let hasLocalFolder = matchedLocalFolder != nil || !localEntries.isEmpty
        let hasCloudFolder = !isLocalOnlyRoute && (collection != nil || !rows.isEmpty)
        let coverURL = resolvedCollectionLogoURL
        let fallbackIcon = CollectionCoverView.fallbackSymbol(hasLocal: hasLocalFolder, hasCloud: hasCloudFolder)
        let fallbackColor = CollectionCoverView.fallbackTint(hasCloud: hasCloudFolder)

        let hasHeader = !isLocalOnlyRoute || collection != nil || hasLocalFolder
        let topInsetHeight = headerScroll.topSpacerHeight(hasHeader: hasHeader, hasStrip: false)

        let colTabs = activeTabs
        let activeColIdx = colTabs.firstIndex(where: { $0.id == selectedTabID }) ?? 0
        ScrollViewReader { proxy in
            ZStack(alignment: .top) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(Array(colTabs.enumerated()), id: \.element.id) { tabIdx, tab in
                            if !headerScroll.isTabMounted(tab.id, index: tabIdx, activeIndex: activeColIdx) {
                                Color.clear
                                    .containerRelativeFrame(.horizontal)
                                    .frame(maxHeight: .infinity)
                                    .id(tab.id)
                            } else {
                            let isAllTab = (tab.id == allTabID || tab.fallbackFilter == .all || tab.title == "全部")
                            let isDedicatedLocalTab = isLocalOnlyRoute
                            let tabHasServerRows = rowsByTab[tab.id] != nil
                            let tabRows: [HomeFeedRow] = {
                                if isDedicatedLocalTab {
                                    return []
                                }
                                if let direct = rowsByTab[tab.id] {
                                    return direct
                                }
                                if isAllTab {
                                    return rows
                                }
                                if tab.url == nil, let fallback = tab.fallbackFilter {
                                    return rows.filter { row in
                                        switch row {
                                        case .linkBar, .linkList, .columnTabs, .sectionTitle:
                                            return false
                                        case let .feed(feed):
                                            return fallback.matches(feed)
                                        case .app:
                                            return fallback == .apk
                                        default:
                                            return false
                                        }
                                    }
                                }
                                return []
                            }()
                            let filteredLocalOnly: [LocalFavoriteEntry] = {
                                if !isAllTab && !isDedicatedLocalTab {
                                    return []
                                }
                                return localOnly.filter { entry in
                                    if isAllTab { return true }
                                    guard let fallback = tab.fallbackFilter else { return false }
                                    if let snap = entry.feed { return fallback.matches(snap) }
                                    return fallback == .feed
                                }
                            }()
                            let isTabLoading = loadingTabs.contains(tab.id)
                            let hasLoadedTab = loadedTabs.contains(tab.id) || (!isAllTab && tab.url == nil && loadedTabs.contains(allTabID))

                            ScrollView {
                                VStack(spacing: 0) {
                                    Color.clear
                                        .frame(height: max(0, topInsetHeight))
                                        .id("col-top-\(tab.id)")

                                    LazyVStack(alignment: .leading, spacing: 10) {
                                        if (!hasLoadedTab || isTabLoading) && tabRows.isEmpty && filteredLocalOnly.isEmpty {
                                            ProgressView()
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 48)
                                        } else if tabRows.isEmpty && filteredLocalOnly.isEmpty {
                                            ContentUnavailableView(
                                                isAllTab ? "暂无收藏内容" : "暂无\(tab.title)内容",
                                                systemImage: "star"
                                            )
                                            .frame(maxWidth: .infinity, minHeight: 200)
                                        } else {
                                            ForEach(filteredLocalOnly) { entry in
                                                StoredFeedCardRow(
                                                    feedID: entry.id,
                                                    snapshot: entry.feed,
                                                    fallbackTitle: entry.title,
                                                    fallbackPreview: entry.preview,
                                                    fallbackUsername: entry.username,
                                                    fallbackAvatar: entry.avatar,
                                                    fallbackDate: entry.savedAt,
                                                    badgeIsCloud: false,
                                                    showBothBadges: false,
                                                    deleteTitle: "取消本机收藏",
                                                    onDelete: {
                                                        appState.historyAndFav.removeFavorite(id: entry.id)
                                                    }
                                                )
                                            }

                                            ForEach(Array(tabRows.enumerated()), id: \.element.id) { idx, row in
                                                Group {
                                                    if case let .feed(feed) = row {
                                                        if !appState.deletedFeedIDs.contains(feed.id) {
                                                            let alsoInLocal = localMap[feed.id] != nil || appState.historyAndFav.isLocallyFavorited(id: feed.id)
                                                            FeedRowView(
                                                                feed: feed,
                                                                originBadgeIsCloud: true,
                                                                showBothOriginBadges: alsoInLocal,
                                                                contextDeleteTitle: alsoInLocal ? "取消本机收藏" : nil,
                                                                onContextDelete: alsoInLocal ? {
                                                                    appState.historyAndFav.removeFavorite(id: feed.id)
                                                                } : nil
                                                            )
                                                        }
                                                    } else {
                                                        HomeRowRenderer(row: row)
                                                    }
                                                }
                                                .onAppear {
                                                    ImagePipeline.shared.preheatRows(tabRows, from: idx)
                                                    if idx >= tabRows.count - 8 {
                                                        let loadTabItem = tabHasServerRows ? tab : (activeTabs.first(where: { $0.id == allTabID }) ?? tab)
                                                        Task { await loadMore(for: loadTabItem) }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    .padding(.bottom, 16)
                                }
                                .background {
                                    ActiveContentScrollViewBinder(isActive: tab.id == selectedTabID)
                                        .frame(width: 0, height: 0)
                                        .allowsHitTesting(false)
                                }
                            }
                            .scrollEdgeEffectStyle(.soft, for: .top)
                            .onScrollGeometryChange(for: VerticalScrollMetrics.self) { geo in
                                VerticalScrollMetrics(geometry: geo)
                            } action: { _, metrics in
                                headerScroll.recordScrollMetrics(metrics, for: tab.id)
                            }
                            .refreshable {
                                if isAllTab {
                                    await reload()
                                } else {
                                    await loadTab(tab, force: true)
                                }
                            }
                            .containerRelativeFrame(.horizontal)
                            .frame(maxHeight: .infinity)
                            .id(tab.id)
                            }
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $scrolledTabID)
                .scrollClipDisabled()

                PinnedEntityHeaderOverlay(
                    coordinator: headerScroll,
                    hasHeader: hasHeader
                ) {
                    if let collection {
                        HStack(spacing: 12) {
                            CollectionCoverView(
                                logoURL: coverURL,
                                hasLocal: hasLocalFolder,
                                hasCloud: true,
                                size: 56,
                                cornerRadius: 12
                            )
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(collection.title).font(.headline)
                                    if hasLocalFolder {
                                        SourceOriginBadge(isCloud: false)
                                    }
                                    SourceOriginBadge(isCloud: true)
                                }
                                let cloudCount = max(collection.itemNum, cloudFeedIDSet.count)
                                let statText = hasLocalFolder
                                    ? "本地 \(localEntries.count) 条 · 云端 \(cloudCount) 项 · \(Formatting.count(collection.followNum)) 关注"
                                    : "\(cloudCount) 项 · \(Formatting.count(collection.followNum)) 关注"
                                Text(statText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(collection.isFollowed ? "已关注" : "关注") {
                                Task { await toggleFollow(collection) }
                            }
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .foregroundStyle(collection.isFollowed ? Color.primary : Color.white)
                            .background(collection.isFollowed ? Color(uiColor: .tertiarySystemFill) : Color.accentColor, in: Capsule())
                            .overlay {
                                Capsule()
                                    .strokeBorder(
                                        collection.isFollowed ? Color(uiColor: .separator).opacity(0.45) : Color.white.opacity(0.28),
                                        lineWidth: 0.8
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(isTogglingFollow)
                        }
                        .padding(14)
                        .c001CardStyle(cornerRadius: 22)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                    } else if hasLocalFolder {
                        HStack(spacing: 12) {
                            CollectionCoverView(
                                logoURL: coverURL,
                                hasLocal: true,
                                hasCloud: hasCloudFolder,
                                size: 56,
                                cornerRadius: 12
                            )
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(effectiveTitle).font(.headline)
                                    SourceOriginBadge(isCloud: false)
                                    if hasCloudFolder {
                                        SourceOriginBadge(isCloud: true)
                                    }
                                }
                                Text("本地 \(localEntries.count) 条收藏")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(14)
                        .c001CardStyle(cornerRadius: 22)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                    } else if !isLocalOnlyRoute {
                        collectionPlaceholderHeaderCard(
                            coverURL: coverURL,
                            hasLocalFolder: hasLocalFolder
                        )
                        .padding(.top, 8)
                    }
                                } tabStrip: {
                    EmptyView()
                }
            }
            .bottomCategoryWheel(
                items: activeTabs,
                selection: selectedTabItem,
                titleProvider: \.title,
                isEdgeMinimized: headerScroll.isWheelEdgeMinimized,
                onSelect: { selectedTabID = $0.id },
                onReselect: { current in
                    withAnimation(.snappy) {
                        proxy.scrollTo("col-top-\(current.id)", anchor: .top)
                    }
                },
                onExpandFromEdge: {
                    headerScroll.expandWheel()
                },
                onMinimizeToEdge: {
                    headerScroll.minimizeWheel()
                }
            )
            .onChange(of: scrolledTabID) { _, next in
                if let next, next != selectedTabID {
                    selectedTabID = next
                }
            }
            .onChange(of: selectedTabID) { _, next in
                headerScroll.switchToTab(next)
                if scrolledTabID != next {
                    withAnimation(.snappy(duration: 0.24)) {
                        scrolledTabID = next
                    }
                }
                if let targetTab = activeTabs.first(where: { $0.id == next }),
                   targetTab.id != allTabID,
                   !loadedTabs.contains(targetTab.id),
                   !loadingTabs.contains(targetTab.id) {
                    Task { await loadTab(targetTab, force: false) }
                }
            }
            .c001PageBackground()
            .navigationTitle(effectiveTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showCollapsedNavToolbar {
                    if let collection {
                        CollapsedNavEntityToolbar(
                            avatarURL: coverURL,
                            primaryLine: "\(max(collection.itemNum, cloudFeedIDSet.count) + localOnly.count) 项内容",
                            secondaryLine: "\(Formatting.count(collection.followNum)) 关注",
                            isFollowed: collection.isFollowed,
                            showFollowButton: true,
                            isDisabled: isTogglingFollow,
                            fallbackSystemImage: fallbackIcon,
                            fallbackTint: fallbackColor,
                            onTapAvatar: {
                                withAnimation(.snappy) { proxy.scrollTo("col-top-\(selectedTabID)", anchor: .top) }
                            },
                            onTapFollow: {
                                Task { await toggleFollow(collection) }
                            }
                        )
                    } else if hasLocalFolder {
                        CollapsedNavEntityToolbar(
                            avatarURL: coverURL,
                            primaryLine: "\(localEntries.count) 条本机收藏",
                            secondaryLine: effectiveTitle,
                            isFollowed: false,
                            showFollowButton: false,
                            isDisabled: false,
                            fallbackSystemImage: fallbackIcon,
                            fallbackTint: fallbackColor,
                            onTapAvatar: {
                                withAnimation(.snappy) { proxy.scrollTo("col-top-\(selectedTabID)", anchor: .top) }
                            },
                            onTapFollow: {}
                        )
                    } else if !isLocalOnlyRoute {
                        CollapsedNavEntityToolbar(
                            avatarURL: coverURL,
                            primaryLine: effectiveTitle,
                            secondaryLine: "云端收藏夹",
                            isFollowed: false,
                            showFollowButton: false,
                            isDisabled: false,
                            fallbackSystemImage: fallbackIcon,
                            fallbackTint: fallbackColor,
                            onTapAvatar: {
                                withAnimation(.snappy) { proxy.scrollTo("col-top-\(selectedTabID)", anchor: .top) }
                            },
                            onTapFollow: {}
                        )
                    }
                }
            }
            .onAppear {
                if !isLocalOnlyRoute, collection == nil, let cached = appState.cachedCollectionDetail(id: collectionID) {
                    collection = cached
                }
                headerScroll.activateInitialTab(selectedTabID)
            }
            .task(id: collectionID) {
                if !isLocalOnlyRoute, collection == nil, let cached = appState.cachedCollectionDetail(id: collectionID) {
                    collection = cached
                }
                headerScroll.activateInitialTab(selectedTabID)
                await reload()
            }
        }
    }

    private static func filterTab(forSectionTitle rawTitle: String) -> CollectionFilterTab? {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.replacingOccurrences(of: #"[\(（]\d+[\)）]$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = CollectionFilterTab(rawValue: title) {
            return exact
        }
        if title.contains("全部") { return .all }
        if title.contains("图文") || title.contains("文章") || title.contains("评测") { return .article }
        if title.contains("回答") { return .answer }
        if title.contains("提问") || title.contains("问答") { return .question }
        if title.contains("视频") { return .video }
        if title.contains("点评") || title.contains("评分") { return .rating }
        if title.contains("评论") { return .comment }
        if title.contains("应用") || title.contains("游戏") || title.contains("软件") { return .apk }
        if title.contains("发现") { return .discovery }
        if title.contains("好物") { return .goods }
        if title.contains("二手") || title.contains("闲置") { return .ershou }
        if title.contains("酷图") || title.contains("壁纸") { return .coolpic }
        if title.contains("动态") || title.contains("帖子") { return .feed }
        return nil
    }

    private static func stripCategoryBars(from items: [HomeFeedRow]) -> [HomeFeedRow] {
        var seenIDs = Set<String>()
        return items.filter { row in
            switch row {
            case .linkBar, .linkList, .columnTabs, .sectionTitle:
                return false
            default:
                return seenIDs.insert(row.id).inserted
            }
        }
    }

    private func captureServerTabs(from items: [HomeFeedRow]) {
        var discovered: [CollectionDynamicTab] = []
        var seenTitles = Set<String>()
        var seenIDs = Set<String>()
        for row in items {
            let sections: [HomeSection]
            switch row {
            case let .linkBar(_, s), let .linkList(_, s), let .columnTabs(_, s):
                sections = s
            default:
                continue
            }
            for sec in sections {
                let title = sec.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let url = sec.url.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, seenTitles.insert(title).inserted else { continue }
                let fallback = Self.filterTab(forSectionTitle: title)
                let isAllCandidate = (fallback == .all || title == "全部" || title.hasPrefix("全部(") || title.hasPrefix("全部（"))
                let candidateID = isAllCandidate ? CollectionFilterTab.all.rawValue : "srv-\(title)-\(url)"
                let tabID = seenIDs.insert(candidateID).inserted ? candidateID : "srv-\(discovered.count)-\(title)"
                seenIDs.insert(tabID)
                discovered.append(CollectionDynamicTab(id: tabID, title: title, url: url.isEmpty ? nil : url, fallbackFilter: fallback))
            }
        }
        if !discovered.isEmpty {
            if !discovered.contains(where: { $0.fallbackFilter == .all || $0.id == CollectionFilterTab.all.rawValue }) {
                discovered.insert(CollectionDynamicTab(id: CollectionFilterTab.all.rawValue, title: "全部", url: nil, fallbackFilter: .all), at: 0)
            }
            serverTabs = discovered
            if !discovered.contains(where: { $0.id == selectedTabID }), let firstID = discovered.first?.id {
                selectedTabID = firstID
                scrolledTabID = firstID
            }
        }
    }

    private func reload() async {
        if isLocalOnlyRoute {
            for t in activeTabs {
                loadedTabs.insert(t.id)
                hasMoreByTab[t.id] = false
            }
            return
        }
        let targetAllID = allTabID
        loadingTabs.insert(targetAllID)
        defer {
            loadingTabs.remove(targetAllID)
            loadedTabs.insert(targetAllID)
        }
        pageByTab[targetAllID] = 1
        async let detailTask = try? API.collectionDetail(id: collectionID)
        async let itemsTask = (try? API.collectionItems(id: collectionID, page: 1)) ?? []
        var loadedCol = await detailTask
        let loadedItems = await itemsTask
        captureServerTabs(from: loadedItems)
        let resolvedAllID = allTabID
        let cleanItems = Self.stripCategoryBars(from: loadedItems)
        if var fetched = loadedCol {
            if !fetched.isFollowed && (collection?.isFollowed == true || appState.isEntityKnownFollowed(kind: "collection", keys: [collectionID, fetched.id, fetched.title])) {
                fetched.isFollowed = true
            }
            appState.cacheCollectionDetail(fetched)
            loadedCol = appState.cachedCollectionDetail(id: fetched.id) ?? fetched
        }
        if let loadedCol { collection = loadedCol }
        rowsByTab[resolvedAllID] = cleanItems
        hasMoreByTab[resolvedAllID] = !cleanItems.isEmpty
        loadedTabs.insert(resolvedAllID)
        if let currentTab = activeTabs.first(where: { $0.id == selectedTabID }),
           currentTab.id != resolvedAllID,
           currentTab.url != nil {
            await loadTab(currentTab, force: true)
        }
    }

    private func collectionPlaceholderHeaderCard(coverURL: String, hasLocalFolder: Bool) -> some View {
        HStack(spacing: 12) {
            CollectionCoverView(
                logoURL: coverURL,
                hasLocal: hasLocalFolder,
                hasCloud: !isLocalOnlyRoute,
                size: 56,
                cornerRadius: 12
            )
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(effectiveTitle).font(.headline)
                    if hasLocalFolder {
                        SourceOriginBadge(isCloud: false)
                    }
                    if !isLocalOnlyRoute {
                        SourceOriginBadge(isCloud: true)
                    }
                }
                Text("正在加载收藏夹信息…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .c001CardStyle(cornerRadius: 22)
        .padding(.horizontal, 12)
    }

    private func touchCollectionTab(_ id: String) {
        recentCollectionTabOrder.removeAll { $0 == id }
        recentCollectionTabOrder.append(id)
        while recentCollectionTabOrder.count > 8 {
            let evicted = recentCollectionTabOrder.removeFirst()
            guard evicted != id, evicted != selectedTabID, evicted != allTabID else { continue }
            rowsByTab.removeValue(forKey: evicted)
            loadedTabs.remove(evicted)
            pageByTab.removeValue(forKey: evicted)
            hasMoreByTab.removeValue(forKey: evicted)
            headerScroll.evictTab(evicted)
        }
    }

    private func loadTab(_ targetTab: CollectionDynamicTab, force: Bool) async {
        touchCollectionTab(targetTab.id)
        guard !isLocalOnlyRoute else {
            loadedTabs.insert(targetTab.id)
            hasMoreByTab[targetTab.id] = false
            return
        }
        if targetTab.id == allTabID {
            await reload()
            return
        }
        guard let tabURL = targetTab.url, !tabURL.isEmpty else {
            loadedTabs.insert(targetTab.id)
            return
        }
        if !force && (loadedTabs.contains(targetTab.id) || loadingTabs.contains(targetTab.id)) { return }
        loadingTabs.insert(targetTab.id)
        defer {
            loadingTabs.remove(targetTab.id)
            loadedTabs.insert(targetTab.id)
        }
        pageByTab[targetTab.id] = 1
        let fetched = (try? await API.linkFeed(link: tabURL, page: 1)) ?? []
        let clean = Self.stripCategoryBars(from: fetched)
        withAnimation(.smooth(duration: 0.24)) {
            rowsByTab[targetTab.id] = clean
        }
        hasMoreByTab[targetTab.id] = !clean.isEmpty
    }

    private func loadMore(for targetTab: CollectionDynamicTab) async {
        guard !isLocalOnlyRoute,
              hasMoreByTab[targetTab.id] != false,
              !loadingTabs.contains(targetTab.id),
              !loadingMoreTabs.contains(targetTab.id) else { return }
        loadingMoreTabs.insert(targetTab.id)
        defer { loadingMoreTabs.remove(targetTab.id) }
        let next = (pageByTab[targetTab.id] ?? 1) + 1
        let fetched: [HomeFeedRow]?
        if targetTab.id == allTabID {
            fetched = try? await API.collectionItems(id: collectionID, page: next)
        } else if let tabURL = targetTab.url, !tabURL.isEmpty {
            fetched = try? await API.linkFeed(link: tabURL, page: next)
        } else {
            fetched = nil
        }
        if let fetched {
            let clean = Self.stripCategoryBars(from: fetched)
            let current = rowsByTab[targetTab.id] ?? []
            var seen = Set(current.map(\.id))
            let unique = clean.filter { seen.insert($0.id).inserted }
            rowsByTab[targetTab.id] = current + unique
            hasMoreByTab[targetTab.id] = !unique.isEmpty
            if unique.isEmpty {
                appState.showToast("没有更多内容了")
            } else {
                pageByTab[targetTab.id] = next
            }
        }
    }

    private func toggleFollow(_ current: CollectionItem) async {
        guard appState.accounts.isLoggedIn else { appState.showLoginSheet = true; return }
        guard !isTogglingFollow else { return }
        isTogglingFollow = true
        defer { isTogglingFollow = false }
        let next = !current.isFollowed
        let prevCount = current.followNum
        collection?.isFollowed = next
        if next {
            collection?.followNum += 1
        } else if (collection?.followNum ?? 0) > 0 {
            collection?.followNum -= 1
        }
        do {
            try await API.followCollection(id: collectionID, follow: next)
            if let updated = collection {
                appState.cacheCollectionDetail(updated, explicitFollowChange: true)
            }
            appState.showToast(next ? "已关注收藏夹" : "已取消关注")
        } catch {
            let msg = error.localizedDescription
            if next && (msg.contains("已经关注") || msg.contains("不能重复") || msg.contains("已关注")) {
                collection?.isFollowed = true
                collection?.followNum = prevCount
                if let updated = collection {
                    appState.cacheCollectionDetail(updated, explicitFollowChange: true)
                }
                appState.showToast("已关注收藏夹")
            } else if !next && (msg.contains("未关注") || msg.contains("还没有关注")) {
                collection?.isFollowed = false
                collection?.followNum = prevCount
                if let updated = collection {
                    appState.cacheCollectionDetail(updated, explicitFollowChange: true)
                }
            } else {
                collection?.isFollowed = !next
                collection?.followNum = prevCount
                _ = await appState.handleAPIError(error)
            }
        }
    }
}

// MARK: - Album Detail (应用集详情)

public struct AlbumDetailView: View {
    public let albumID: String
    public let initialTitle: String?

    @Environment(AppState.self) private var appState
    @State private var album: AlbumItem?
    @State private var apps: [AppItem] = []
    @State private var feedRows: [HomeFeedRow] = []
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var hasMore = true
    @State private var currentPage = 1
    @State private var isTogglingFollow = false

    public init(albumID: String, initialTitle: String? = nil) {
        self.albumID = albumID
        self.initialTitle = initialTitle
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let album {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            if !album.cover.isEmpty {
                                RemoteImageView(url: album.cover, maxPixelSize: 200)
                                    .frame(width: 60, height: 60)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            } else {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(Color.accentColor.opacity(0.14))
                                    .frame(width: 60, height: 60)
                                    .overlay {
                                        Image(systemName: "square.stack.3d.up.fill")
                                            .font(.title2)
                                            .foregroundStyle(Color.accentColor)
                                    }
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(album.title.isEmpty ? (initialTitle ?? "应用集") : album.title)
                                    .font(.headline)
                                Text("\(max(album.apkNum, apps.count)) 款应用 · \(Formatting.count(album.followNum)) 订阅")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(album.isFollowed ? "已订阅" : "订阅") {
                                Task { await toggleFollow(album) }
                            }
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .foregroundStyle(album.isFollowed ? Color.primary : Color.white)
                            .background(album.isFollowed ? Color(uiColor: .tertiarySystemFill) : Color.accentColor, in: Capsule())
                            .buttonStyle(.plain)
                            .disabled(isTogglingFollow)
                        }

                        if !album.intro.isEmpty {
                            Text(album.intro)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(14)
                    .c001CardStyle(cornerRadius: 22)
                    .padding(.horizontal, 12)
                }

                if isLoading && apps.isEmpty && feedRows.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                } else {
                    if !apps.isEmpty {
                        Text("收录应用")
                            .font(.headline)
                            .padding(.horizontal, 16)
                        ForEach(apps) { app in
                            AppRowView(app: app)
                        }
                    }

                    if !feedRows.isEmpty {
                        Text("相关动态")
                            .font(.headline)
                            .padding(.horizontal, 16)
                            .padding(.top, 4)
                        ForEach(Array(feedRows.enumerated()), id: \.element.id) { idx, row in
                            HomeRowRenderer(row: row)
                                .onAppear {
                                    ImagePipeline.shared.preheatRows(feedRows, from: idx)
                                    if idx >= feedRows.count - 8 {
                                        Task { await loadMore() }
                                    }
                                }
                        }
                    }

                    if apps.isEmpty && feedRows.isEmpty {
                        ContentUnavailableView("暂无应用集内容", systemImage: "square.stack.3d.up")
                            .frame(maxWidth: .infinity, minHeight: 200)
                    }
                }
            }
            .padding(.vertical, 10)
        }
        .refreshable {
            await loadInitial()
        }
        .c001PageBackground()
        .navigationTitle(album?.title.isEmpty == false ? album!.title : (initialTitle ?? "应用集"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: albumID) {
            await loadInitial()
        }
    }

    private func loadInitial() async {
        isLoading = true
        defer { isLoading = false }
        currentPage = 1
        do {
            async let detailTask = API.albumDetail(id: albumID)
            async let feedsTask = (try? API.albumFeedList(id: albumID, page: 1)) ?? []
            let (detail, feeds) = try await (detailTask, feedsTask)
            album = detail.album
            apps = detail.apps
            feedRows = feeds
            hasMore = !feeds.isEmpty
        } catch {
            _ = await appState.handleAPIError(error)
        }
    }

    private func loadMore() async {
        guard !isLoading, !isLoadingMore, hasMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let next = currentPage + 1
        if let fetched = try? await API.albumFeedList(id: albumID, page: next) {
            var seen = Set(feedRows.map(\.id))
            let unique = fetched.filter { seen.insert($0.id).inserted }
            feedRows.append(contentsOf: unique)
            if unique.isEmpty { hasMore = false } else { currentPage = next }
        }
    }

    private func toggleFollow(_ current: AlbumItem) async {
        guard appState.accounts.isLoggedIn else { appState.showLoginSheet = true; return }
        guard !isTogglingFollow else { return }
        isTogglingFollow = true
        defer { isTogglingFollow = false }
        let next = !current.isFollowed
        album?.isFollowed = next
        if next {
            album?.followNum += 1
        } else if (album?.followNum ?? 0) > 0 {
            album?.followNum -= 1
        }
        do {
            try await API.followAlbum(id: albumID, follow: next)
        } catch {
            album?.isFollowed = current.isFollowed
            album?.followNum = current.followNum
            _ = await appState.handleAPIError(error)
        }
    }
}

// MARK: - Event Detail

public struct EventDetailView: View {
    public let eventID: String
    public let initialEvent: EventItem?

    @Environment(AppState.self) private var appState
    @Environment(\.zoomNamespace) private var zoomNamespace
    @State private var transitionSeed = UUID().uuidString
    @State private var event: EventItem?
    @State private var rows: [HomeFeedRow] = []
    @State private var hasLoaded = false
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var page = 1
    @State private var hasMore = true
    @State private var coverRatio: CGFloat?

    public init(eventID: String, initialEvent: EventItem? = nil) {
        self.eventID = eventID
        self.initialEvent = initialEvent
        self._event = State(initialValue: initialEvent)
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let event {
                    VStack(alignment: .leading, spacing: 12) {
                        if !event.cover.isEmpty {
                            let coverPrefix = "event-cover-\(transitionSeed)"
                            let coverMedia = FeedMedia(sourceUrl: event.cover)
                            let resolvedRatio = max(0.55, min(coverRatio ?? MediaGridView.inferredAspectRatio(from: event.cover) ?? 1.85, 2.8))
                            RemoteImageView(url: event.cover, maxPixelSize: 1200, contentMode: .fit) { size in
                                guard size.width > 0, size.height > 0 else { return }
                                let r = size.width / size.height
                                if abs((coverRatio ?? 0) - r) > 0.01 {
                                    coverRatio = r
                                }
                            }
                            .aspectRatio(resolvedRatio, contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: 340)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .applyZoomSource(id: "\(coverPrefix)-0", in: zoomNamespace, cornerRadius: 16)
                            .onTapGesture {
                                appState.openMedia([coverMedia], at: 0, sourcePrefix: coverPrefix)
                            }
                        }

                        HStack(spacing: 8) {
                            if !event.title.isEmpty {
                                Text(event.title)
                                    .font(.title3.weight(.bold))
                            }
                            Spacer()
                            if !event.statusText.isEmpty {
                                Text(event.statusText)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.accentColor.opacity(0.16), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                            }
                        }

                        let meta = [
                            event.startTimeText,
                            event.joinNum > 0 ? "\(Formatting.count(event.joinNum)) 人参与" : ""
                        ].filter { !$0.isEmpty }.joined(separator: " · ")
                        if !meta.isEmpty {
                            Text(meta)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if !event.description.isEmpty {
                            RichTextView(
                                html: event.description,
                                fontSize: 15 * appState.settings.fontScale,
                                showEmoji: appState.settings.showEmoji
                            ) { link in
                                appState.openRawLink(link)
                            }
                        }

                        if let webURL = resolvedWebURL(from: event) {
                            Button {
                                appState.push(.web(url: webURL))
                            } label: {
                                Label("在应用内查看完整活动页", systemImage: "safari")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                                    .glassEffect(.regular.interactive(), in: .capsule)
                                    .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(14)
                    .c001CardStyle(cornerRadius: 20)
                    .padding(.horizontal, 12)
                }

                if (!hasLoaded || isLoading) && rows.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                } else if rows.isEmpty && event == nil {
                    ContentUnavailableView("暂无活动内容", systemImage: "calendar.badge.exclamationmark")
                        .frame(maxWidth: .infinity, minHeight: 220)
                } else if !rows.isEmpty {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                        HomeRowRenderer(row: row)
                            .onAppear {
                                ImagePipeline.shared.preheatRows(rows, from: idx)
                                    if idx >= rows.count - 8 { Task { await loadMore() } }
                            }
                    }
                } else {
                    ContentUnavailableView("暂无更多活动动态", systemImage: "sparkles")
                        .frame(maxWidth: .infinity, minHeight: 160)
                }
            }
            .padding(.vertical, 12)
        }
        .refreshable {
            await reload()
        }
        .scrollClipDisabled()
        .c001PageBackground()
        .navigationTitle(event?.title.isEmpty == false ? event!.title : "活动详情")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: eventID) {
            await reload()
        }
    }

    private func resolvedWebURL(from event: EventItem) -> URL? {
        if let direct = URL(string: event.url), direct.scheme == "http" || direct.scheme == "https" {
            return direct
        }
        if !event.id.isEmpty, event.id.allSatisfy(\.isNumber) {
            return URL(string: "https://www.coolapk.com/event/\(event.id)")
        }
        return nil
    }

    private func reload() async {
        isLoading = true
        defer {
            isLoading = false
            hasLoaded = true
        }
        page = 1
        async let detailTask = try? API.eventDetail(id: eventID)
        async let feedsTask = (try? API.eventFeeds(id: eventID, page: 1)) ?? []
        if let fetched = await detailTask, (!fetched.title.isEmpty || !fetched.description.isEmpty || !fetched.cover.isEmpty) {
            event = fetched
        }
        rows = await feedsTask
        hasMore = !rows.isEmpty
    }

    private func loadMore() async {
        guard hasMore, !isLoading, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let next = page + 1
        if let fetched = try? await API.eventFeeds(id: eventID, page: next) {
            var seen = Set(rows.map(\.id))
            let unique = fetched.filter { seen.insert($0.id).inserted }
            rows.append(contentsOf: unique)
            hasMore = !unique.isEmpty
            if hasMore { page = next }
        }
    }
}

// MARK: - Generic Page / CoolPic / InAppWebView

public struct PageFeedView: View {
    public let link: String
    public let title: String

    @Environment(AppState.self) private var appState
    @State private var subTabs: [HomeSection] = []
    @State private var selectedTabID: String = ""
    @State private var scrolledTabID: String?
    @State private var sortOptionsByTab: [String: [HomeSection]] = [:]
    @State private var selectedSortIDByTab: [String: String] = [:]
    @State private var rowsByTab: [String: [HomeFeedRow]] = [:]
    @State private var loadedTabs: Set<String> = []
    @State private var loadingTabs: Set<String> = []
    @State private var failedTabs: Set<String> = []
    @State private var loadingMoreTabs: Set<String> = []
    @State private var pageByTab: [String: Int] = [:]
    @State private var hasMoreByTab: [String: Bool] = [:]
    @State private var pagerAligner = HorizontalPagerAligner()
    @State private var hasInitialized = false
    @State private var didResolveInitialLayout = false
    @State private var configVariants: [ProductConfigVariant] = []
    @State private var configProductID: String = ""
    @State private var showConfigCompareSheet = false
    @State private var pageMetadataByTab: [String: PagePublishMetadata] = [:]

    private struct CachedSubTabRecord: Codable {
        let id: String
        let title: String
        let subtitle: String
        let url: String
        let style: String

        init(_ section: HomeSection) {
            self.id = section.id
            self.title = section.title
            self.subtitle = section.subtitle
            self.url = section.url
            self.style = section.style
        }

        var asHomeSection: HomeSection {
            HomeSection(id: id, title: title, subtitle: subtitle, url: url, style: style)
        }
    }

    private static let subTabsDefaultsKey = "c001apk.pageSubTabsCache.v1"

    @MainActor
    private static var cachedSubTabsByLink: [String: [HomeSection]] = {
        guard let data = UserDefaults.standard.data(forKey: subTabsDefaultsKey),
              let decoded = try? JSONDecoder().decode([String: [CachedSubTabRecord]].self, from: data) else {
            return [:]
        }
        return decoded.mapValues { $0.map(\.asHomeSection) }
    }()

    @MainActor
    private static func saveCachedSubTabs(_ tabs: [HomeSection], for link: String) {
        let key = normalizedComparisonKey(link)
        guard !key.isEmpty, !tabs.isEmpty else { return }
        if cachedSubTabsByLink[key] == tabs { return }
        cachedSubTabsByLink[key] = tabs
        if cachedSubTabsByLink.count > 64 {
            let overflow = cachedSubTabsByLink.count - 64
            for k in cachedSubTabsByLink.keys.prefix(overflow) {
                cachedSubTabsByLink.removeValue(forKey: k)
            }
        }
        let payload = cachedSubTabsByLink.mapValues { $0.map(CachedSubTabRecord.init) }
        if let data = try? JSONEncoder().encode(payload) {
            UserDefaults.standard.set(data, forKey: subTabsDefaultsKey)
        }
    }

    public init(link: String, title: String) {
        self.link = link
        self.title = title
        let cached = Self.cachedSubTabsByLink[Self.normalizedComparisonKey(link)] ?? []
        self._subTabs = State(initialValue: cached)
        self._didResolveInitialLayout = State(initialValue: !cached.isEmpty)
        if let first = cached.first {
            self._selectedTabID = State(initialValue: first.id)
            self._scrolledTabID = State(initialValue: first.id)
        }
    }

    private var activeTab: HomeSection {
        subTabs.first { $0.id == selectedTabID }
            ?? subTabs.first
            ?? HomeSection(id: link, title: title, subtitle: "", url: link, style: "")
    }

    private var activeTabKey: String {
        subTabs.isEmpty ? link : activeTab.id
    }

    private var currentSortOptions: [HomeSection] {
        sortOptionsByTab[activeTabKey] ?? []
    }

    private func selectedSortOption(for tabID: String) -> HomeSection? {
        let options = sortOptionsByTab[tabID] ?? []
        guard !options.isEmpty else { return nil }
        if let chosenID = selectedSortIDByTab[tabID],
           let matched = options.first(where: { $0.id == chosenID }) {
            return matched
        }
        return options.first
    }

    public var body: some View {
        ScrollViewReader { proxy in
            Group {
                if !didResolveInitialLayout && subTabs.isEmpty && (rowsByTab[link]?.isEmpty ?? true) {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if subTabs.isEmpty {
                    singlePageScrollView(tabID: link, tabURL: link)
                } else {
                    let activeSubIdx = subTabs.firstIndex(where: { $0.id == selectedTabID }) ?? 0
                    ScrollViewReader { horizontalProxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 0) {
                                ForEach(Array(subTabs.enumerated()), id: \.element.id) { idx, item in
                                    Group {
                                        if abs(idx - activeSubIdx) <= 1 || loadedTabs.contains(item.id) {
                                            singlePageScrollView(tabID: item.id, tabURL: item.url)
                                        } else {
                                            Color.clear
                                        }
                                    }
                                    .containerRelativeFrame(.horizontal)
                                    .frame(maxHeight: .infinity)
                                    .id(item.id)
                                }
                            }
                            .scrollTargetLayout()
                        }
                        .scrollTargetBehavior(.paging)
                        .scrollPosition(id: $scrolledTabID)
                        .onAppear {
                            if !selectedTabID.isEmpty {
                                var tx = Transaction(animation: nil)
                                tx.disablesAnimations = true
                                withTransaction(tx) {
                                    horizontalProxy.scrollTo(selectedTabID, anchor: .leading)
                                }
                            }
                        }
                        .onScrollGeometryChange(for: HorizontalPagerGeometry.self) { geo in
                            HorizontalPagerGeometry(
                                containerWidth: geo.containerSize.width,
                                contentWidth: geo.contentSize.width,
                                offsetX: geo.contentOffset.x + geo.contentInsets.leading
                            )
                        } action: { _, pagerGeo in
                            pagerAligner.syncIfNeeded(
                                geometry: pagerGeo,
                                tabIDs: subTabs.map(\.id),
                                proxy: horizontalProxy
                            ) { scrolledTabID = $0 }
                        }
                    }
                }
            }
            .scrollClipDisabled()
            .c001PageBackground()
            .navigationTitle(subTabs.isEmpty ? title : "")
            .navigationBarTitleDisplayMode(.inline)
            .c001MinimalBackButton(isActive: !subTabs.isEmpty)
            .animation(.snappy(duration: 0.24), value: subTabs.isEmpty)
            .toolbar {
                if !subTabs.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        ToolbarCategoryStrip(
                            items: subTabs,
                            selection: activeTab,
                            titleProvider: \.title,
                            budget: ToolbarStripBudget(
                                hasBackButton: true,
                                trailingIconCount: currentSortOptions.isEmpty ? 1 : 2
                            ),
                            onSelect: { item in
                                pagerAligner.clear()
                                withAnimation(.snappy(duration: 0.24)) {
                                    selectedTabID = item.id
                                }
                            },
                            onReselect: { item in
                                withAnimation(.snappy) {
                                    proxy.scrollTo("page-top-\(item.id)", anchor: .top)
                                }
                            }
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .leading)))
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        appState.push(.scopedSearch(
                            context: .board(link: link, title: title),
                            transitionID: nil
                        ))
                    } label: {
                        Label("搜索板块", systemImage: "magnifyingglass")
                    }
                    .accessibilityLabel("搜索板块")

                    if !currentSortOptions.isEmpty {
                        let tabID = activeTabKey
                        let tabURL = subTabs.isEmpty ? link : activeTab.url
                        let options = currentSortOptions
                        let selectedID = selectedSortOption(for: tabID)?.id ?? options[0].id
                        Menu {
                            ForEach(options) { opt in
                                Button {
                                    selectedSortIDByTab[tabID] = opt.id
                                    Task { await loadSubTab(tabID: tabID, url: tabURL, force: true) }
                                } label: {
                                    HStack {
                                        Text(opt.title)
                                        if opt.id == selectedID {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            Label("排序方式", systemImage: "arrow.up.arrow.down")
                        }
                        .accessibilityLabel("排序方式")
                    }
                }
            }
            .animation(.snappy(duration: 0.24), value: !currentSortOptions.isEmpty)
            .overlay(alignment: .bottomTrailing) {
                if !appState.settings.hideHomePublishButton {
                    FloatingPublishButton(accessibilityLabel: "在该板块发布") {
                        if appState.accounts.isLoggedIn {
                            if let ctx = ComposeContextResolver.forPage(
                                link: link,
                                pageTitle: title,
                                activeTab: subTabs.isEmpty ? nil : activeTab,
                                metadata: pageMetadataByTab[activeTabKey] ?? pageMetadataByTab[link]
                            ) {
                                appState.composeMode = .contextualFeed(ctx)
                            } else {
                                appState.composeMode = .newFeed
                            }
                        } else {
                            appState.showLoginSheet = true
                        }
                    }
                    .padding(.trailing, 16)
                    .padding(.bottom, 12)
                }
            }
            .sheet(isPresented: $showConfigCompareSheet) {
                ProductCompareSheet(
                    productTitle: title.isEmpty ? "版本配置对比" : title,
                    variants: configVariants,
                    preloadedSectionsByID: [:]
                )
            }
            .onChange(of: scrolledTabID) { _, newValue in
                guard !pagerAligner.shouldIgnoreScrolledChange(newValue) else { return }
                if let newValue, newValue != selectedTabID {
                    selectedTabID = newValue
                }
            }
            .onChange(of: selectedTabID) { _, newID in
                if !newID.isEmpty {
                    appState.pageTabSelections["page-\(link)"] = newID
                    failedTabs.remove(newID)
                }
                if scrolledTabID != newID, pagerAligner.pendingTabID == nil {
                    withAnimation(.snappy(duration: 0.24)) {
                        scrolledTabID = newID
                    }
                }
                if didResolveInitialLayout,
                   let tab = subTabs.first(where: { $0.id == newID }) {
                    Task { await loadSubTab(tabID: tab.id, url: tab.url, force: false) }
                }
            }
            .task(id: link) {
                guard !hasInitialized || (subTabs.isEmpty && (rowsByTab[link]?.isEmpty ?? true)) else { return }
                hasInitialized = true
                await loadInitial()
            }
        }
    }

    @ViewBuilder
    private func singlePageScrollView(tabID: String, tabURL: String) -> some View {
        let rows = rowsByTab[tabID] ?? []
        let hasLoaded = loadedTabs.contains(tabID)
        let isLoadingTab = loadingTabs.contains(tabID)
        let hasFailed = failedTabs.contains(tabID)
        let isCurrentTab = subTabs.isEmpty ? (tabID == link) : (tabID == activeTab.id)

        Group {
            if ((!hasLoaded && !hasFailed) || isLoadingTab) && rows.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task(id: "\(tabID)-\(isCurrentTab)-\(didResolveInitialLayout)-\(isLoadingTab)") {
                        guard !subTabs.isEmpty,
                              isCurrentTab,
                              didResolveInitialLayout,
                              !loadedTabs.contains(tabID),
                              !loadingTabs.contains(tabID),
                              !failedTabs.contains(tabID) else { return }
                        await loadSubTab(tabID: tabID, url: tabURL, force: false)
                    }
            } else if hasFailed && rows.isEmpty {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("未能加载该分类内容")
                } actions: {
                    Button("重试") {
                        Task {
                            if subTabs.isEmpty || tabURL == link {
                                await loadInitial()
                            } else {
                                await loadSubTab(tabID: tabID, url: tabURL, force: true)
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if rows.isEmpty && !configVariants.isEmpty {
                configVariantsScrollView()
            } else if rows.isEmpty {
                ContentUnavailableView("暂无内容", systemImage: "tray")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 10).id("page-top-\(tabID)")
                        LazyVStack(spacing: 10) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                                HomeRowRenderer(row: row)
                                    .onAppear {
                                        ImagePipeline.shared.preheatRows(rows, from: idx)
                                        if idx >= rows.count - 8 { Task { await loadMore(tabID: tabID, url: tabURL) } }
                                    }
                            }
                        }
                        .padding(.bottom, 16)
                    }
                    .background {
                        ActiveContentScrollViewBinder(isActive: isCurrentTab)
                            .frame(width: 0, height: 0)
                            .allowsHitTesting(false)
                    }
                }
                .refreshable {
                    if subTabs.isEmpty || tabURL == link {
                        await loadInitial()
                    } else {
                        await loadSubTab(tabID: tabID, url: tabURL, force: true)
                    }
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
            }
        }
        .task(id: "\(tabID)-\(isCurrentTab)-\(didResolveInitialLayout)") {
            guard !subTabs.isEmpty,
                  isCurrentTab,
                  didResolveInitialLayout,
                  !loadedTabs.contains(tabID),
                  !loadingTabs.contains(tabID),
                  !failedTabs.contains(tabID) else { return }
            await loadSubTab(tabID: tabID, url: tabURL, force: false)
        }
    }

    @ViewBuilder
    private func configVariantsScrollView() -> some View {
        ScrollView {
            VStack(spacing: 0) {
                Color.clear.frame(height: 10)
                LazyVStack(spacing: 10) {
                    ForEach(Array(configVariants.enumerated()), id: \.offset) { _, variant in
                        Button {
                            if configVariants.count >= 2 {
                                showConfigCompareSheet = true
                            } else if !configProductID.isEmpty {
                                appState.push(.product(id: configProductID, initialTitle: title, transitionID: nil))
                            }
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(variant.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    let subtitleText = variant.description.isEmpty ? variant.keywords : variant.description
                                    if !subtitleText.isEmpty {
                                        Text(subtitleText)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer()
                                if !variant.priceText.isEmpty {
                                    Text(variant.priceText)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .c001CardStyle(cornerRadius: 20)
                            .padding(.horizontal, 12)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 16)
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
    }

    private func applySortExtraction(_ rawRows: [HomeFeedRow], for tabID: String) -> [HomeFeedRow] {
        let extracted = SortBarExtractor.extract(from: rawRows)
        if !extracted.options.isEmpty {
            sortOptionsByTab[tabID] = extracted.options
            if selectedSortIDByTab[tabID] == nil,
               !extracted.selectedTitle.isEmpty,
               let matched = extracted.options.first(where: { $0.title == extracted.selectedTitle }) {
                selectedSortIDByTab[tabID] = matched.id
            }
        }
        return filterNonTabRows(extracted.filteredRows)
    }

    private func loadInitial() async {
        failedTabs.remove(link)
        loadingTabs.insert(link)
        defer {
            loadingTabs.remove(link)
            didResolveInitialLayout = true
        }
        do {
            let initial: [HomeFeedRow]
            let isHistoryLink = link.contains("recentHistory") || link.contains("hitHistory")
            if isHistoryLink && !appState.settings.enableCloudHistoryLoad {
                initial = appState.historyAndFav.history.compactMap { entry in
                    entry.feed.map { HomeFeedRow.feed($0) }
                }
            } else if link == "/main/headline" {
                initial = try await API.headlineFeed(page: 1)
            } else {
                let result = try await API.linkFeedWithMetadata(link: link, page: 1)
                initial = result.rows
                pageMetadataByTab[link] = result.metadata
            }
            loadedTabs.insert(link)
            let extractedTabs = extractSubTabs(from: initial)
            if !extractedTabs.isEmpty {
                let initialSortResult = SortBarExtractor.extract(from: initial)
                let contentOnly = filterNonTabRows(initialSortResult.filteredRows)
                var resolvedTabs = extractedTabs
                let preferredSavedID = appState.pageTabSelections["page-\(link)"]
                if !contentOnly.isEmpty {
                    let existingIdx = resolvedTabs.firstIndex { tab in
                        normalizedComparisonKey(tab.url) == normalizedComparisonKey(link)
                    }
                    if let existingIdx {
                        let firstTab = resolvedTabs[existingIdx]
                        if let rootMeta = pageMetadataByTab[link] {
                            pageMetadataByTab[firstTab.id] = rootMeta
                        }
                        Self.saveCachedSubTabs(resolvedTabs, for: link)
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                            subTabs = resolvedTabs
                        }
                        if !initialSortResult.options.isEmpty {
                            sortOptionsByTab[firstTab.id] = initialSortResult.options
                            if selectedSortIDByTab[firstTab.id] == nil,
                               !initialSortResult.selectedTitle.isEmpty,
                               let matched = initialSortResult.options.first(where: { $0.title == initialSortResult.selectedTitle }) {
                                selectedSortIDByTab[firstTab.id] = matched.id
                            }
                        }
                        rowsByTab[firstTab.id] = contentOnly
                        loadedTabs.insert(firstTab.id)
                        pageByTab[firstTab.id] = 1
                        hasMoreByTab[firstTab.id] = true
                        let targetID = (preferredSavedID.flatMap { saved in
                            resolvedTabs.contains(where: { $0.id == saved }) ? saved : nil
                        }) ?? (resolvedTabs.contains(where: { $0.id == selectedTabID }) ? selectedTabID : firstTab.id)
                        pagerAligner.expectInitialTab(targetID, firstTabID: resolvedTabs.first?.id)
                        selectedTabID = targetID
                        scrolledTabID = targetID
                        appState.pageTabSelections["page-\(link)"] = targetID
                        didResolveInitialLayout = true
                        if targetID != firstTab.id, let targetTab = resolvedTabs.first(where: { $0.id == targetID }) {
                            await loadSubTab(tabID: targetTab.id, url: targetTab.url, force: !loadedTabs.contains(targetTab.id) && !loadingTabs.contains(targetTab.id))
                        }
                    } else {
                        let originTab = HomeSection(
                            id: "origin-\(link)",
                            title: title.isEmpty ? "默认" : title,
                            subtitle: "",
                            url: link,
                            style: ""
                        )
                        resolvedTabs.insert(originTab, at: 0)
                        if let rootMeta = pageMetadataByTab[link] {
                            pageMetadataByTab[originTab.id] = rootMeta
                        }
                        Self.saveCachedSubTabs(resolvedTabs, for: link)
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                            subTabs = resolvedTabs
                        }
                        if !initialSortResult.options.isEmpty {
                            sortOptionsByTab[originTab.id] = initialSortResult.options
                            if selectedSortIDByTab[originTab.id] == nil,
                               !initialSortResult.selectedTitle.isEmpty,
                               let matched = initialSortResult.options.first(where: { $0.title == initialSortResult.selectedTitle }) {
                                selectedSortIDByTab[originTab.id] = matched.id
                            }
                        }
                        rowsByTab[originTab.id] = contentOnly
                        loadedTabs.insert(originTab.id)
                        pageByTab[originTab.id] = 1
                        hasMoreByTab[originTab.id] = true
                        let targetID = (preferredSavedID.flatMap { saved in
                            resolvedTabs.contains(where: { $0.id == saved }) ? saved : nil
                        }) ?? (resolvedTabs.contains(where: { $0.id == selectedTabID }) ? selectedTabID : originTab.id)
                        pagerAligner.expectInitialTab(targetID, firstTabID: resolvedTabs.first?.id)
                        selectedTabID = targetID
                        scrolledTabID = targetID
                        appState.pageTabSelections["page-\(link)"] = targetID
                        didResolveInitialLayout = true
                        if targetID != originTab.id, let targetTab = resolvedTabs.first(where: { $0.id == targetID }) {
                            await loadSubTab(tabID: targetTab.id, url: targetTab.url, force: !loadedTabs.contains(targetTab.id) && !loadingTabs.contains(targetTab.id))
                        }
                    }
                } else {
                    Self.saveCachedSubTabs(resolvedTabs, for: link)
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                        subTabs = resolvedTabs
                    }
                    let targetTab = preferredSavedID.flatMap { saved in
                        resolvedTabs.first(where: { $0.id == saved })
                    } ?? resolvedTabs.first(where: { $0.id == selectedTabID }) ?? resolvedTabs.first
                    if let targetTab {
                        pagerAligner.expectInitialTab(targetTab.id, firstTabID: resolvedTabs.first?.id)
                        selectedTabID = targetTab.id
                        scrolledTabID = targetTab.id
                        appState.pageTabSelections["page-\(link)"] = targetTab.id
                        didResolveInitialLayout = true
                        await loadSubTab(tabID: targetTab.id, url: targetTab.url, force: !loadedTabs.contains(targetTab.id) && !loadingTabs.contains(targetTab.id))
                    }
                }
            } else {
                subTabs = []
                selectedTabID = link
                let cleaned = applySortExtraction(initial, for: link)
                if cleaned.isEmpty, let pid = Self.extractConfigProductID(from: link) {
                    configProductID = pid
                    let cfg = await API.productConfig(productID: pid, tabURL: link)
                    if !cfg.variants.isEmpty {
                        configVariants = cfg.variants
                    }
                }
                rowsByTab[link] = cleaned
                pageByTab[link] = 1
                hasMoreByTab[link] = !cleaned.isEmpty
            }
        } catch {
            if !(error is CancellationError) {
                failedTabs.insert(link)
                _ = await appState.handleAPIError(error)
            }
        }
    }

    private func loadSubTab(tabID: String, url: String, force: Bool) async {
        if !force && (loadedTabs.contains(tabID) || loadingTabs.contains(tabID)) { return }
        failedTabs.remove(tabID)
        loadingTabs.insert(tabID)
        defer {
            loadingTabs.remove(tabID)
        }
        pageByTab[tabID] = 1
        let chosenSort = selectedSortOption(for: tabID)
        let effectiveURL = (chosenSort?.url.isEmpty == false) ? chosenSort!.url : url
        do {
            let fetched: [HomeFeedRow]
            if effectiveURL == "/main/headline" {
                fetched = try await API.headlineFeed(page: 1)
            } else {
                let result = try await API.linkFeedWithMetadata(link: effectiveURL, page: 1)
                fetched = result.rows
                pageMetadataByTab[tabID] = result.metadata
            }
            let filtered = applySortExtraction(fetched, for: tabID)
            rowsByTab[tabID] = filtered
            hasMoreByTab[tabID] = !filtered.isEmpty
            loadedTabs.insert(tabID)
        } catch {
            if !(error is CancellationError) {
                failedTabs.insert(tabID)
                _ = await appState.handleAPIError(error)
            }
        }
    }

    private func loadMore(tabID: String, url: String) async {
        guard hasMoreByTab[tabID] != false,
              !loadingTabs.contains(tabID),
              !loadingMoreTabs.contains(tabID) else { return }
        loadingMoreTabs.insert(tabID)
        defer { loadingMoreTabs.remove(tabID) }
        let next = (pageByTab[tabID] ?? 1) + 1
        let chosenSort = selectedSortOption(for: tabID)
        let effectiveURL = (chosenSort?.url.isEmpty == false) ? chosenSort!.url : url
        let fetched: [HomeFeedRow]?
        if effectiveURL == "/main/headline" {
            fetched = try? await API.headlineFeed(page: next)
        } else {
            fetched = try? await API.linkFeed(link: effectiveURL, page: next)
        }
        if let fetched {
            let filtered = filterNonTabRows(SortBarExtractor.extract(from: fetched).filteredRows)
            let current = rowsByTab[tabID] ?? []
            var seen = Set(current.map(\.id))
            let unique = filtered.filter { seen.insert($0.id).inserted }
            rowsByTab[tabID] = current + unique
            hasMoreByTab[tabID] = !unique.isEmpty
            if unique.isEmpty {
                appState.showToast("没有更多内容了")
            } else {
                pageByTab[tabID] = next
            }
        }
    }

    private func normalizedComparisonKey(_ raw: String) -> String {
        Self.normalizedComparisonKey(raw)
    }

    private static func extractConfigProductID(from raw: String) -> String? {
        let lower = raw.lowercased()
        guard lower.contains("configlist") || lower.contains("product/config") else { return nil }
        let normalized = raw.replacingOccurrences(of: "#/", with: "/")
        let candidates = [normalized, normalized.removingPercentEncoding ?? normalized]
        for candidate in candidates {
            if let comp = URLComponents(string: candidate), let items = comp.queryItems {
                if let pid = items.first(where: { ["id", "productId", "product_id"].contains($0.name) })?.value,
                   !pid.isEmpty {
                    return pid
                }
                if let nested = items.first(where: { $0.name == "url" })?.value,
                   let nestedComp = URLComponents(string: nested),
                   let pid = nestedComp.queryItems?.first(where: { ["id", "productId", "product_id"].contains($0.name) })?.value,
                   !pid.isEmpty {
                    return pid
                }
            }
        }
        return nil
    }

    private static func normalizedComparisonKey(_ raw: String) -> String {
        API.pageTarget(from: raw).trimmingCharacters(in: CharacterSet(charactersIn: "/# "))
    }

    private func extractSubTabs(from items: [HomeFeedRow]) -> [HomeSection] {
        var collected: [HomeSection] = []
        var seenKeys = Set<String>()
        func appendSections(_ sections: [HomeSection]) {
            for sec in sections {
                let cleanTitle = sec.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanTitle.isEmpty else { continue }
                let key = "\(cleanTitle)|\(normalizedComparisonKey(sec.url))"
                if seenKeys.insert(key).inserted {
                    collected.append(sec)
                }
            }
        }
        for item in items {
            switch item {
            case let .linkBar(id, sections):
                if !id.hasPrefix("sortbar-"), !sections.isEmpty { appendSections(sections) }
            case let .columnTabs(_, sections):
                if !sections.isEmpty { appendSections(sections) }
            case let .linkList(_, sections):
                if !sections.isEmpty { appendSections(sections) }
            default:
                continue
            }
        }
        return collected
    }

    private func filterNonTabRows(_ items: [HomeFeedRow]) -> [HomeFeedRow] {
        items.filter { row in
            switch row {
            case .linkBar, .columnTabs, .linkList: return false
            default: return true
            }
        }
    }
}

public struct CoolPicView: View {
    public let initialTag: String

    @Environment(AppState.self) private var appState
    @State private var sortType = "recommend"
    @State private var scrolledSort: String? = "recommend"
    @State private var rowsBySort: [String: [HomeFeedRow]] = [:]
    @State private var loadedSorts: Set<String> = []
    @State private var loadingSorts: Set<String> = []
    @State private var loadingMoreSorts: Set<String> = []
    @State private var errorBySort: [String: String] = [:]
    @State private var pageBySort: [String: Int] = [:]
    @State private var hasMoreBySort: [String: Bool] = [:]
    @State private var hasInitialized = false

    private let sortOptions: [ChoiceChip] = [
        ChoiceChip(id: "recommend", title: "推荐"),
        ChoiceChip(id: "new", title: "最新"),
        ChoiceChip(id: "hot", title: "最热")
    ]

    public init(initialTag: String = "全部") { self.initialTag = initialTag }

    private var selectedChoice: ChoiceChip {
        sortOptions.first { $0.id == sortType } ?? sortOptions[0]
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    ForEach(sortOptions) { option in
                        coolPicPage(sort: option.id)
                            .containerRelativeFrame(.horizontal)
                            .frame(maxHeight: .infinity)
                            .id(option.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $scrolledSort)
            .scrollClipDisabled()
            .c001PageBackground()
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .c001MinimalBackButton(isActive: true)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ToolbarCategoryStrip(
                        items: sortOptions,
                        selection: selectedChoice,
                        titleProvider: \.title,
                        budget: ToolbarStripBudget(hasBackButton: true),
                        onSelect: { option in
                            withAnimation(.snappy(duration: 0.24)) {
                                sortType = option.id
                            }
                        },
                        onReselect: { option in
                            withAnimation(.snappy) {
                                proxy.scrollTo("coolpic-top-\(option.id)", anchor: .top)
                            }
                        }
                    )
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !appState.settings.hideHomePublishButton {
                    FloatingPublishButton(accessibilityLabel: "发布酷图") {
                        if appState.accounts.isLoggedIn {
                            appState.composeMode = .contextualFeed(
                                ComposeContextResolver.forCoolPic(tag: initialTag)
                            )
                        } else {
                            appState.showLoginSheet = true
                        }
                    }
                    .padding(.trailing, 16)
                    .padding(.bottom, 12)
                }
            }
            .onChange(of: scrolledSort) { _, newValue in
                if let newValue, newValue != sortType {
                    sortType = newValue
                }
            }
            .onChange(of: sortType) { _, newValue in
                appState.pageTabSelections["coolpic-\(initialTag)"] = newValue
                if scrolledSort != newValue {
                    withAnimation(.snappy(duration: 0.24)) {
                        scrolledSort = newValue
                    }
                }
                Task { await reload(sort: newValue, force: false) }
            }
            .task(id: initialTag) {
                if let saved = appState.pageTabSelections["coolpic-\(initialTag)"],
                   sortOptions.contains(where: { $0.id == saved }),
                   saved != sortType {
                    sortType = saved
                    scrolledSort = saved
                }
                guard !hasInitialized || loadedSorts.isEmpty else { return }
                hasInitialized = true
                await reload(sort: sortType, force: !loadedSorts.contains(sortType))
            }
        }
    }

    @ViewBuilder
    private func coolPicPage(sort: String) -> some View {
        let rows = rowsBySort[sort] ?? []
        let hasLoaded = loadedSorts.contains(sort)
        let isLoadingSort = loadingSorts.contains(sort)

        if isLoadingSort && rows.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = errorBySort[sort], rows.isEmpty {
            ContentUnavailableView {
                Label("加载失败", systemImage: "wifi.exclamationmark")
            } description: {
                Text(error)
            } actions: {
                Button("重试") {
                    Task { await reload(sort: sort, force: true) }
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !hasLoaded && rows.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if rows.isEmpty {
            ContentUnavailableView("暂无酷图内容", systemImage: "photo.on.rectangle.angled")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 10).id("coolpic-top-\(sort)")
                    LazyVStack(spacing: 10) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                            HomeRowRenderer(row: row)
                                .onAppear {
                                    ImagePipeline.shared.preheatRows(rows, from: idx)
                                    if idx >= rows.count - 8 { Task { await loadMore(sort: sort) } }
                                }
                        }
                    }
                    .padding(.bottom, 16)
                }
            }
            .refreshable {
                await reload(sort: sort, force: true)
            }
        }
    }

    private func reload(sort: String, force: Bool) async {
        if !force && loadedSorts.contains(sort) { return }
        loadingSorts.insert(sort)
        errorBySort[sort] = nil
        defer {
            loadingSorts.remove(sort)
        }
        pageBySort[sort] = 1
        do {
            if initialTag == "全部" && sort == "recommend" {
                let pageRows = try await API.pageFeed(pageName: "V11_FIND_COOLPIC", page: 1)
                if !pageRows.isEmpty {
                    rowsBySort[sort] = pageRows
                    hasMoreBySort[sort] = true
                    loadedSorts.insert(sort)
                    return
                }
            }
            let fetched = try await API.coolPic(tag: initialTag, type: sort, page: 1)
            rowsBySort[sort] = fetched
            hasMoreBySort[sort] = !fetched.isEmpty
            loadedSorts.insert(sort)
        } catch {
            guard !Task.isCancelled else { return }
            errorBySort[sort] = error.localizedDescription
            _ = await appState.handleAPIError(error)
        }
    }

    private func loadMore(sort: String) async {
        guard hasMoreBySort[sort] != false,
              !loadingSorts.contains(sort),
              !loadingMoreSorts.contains(sort) else { return }
        loadingMoreSorts.insert(sort)
        defer { loadingMoreSorts.remove(sort) }
        let next = (pageBySort[sort] ?? 1) + 1
        let fetched: [HomeFeedRow]?
        if initialTag == "全部" && sort == "recommend" {
            fetched = try? await API.pageFeed(pageName: "V11_FIND_COOLPIC", page: next)
        } else {
            fetched = try? await API.coolPic(tag: initialTag, type: sort, page: next)
        }
        if let fetched {
            let current = rowsBySort[sort] ?? []
            var seen = Set(current.map(\.id))
            let unique = fetched.filter { seen.insert($0.id).inserted }
            rowsBySort[sort] = current + unique
            hasMoreBySort[sort] = !unique.isEmpty
            if !unique.isEmpty { pageBySort[sort] = next }
        }
    }
}

// MARK: - Multi-SKU Product Compare Sheet

public struct ProductCompareSheet: View {
    public let productTitle: String
    public let variants: [ProductConfigVariant]
    @State private var sectionsByID: [String: [ProductSpecSection]]
    @State private var selectedIDs: [String]
    @State private var highlightDifferencesOnly = false
    @State private var isLoadingAll = false
    @Environment(\.dismiss) private var dismiss

    public init(
        productTitle: String,
        variants: [ProductConfigVariant],
        preloadedSectionsByID: [String: [ProductSpecSection]] = [:]
    ) {
        self.productTitle = productTitle
        self.variants = variants
        self._sectionsByID = State(initialValue: preloadedSectionsByID)
        self._selectedIDs = State(initialValue: Array(variants.prefix(3).map(\.id)))
    }

    private var comparedVariants: [ProductConfigVariant] {
        variants.filter { selectedIDs.contains($0.id) }
    }

    private struct CompareRow: Identifiable {
        let id: String
        let sectionTitle: String
        let label: String
        let values: [String: String]
        let isDifferent: Bool
    }

    private var compareRows: [CompareRow] {
        let active = comparedVariants
        guard !active.isEmpty else { return [] }
        var rows: [CompareRow] = []

        func appendRow(section: String, label: String, provider: (ProductConfigVariant) -> String) {
            var map: [String: String] = [:]
            var distinct = Set<String>()
            for v in active {
                let val = provider(v).trimmingCharacters(in: .whitespacesAndNewlines)
                let shown = val.isEmpty ? "-" : val
                map[v.id] = shown
                if shown != "-" { distinct.insert(shown) }
            }
            let isDiff = distinct.count > 1
            if highlightDifferencesOnly && !isDiff { return }
            rows.append(CompareRow(
                id: "\(section)-\(label)",
                sectionTitle: section,
                label: label,
                values: map,
                isDifferent: isDiff
            ))
        }

        appendRow(section: "概览", label: "参考价格") { $0.priceText }
        appendRow(section: "概览", label: "发布时间") { $0.releaseTime }
        appendRow(section: "概览", label: "配置要点") { $0.keywords }

        var sectionOrder: [String] = []
        var labelsBySection: [String: [String]] = [:]

        for v in active {
            if let detailed = sectionsByID[v.id], !detailed.isEmpty {
                for sec in detailed {
                    if !sectionOrder.contains(sec.title) {
                        sectionOrder.append(sec.title)
                    }
                    var list = labelsBySection[sec.title] ?? []
                    for item in sec.items where !list.contains(item.label) {
                        list.append(item.label)
                    }
                    labelsBySection[sec.title] = list
                }
            } else {
                let fallbackSec = "核心规格"
                if !sectionOrder.contains(fallbackSec) {
                    sectionOrder.append(fallbackSec)
                }
                var list = labelsBySection[fallbackSec] ?? []
                for item in v.specs where !list.contains(item.label) {
                    list.append(item.label)
                }
                labelsBySection[fallbackSec] = list
            }
        }

        for secTitle in sectionOrder {
            for label in labelsBySection[secTitle] ?? [] {
                appendRow(section: secTitle, label: label) { variant in
                    if let detailed = sectionsByID[variant.id],
                       let sec = detailed.first(where: { $0.title == secTitle }),
                       let entry = sec.items.first(where: { $0.label == label }) {
                        return entry.value
                    }
                    if let direct = variant.specs.first(where: { $0.label == label }) {
                        return direct.value
                    }
                    return "-"
                }
            }
        }

        return rows
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(variants) { variant in
                                let isSelected = selectedIDs.contains(variant.id)
                                Button {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        if isSelected {
                                            if selectedIDs.count > 1 {
                                                selectedIDs.removeAll { $0 == variant.id }
                                            }
                                        } else {
                                            selectedIDs.append(variant.id)
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                            .font(.caption)
                                        Text(variant.title)
                                            .font(.caption.weight(.semibold))
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(
                                        isSelected ? Color.accentColor.opacity(0.16) : Color(.tertiarySystemGroupedBackground),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 14)
                    }

                    HStack {
                        Text("已选 \(comparedVariants.count) 个版本对比")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Toggle("仅看差异项", isOn: $highlightDifferencesOnly.animation(.snappy))
                            .font(.caption.weight(.medium))
                            .fixedSize()
                    }
                    .padding(.horizontal, 14)
                }
                .padding(.vertical, 10)
                .background(Color(.secondarySystemGroupedBackground))

                if isLoadingAll && compareRows.isEmpty {
                    ProgressView("正在加载各版本完整规格…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView([.vertical, .horizontal]) {
                        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                            Section {
                                ForEach(compareRows) { row in
                                    HStack(alignment: .top, spacing: 0) {
                                        Text(row.label)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 96, alignment: .leading)
                                            .padding(10)

                                        ForEach(comparedVariants) { variant in
                                            let val = row.values[variant.id] ?? "-"
                                            Text(val)
                                                .font(.caption)
                                                .foregroundStyle(row.isDifferent ? Color.primary : Color.secondary)
                                                .fontWeight(row.isDifferent ? .semibold : .regular)
                                                .frame(width: 148, alignment: .leading)
                                                .padding(10)
                                        }
                                    }
                                    .background(row.isDifferent ? Color.accentColor.opacity(0.07) : Color.clear)
                                    .overlay(alignment: .bottom) {
                                        Divider().opacity(0.35)
                                    }
                                }
                            } header: {
                                HStack(spacing: 0) {
                                    Text("参数项")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 96, alignment: .leading)
                                        .padding(10)

                                    ForEach(comparedVariants) { variant in
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(variant.title)
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(Color.accentColor)
                                                .lineLimit(1)
                                            if !variant.priceText.isEmpty {
                                                Text(variant.priceText)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        .frame(width: 148, alignment: .leading)
                                        .padding(10)
                                    }
                                }
                                .background(.ultraThinMaterial)
                            }
                        }
                    }
                }
            }
            .c001PageBackground()
            .navigationTitle("\(productTitle) 参数对比")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                isLoadingAll = true
                for v in variants where !v.id.isEmpty && !v.id.hasPrefix("cfg-") && sectionsByID[v.id] == nil {
                    let loaded = await API.productConfigInfo(configID: v.id)
                    if !loaded.isEmpty {
                        sectionsByID[v.id] = loaded
                    }
                }
                isLoadingAll = false
            }
        }
    }
}

// MARK: - Card-Style Partition & Discovery Hub (分区与发现广场)

public struct ProductCategoryBrowserView: View {
    @MainActor private static var cachedGroups: [ProductCategoryGroup] = []

    public let initialCategory: String?

    @Environment(AppState.self) private var appState
    @Environment(\.zoomNamespace) private var zoomNamespace
    @State private var transitionSeed = UUID().uuidString
    @State private var groups: [ProductCategoryGroup]
    @State private var selectedGroupID: String
    @State private var scrolledGroupID: String?
    @State private var searchText = ""
    @State private var isLoading: Bool
    @State private var didRedirectChild = false

    public init(initialCategory: String? = nil) {
        self.initialCategory = initialCategory
        let cached = Self.cachedGroups
        let initialGroup = Self.matchingGroup(in: cached, for: initialCategory) ?? cached.first
        _groups = State(initialValue: cached)
        _selectedGroupID = State(initialValue: initialGroup?.id ?? "")
        _scrolledGroupID = State(initialValue: initialGroup?.id)
        _isLoading = State(initialValue: cached.isEmpty)
    }

    public static func cachedChildItem(for target: String?) -> HomeIconLink? {
        matchingChildItem(in: cachedGroups, for: target)
    }

    private static func matchingChildItem(in groups: [ProductCategoryGroup], for target: String?) -> HomeIconLink? {
        guard let raw = target?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        let clean = TopicItem.cleanTitle(raw).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return nil }

        // If target matches a top-level group title or ID, stay on the browser tab.
        if groups.contains(where: {
            let t = $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let gid = $0.id.lowercased()
            return t == clean || gid == clean || gid.hasSuffix("-\(clean)") || gid.contains("-\(clean)-")
        }) {
            return nil
        }

        // Exact child item title or URL tag match
        for grp in groups {
            if let exact = grp.items.first(where: { item in
                let itemTitle = TopicItem.cleanTitle(item.title).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if itemTitle == clean { return true }
                let itemURL = item.url.removingPercentEncoding?.lowercased() ?? item.url.lowercased()
                return itemURL.hasSuffix("/t/\(clean)") || itemURL.contains("title=\(clean)") || itemURL.contains("tag=\(clean)")
            }) {
                return exact
            }
        }

        // Partial child item title match (only if not matching a top-level group)
        if groups.contains(where: {
            let t = $0.title.lowercased()
            return t.contains(clean) || clean.contains(t)
        }) {
            return nil
        }
        for grp in groups {
            if let partial = grp.items.first(where: { item in
                let itemTitle = TopicItem.cleanTitle(item.title).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return !itemTitle.isEmpty && (itemTitle.contains(clean) || clean.contains(itemTitle))
            }) {
                return partial
            }
        }
        return nil
    }

    private static func matchingGroup(in groups: [ProductCategoryGroup], for target: String?) -> ProductCategoryGroup? {
        guard let raw = target?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        let clean = TopicItem.cleanTitle(raw).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return nil }

        // 1. Exact top-level group title match (e.g. "手机", "平板", "智能家居")
        if let exactGroup = groups.first(where: {
            $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == clean
        }) {
            return exactGroup
        }

        // 2. Top-level group ID match
        if let byGroupID = groups.first(where: {
            let gid = $0.id.lowercased()
            return gid == clean || gid.hasSuffix("-\(clean)") || gid.contains("-\(clean)-")
        }) {
            return byGroupID
        }

        // 3. Exact child item title or URL tag match inside a group (e.g. "路由器" under "智能家居")
        if let byExactChildItem = groups.first(where: { grp in
            grp.items.contains { item in
                let itemTitle = TopicItem.cleanTitle(item.title).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if itemTitle == clean { return true }
                let itemURL = item.url.removingPercentEncoding?.lowercased() ?? item.url.lowercased()
                return itemURL.hasSuffix("/t/\(clean)") || itemURL.contains("title=\(clean)") || itemURL.contains("tag=\(clean)")
            }
        }) {
            return byExactChildItem
        }

        // 4. Partial top-level group title match
        if let partialGroup = groups.first(where: {
            let title = $0.title.lowercased()
            return title.contains(clean) || clean.contains(title)
        }) {
            return partialGroup
        }

        // 5. Partial child item title match inside a group
        return groups.first(where: { grp in
            grp.items.contains { item in
                let itemTitle = TopicItem.cleanTitle(item.title).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return !itemTitle.isEmpty && (itemTitle.contains(clean) || clean.contains(itemTitle))
            }
        })
    }

    private var activeGroup: ProductCategoryGroup {
        groups.first { $0.id == selectedGroupID }
            ?? groups.first
            ?? ProductCategoryGroup(id: "default", title: "数码", items: [])
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchMatchedGroups: [ProductCategoryGroup] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !keyword.isEmpty else { return groups }
        return groups.compactMap { grp in
            let matched = grp.items.filter {
                $0.title.lowercased().contains(keyword) || $0.subtitle.lowercased().contains(keyword)
            }
            return matched.isEmpty ? nil : ProductCategoryGroup(id: grp.id, title: grp.title, logo: grp.logo, items: matched)
        }
    }

    public var body: some View {
        ScrollViewReader { proxy in
            Group {
                if isLoading && groups.isEmpty {
                    ScrollView {
                        ProgressView("正在加载数码品牌分类库…")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 120)
                    }
                    .scrollDismissesKeyboard(.immediately)
                    .scrollEdgeEffectStyle(.soft, for: .top)
                } else if groups.isEmpty {
                    ScrollView {
                        ContentUnavailableView("暂无数码分类数据", systemImage: "cpu")
                            .padding(.top, 80)
                    }
                    .scrollDismissesKeyboard(.immediately)
                    .scrollEdgeEffectStyle(.soft, for: .top)
                } else if isSearching {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(searchMatchedGroups) { grp in
                                Text("\(grp.title)（\(grp.items.count)）")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 16)
                                    .padding(.top, 4)

                                ForEach(grp.items) { item in
                                    categoryCardRow(item)
                                }
                            }
                        }
                        .padding(.vertical, 10)
                        .padding(.bottom, 16)
                        .contentShape(Rectangle())
                        .simultaneousGesture(
                            TapGesture().onEnded {
                                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            }
                        )
                    }
                    .scrollDismissesKeyboard(.immediately)
                    .scrollEdgeEffectStyle(.soft, for: .top)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 0) {
                            ForEach(groups) { grp in
                                ScrollView {
                                    VStack(spacing: 0) {
                                        Color.clear.frame(height: 0).id("pcat-top-\(grp.id)")
                                        LazyVStack(alignment: .leading, spacing: 10) {
                                            Text("\(grp.title)（共 \(grp.items.count) 项）")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 16)
                                                .padding(.top, 2)

                                            ForEach(grp.items) { item in
                                                categoryCardRow(item)
                                            }
                                        }
                                        .padding(.vertical, 10)
                                        .padding(.bottom, 16)
                                    }
                                    .contentShape(Rectangle())
                                    .simultaneousGesture(
                                        TapGesture().onEnded {
                                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                                        }
                                    )
                                }
                                .scrollDismissesKeyboard(.immediately)
                                .scrollEdgeEffectStyle(.soft, for: .top)
                                .containerRelativeFrame(.horizontal)
                                .frame(maxHeight: .infinity)
                                .id(grp.id)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.paging)
                    .scrollPosition(id: $scrolledGroupID)
                    .scrollClipDisabled()
                }
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .c001PageBackground()
            .navigationTitle(!isSearching && !groups.isEmpty ? "" : "数码品牌分类库")
            .navigationBarTitleDisplayMode(.inline)
            .c001MinimalBackButton(isActive: !isSearching && !groups.isEmpty)
            .animation(.snappy(duration: 0.24), value: !isSearching && !groups.isEmpty)
            .toolbar {
                if !isSearching && !groups.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        ToolbarCategoryStrip(
                            items: groups,
                            selection: activeGroup,
                            titleProvider: \.title,
                            budget: ToolbarStripBudget(hasBackButton: true),
                            onSelect: { grp in
                                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                                withAnimation(.snappy(duration: 0.24)) {
                                    selectedGroupID = grp.id
                                }
                            },
                            onReselect: { grp in
                                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                                withAnimation(.snappy) {
                                    proxy.scrollTo("pcat-top-\(grp.id)", anchor: .top)
                                }
                            }
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    }
                }
            }
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "搜索品牌或数码品类"
            )
            .searchPresentationToolbarBehavior(.avoidHidingContent)
            .onChange(of: scrolledGroupID) { _, next in
                if let next, next != selectedGroupID {
                    selectedGroupID = next
                }
            }
            .onChange(of: selectedGroupID) { _, next in
                if scrolledGroupID != next {
                    withAnimation(.snappy(duration: 0.24)) {
                        scrolledGroupID = next
                    }
                }
            }
            .task {
                if groups.isEmpty && !Self.cachedGroups.isEmpty {
                    groups = Self.cachedGroups
                    if !didRedirectChild,
                       let child = Self.matchingChildItem(in: Self.cachedGroups, for: initialCategory),
                       !child.url.lowercased().contains("/product/categorylist") {
                        didRedirectChild = true
                        isLoading = false
                        appState.replaceTopProductCategoryBrowser(with: child.url, title: child.title)
                        return
                    }
                    if let target = Self.matchingGroup(in: Self.cachedGroups, for: initialCategory) ?? Self.cachedGroups.first {
                        selectedGroupID = target.id
                        scrolledGroupID = target.id
                    }
                    isLoading = false
                    return
                }
                guard groups.isEmpty else {
                    if let target = Self.matchingGroup(in: groups, for: initialCategory), selectedGroupID != target.id {
                        selectedGroupID = target.id
                        scrolledGroupID = target.id
                    }
                    return
                }
                isLoading = true
                let loaded = (try? await API.productCategoryGroups()) ?? []
                if !loaded.isEmpty {
                    Self.cachedGroups = loaded
                }
                groups = loaded
                if !didRedirectChild,
                   let child = Self.matchingChildItem(in: loaded, for: initialCategory),
                   !child.url.lowercased().contains("/product/categorylist") {
                    didRedirectChild = true
                    isLoading = false
                    appState.replaceTopProductCategoryBrowser(with: child.url, title: child.title)
                    return
                }
                if let target = Self.matchingGroup(in: loaded, for: initialCategory) ?? loaded.first {
                    selectedGroupID = target.id
                    scrolledGroupID = target.id
                }
                isLoading = false
            }
        }
    }

    private func categoryCardRow(_ item: HomeIconLink) -> some View {
        let isWide = IconLinksScrollView.isWideIconURL(item.image)
        let sourceID = "pcat-card-\(transitionSeed)-\(item.id)"
        let subtitleText: String = {
            let parts = [item.subtitle, item.hotText]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            var unique: [String] = []
            for p in parts where !unique.contains(p) {
                unique.append(p)
            }
            return unique.joined(separator: " · ")
        }()

        return Button {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            appState.openRawLink(item.url, title: item.title, transitionID: sourceID)
        } label: {
            HStack(spacing: 12) {
                if !item.image.isEmpty {
                    RemoteImageView(
                        url: item.image,
                        maxPixelSize: 160,
                        contentMode: isWide ? .fit : .fill
                    )
                    .frame(width: 46, height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 46, height: 46)
                        .overlay {
                            Image(systemName: "cpu")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(TopicItem.cleanTitle(item.title))
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !subtitleText.isEmpty {
                        Text(subtitleText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(14)
            .c001CardStyle(cornerRadius: 20)
            .padding(.horizontal, 12)
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .applyZoomSource(id: sourceID, in: zoomNamespace, cornerRadius: 20)
        }
        .buttonStyle(.plain)
    }
}
