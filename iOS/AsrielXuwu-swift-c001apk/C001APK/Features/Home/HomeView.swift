import CoolapkKit
import SwiftUI

public struct HomeView: View {
    @Environment(AppState.self) private var appState
    @AppStorage(SettingsStore.categoryWheelVerticalOffsetRatioKey) private var wheelVerticalOffsetRatio: Double = 0.0
    @State private var viewModel = HomeFeedViewModel()
    @State private var followViewModel = FollowViewModel()
    @State private var selectedDisplayTab: HomeDisplayTab?
    @State private var scrolledDisplayTab: HomeDisplayTab?
    @State private var pendingAlignmentTab: HomeDisplayTab?
    @State private var didAttemptInitialTabResync = false
    @State private var showTabEditor = false
    @State private var fabState = HomeFabState()
    @State private var currentSafeAreaBottom: CGFloat = 0
    @State private var lastRootBottomInset: CGFloat = 0
    @State private var isHoldingTabInsetForReturn = false
    @State private var holdReleaseTask: Task<Void, Never>?
    @State private var avatarLongPressHapticTick = 0
    @State private var menuAvatarsByUID: [String: UIImage] = [:]
    @State private var isWheelFocused = false
    @State private var homeContainerHeight: CGFloat = 680

    public init() {}

    private func pageID(for displayTab: HomeDisplayTab) -> String {
        if case .builtin(.follow) = displayTab {
            return "follow-\(followViewModel.segment.rawValue)"
        }
        return displayTab.id
    }

    public var body: some View {
        let displayTabs: [HomeDisplayTab] = appState.settings.homeTabConfig.visibleDisplayTabs
        let resolvedInitialTab: HomeDisplayTab = {
            if let savedID = appState.homeSelectedDisplayTabID,
               let matched = displayTabs.first(where: { $0.id == savedID }) {
                return matched
            }
            return displayTabs.first ?? .builtin(.feed)
        }()
        let activeDisplayTab: HomeDisplayTab = {
            if let selectedDisplayTab, displayTabs.contains(selectedDisplayTab) {
                return selectedDisplayTab
            }
            return resolvedInitialTab
        }()
        let activeDisplayIndex = displayTabs.firstIndex(of: activeDisplayTab) ?? 0
        let shouldPreserveTabInset = !appState.homeNavigationPath.isEmpty || isHoldingTabInsetForReturn || appState.isTabBarHidden(for: .home)
        let missingTabInset = shouldPreserveTabInset ? max(0, lastRootBottomInset - currentSafeAreaBottom) : 0
        let wheelKey = activeWheelKey(for: activeDisplayTab)

        ScrollViewReader { proxy in
            homeHorizontalPager(
                displayTabs: displayTabs,
                activeDisplayTab: activeDisplayTab,
                activeDisplayIndex: activeDisplayIndex
            )
            .c001PageBackground()
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .onGeometryChange(for: CGFloat.self) { geo in
                geo.safeAreaInsets.bottom
            } action: { _, newBottom in
                currentSafeAreaBottom = newBottom
                if appState.homeNavigationPath.isEmpty && !appState.isTabBarHidden(for: .home) && !isHoldingTabInsetForReturn {
                    lastRootBottomInset = newBottom
                }
                if isHoldingTabInsetForReturn && newBottom >= lastRootBottomInset - 2 {
                    holdReleaseTask?.cancel()
                    holdReleaseTask = nil
                    isHoldingTabInsetForReturn = false
                }
            }
            .onChange(of: appState.isTabBarHidden(for: .home)) { wasHidden, isHidden in
                if wasHidden && !isHidden {
                    holdReleaseTask?.cancel()
                    isHoldingTabInsetForReturn = true
                    holdReleaseTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(400))
                        guard !Task.isCancelled else { return }
                        isHoldingTabInsetForReturn = false
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { geo in
                geo.size.height
            } action: { _, newHeight in
                if newHeight > 1 {
                    homeContainerHeight = newHeight
                }
            }
            .onChange(of: wheelKey) { _, _ in
                if isWheelFocused {
                    isWheelFocused = false
                }
            }
            .onDisappear {
                holdReleaseTask?.cancel()
                holdReleaseTask = nil
                isWheelFocused = false
            }
            .overlay(alignment: .bottomTrailing) {
                if !appState.settings.hideHomePublishButton {
                    FloatingPublishButton {
                        if appState.accounts.isLoggedIn {
                            appState.composeMode = currentHomePublishMode(for: activeDisplayTab)
                        } else {
                            appState.showLoginSheet = true
                        }
                    }
                    .padding(.trailing, 16)
                    .padding(.bottom, 12 + missingTabInset)
                    .zIndex(50)
                }
            }
            .overlay {
                if !wheelKey.isEmpty {
                    CategoryWheelFocusScrim(isFocused: isWheelFocused)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                let minWheelBottomInset = 12 + missingTabInset + (appState.settings.hideHomePublishButton ? 0 : 58)
                let itemCount = wheelItemCount(for: activeDisplayTab)
                let compactHeight = WheelHostView.compactWheelHeight(itemCount: itemCount, maxAvailableHeight: homeContainerHeight)
                let wheelBottomInset = CategoryWheelLayout.bottomPadding(
                    containerHeight: homeContainerHeight,
                    wheelHeight: compactHeight,
                    minBottomInset: minWheelBottomInset,
                    verticalRatio: wheelVerticalOffsetRatio
                )
                let focusBounds = CategoryWheelLayout.focusVerticalBounds(
                    containerHeight: homeContainerHeight,
                    wheelHeight: compactHeight,
                    bottomPadding: wheelBottomInset,
                    minBottomInset: minWheelBottomInset
                )
                Group {
                    if !wheelKey.isEmpty {
                        homeBottomWheel(
                            for: activeDisplayTab,
                            proxy: proxy,
                            focusAbove: focusBounds.above,
                            focusBelow: focusBounds.below
                        )
                        .transition(
                            .opacity
                                .combined(with: .scale(scale: 0.84, anchor: .bottomTrailing))
                                .combined(with: .offset(y: 10))
                        )
                    }
                }
                .animation(.spring(response: 0.36, dampingFraction: 0.85), value: wheelKey)
                .padding(.trailing, 16)
                .padding(.bottom, wheelBottomInset)
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    homeAvatarMenuButton
                }

                ToolbarSpacer(.fixed, placement: .topBarLeading)

                ToolbarItem(placement: .topBarLeading) {
                    ToolbarCategoryStrip(
                        items: displayTabs,
                        selection: activeDisplayTab,
                        titleProvider: \.title,
                        budget: ToolbarStripBudget(
                            hasBackButton: false,
                            extraLeadingWidth: 66,
                            trailingIconCount: 1
                        ),
                        onSelect: { tab in
                            withAnimation(.snappy(duration: 0.24)) {
                                pendingAlignmentTab = nil
                                selectedDisplayTab = tab
                            }
                        },
                        onReselect: { tab in
                            withAnimation(.snappy) {
                                proxy.scrollTo("home-top-\(tab.id)", anchor: .top)
                                fabState.expandForScrollToTop(pageID: tab.id)
                            }
                        }
                    )
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        appState.push(.messages)
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "bell")
                            if appState.hasUnreadMessages {
                                Circle()
                                    .fill(.red)
                                    .frame(width: 8, height: 8)
                                    .offset(x: 3, y: -2)
                            }
                        }
                    }
                    .accessibilityLabel("消息")
                }
            }
            .sheet(isPresented: $showTabEditor) {
                HomeTabsEditorSheet()
            }
            .onChange(of: displayTabs) { _, newTabs in
                if let current = selectedDisplayTab, !newTabs.contains(current) {
                    let fallback = newTabs.first ?? .builtin(.feed)
                    pendingAlignmentTab = nil
                    selectedDisplayTab = fallback
                    scrolledDisplayTab = fallback
                } else if let current = selectedDisplayTab, current != newTabs.first {
                    pendingAlignmentTab = current
                    didAttemptInitialTabResync = false
                }
            }
            .onChange(of: scrolledDisplayTab) { _, newTab in
                if let pending = pendingAlignmentTab, newTab != pending {
                    return
                }
                if let newTab, newTab != selectedDisplayTab, displayTabs.contains(newTab) {
                    pendingAlignmentTab = nil
                    selectedDisplayTab = newTab
                }
            }
            .onChange(of: activeDisplayTab) { _, newTab in
                appState.homeSelectedDisplayTabID = newTab.id
                if case let .builtin(builtin) = newTab {
                    appState.homeSelectedTab = builtin
                }
                fabState.syncForActivePage(pageID: pageID(for: newTab))
                if scrolledDisplayTab != newTab {
                    withAnimation(.snappy(duration: 0.24)) {
                        scrolledDisplayTab = newTab
                    }
                }
            }
            .onChange(of: followViewModel.segment) { _, _ in
                if case .builtin(.follow) = activeDisplayTab {
                    fabState.syncForActivePage(pageID: pageID(for: activeDisplayTab))
                }
            }
            .onChange(of: appState.settings.autoExpandCategoryWheelOnScroll) { _, enabled in
                fabState.syncAutoExpandWheel(enabled, activePageID: pageID(for: activeDisplayTab))
            }
            .task(id: appState.accounts.accounts.map { "\($0.uid)|\($0.avatar)" }.joined(separator: ",")) {
                for account in appState.accounts.accounts where !account.avatar.isEmpty {
                    if let cached = ImagePipeline.cachedImageSync(urlString: account.avatar, maxPixelSize: 120)
                        ?? ImagePipeline.cachedAnyImageSync(urlString: account.avatar) {
                        menuAvatarsByUID[account.uid] = Self.circularMenuAvatar(cached.image)
                    } else if let loaded = await ImagePipeline.shared.loadImage(urlString: account.avatar, maxPixelSize: 120) {
                        guard !Task.isCancelled else { return }
                        menuAvatarsByUID[account.uid] = Self.circularMenuAvatar(loaded.image)
                    }
                }
            }
            .onAppear {
                let target = resolvedInitialTab
                if selectedDisplayTab != target {
                    selectedDisplayTab = target
                }
                if scrolledDisplayTab != target {
                    scrolledDisplayTab = target
                }
                if target != displayTabs.first {
                    pendingAlignmentTab = target
                    didAttemptInitialTabResync = false
                } else {
                    pendingAlignmentTab = nil
                }
                fabState.syncAutoExpandWheel(
                    appState.settings.autoExpandCategoryWheelOnScroll,
                    activePageID: pageID(for: target)
                )
            }
            .task(id: "\(appState.isSessionBootstrapped)|\(appState.settings.onboardingCompleted)") {
                guard appState.isSessionBootstrapped,
                      appState.settings.onboardingCompleted,
                      !appState.didSyncServerTabsThisLaunch else { return }
                appState.didSyncServerTabsThisLaunch = true
                guard let fetched = try? await API.homeTabChannels(), !fetched.isEmpty else { return }
                var config = appState.settings.homeTabConfig
                config.didAutoFetchServerTabs = true
                let result = HomeTabConfiguration.mergeServerTabs(
                    fetched,
                    into: &config.serverTabs,
                    hiddenIDs: &config.hiddenServerTabIDs,
                    defaultHidden: false
                )
                if result.hasChanges || config != appState.settings.homeTabConfig {
                    appState.settings.homeTabConfig = config
                }
            }
            .task(id: "\(appState.isSessionBootstrapped)|\(appState.settings.onboardingCompleted)|\(appState.sessionVersion)|\(appState.settings.enableCloudFollowLoad)|\(activeDisplayTab.id)|\(followViewModel.segment.rawValue)") {
                guard appState.isSessionBootstrapped, appState.settings.onboardingCompleted else { return }
                switch activeDisplayTab {
                case let .builtin(tab):
                    if tab == .follow {
                        await followViewModel.loadInitial(segment: followViewModel.segment, appState: appState)
                    } else {
                        await viewModel.loadInitial(tab: tab, appState: appState)
                    }
                case let .server(sTab):
                    await viewModel.loadInitialServerTab(sTab, appState: appState)
                }
            }
            .onChange(of: appState.feedRefreshTrigger) { _, _ in
                guard appState.settings.onboardingCompleted else { return }
                Task {
                    switch activeDisplayTab {
                    case let .builtin(tab):
                        if tab == .follow {
                            await followViewModel.loadInitial(segment: followViewModel.segment, appState: appState, force: true)
                        } else {
                            await viewModel.loadInitial(tab: tab, appState: appState, force: true)
                        }
                    case let .server(sTab):
                        await viewModel.loadInitialServerTab(sTab, appState: appState, force: true)
                    }
                }
            }
            .onChange(of: appState.homeDoubleTapTrigger) { _, _ in
                withAnimation(.snappy) {
                    if case .builtin(.follow) = activeDisplayTab {
                        proxy.scrollTo("follow-top-\(followViewModel.segment.rawValue)", anchor: .top)
                    } else {
                        proxy.scrollTo("home-top-\(activeDisplayTab.id)", anchor: .top)
                    }
                    fabState.expandForScrollToTop(pageID: pageID(for: activeDisplayTab))
                }
                Task {
                    switch activeDisplayTab {
                    case let .builtin(tab):
                        if tab == .follow {
                            await followViewModel.loadInitial(segment: followViewModel.segment, appState: appState, force: true)
                        } else {
                            await viewModel.loadInitial(tab: tab, appState: appState, force: true)
                        }
                    case let .server(sTab):
                        await viewModel.loadInitialServerTab(sTab, appState: appState, force: true)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func homeHorizontalPager(
        displayTabs: [HomeDisplayTab],
        activeDisplayTab: HomeDisplayTab,
        activeDisplayIndex: Int
    ) -> some View {
        ScrollViewReader { horizontalProxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(Array(displayTabs.enumerated()), id: \.element) { tabIdx, dTab in
                        homePagerSlot(
                            tabIdx: tabIdx,
                            dTab: dTab,
                            activeDisplayTab: activeDisplayTab,
                            activeDisplayIndex: activeDisplayIndex
                        )
                        .containerRelativeFrame(.horizontal)
                        .frame(maxHeight: .infinity)
                        .id(dTab)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $scrolledDisplayTab)
            .scrollClipDisabled()
            .onScrollGeometryChange(for: HomePagerGeometry.self) { geo in
                HomePagerGeometry(
                    containerWidth: geo.containerSize.width,
                    contentWidth: geo.contentSize.width,
                    offsetX: geo.contentOffset.x + geo.contentInsets.leading
                )
            } action: { _, pagerGeo in
                syncInitialHorizontalPage(pagerGeo: pagerGeo, displayTabs: displayTabs, proxy: horizontalProxy)
            }
        }
    }

    @ViewBuilder
    private func homePagerSlot(
        tabIdx: Int,
        dTab: HomeDisplayTab,
        activeDisplayTab: HomeDisplayTab,
        activeDisplayIndex: Int
    ) -> some View {
        if abs(tabIdx - activeDisplayIndex) <= 1 {
            switch dTab {
            case let .builtin(tab):
                tabContent(for: tab, activeDisplayTab: activeDisplayTab)
            case let .server(sTab):
                serverTabContent(for: sTab, activeDisplayTab: activeDisplayTab)
            }
        } else {
            Color.clear
        }
    }

    private func preheatUpcomingMedia(in rows: [HomeFeedRow], from index: Int) {
        ImagePipeline.shared.preheatRows(rows, from: index)
    }

    private func activeWheelKey(for displayTab: HomeDisplayTab) -> String {
        guard case let .builtin(builtinTab) = displayTab else { return "" }
        if builtinTab == .follow {
            return "follow-\(FollowSegment.allCases.count)"
        }
        if let subs = viewModel.subCategoriesByTab[builtinTab], subs.count > 1 {
            return "\(builtinTab.rawValue)-\(subs.count)"
        }
        return ""
    }

    private func wheelItemCount(for displayTab: HomeDisplayTab) -> Int {
        guard case let .builtin(builtinTab) = displayTab else { return 0 }
        if builtinTab == .follow {
            return FollowSegment.allCases.count
        }
        return viewModel.subCategoriesByTab[builtinTab]?.count ?? 0
    }

    @ViewBuilder
    private func homeBottomWheel(
        for displayTab: HomeDisplayTab,
        proxy: ScrollViewProxy,
        focusAbove: CGFloat,
        focusBelow: CGFloat
    ) -> some View {
        if case let .builtin(builtinTab) = displayTab {
            if builtinTab == .follow {
                followSegmentWheel(proxy: proxy, focusAbove: focusAbove, focusBelow: focusBelow)
                    .id(builtinTab)
            } else if let subCategories = viewModel.subCategoriesByTab[builtinTab], subCategories.count > 1 {
                subCategoryWheel(
                    categories: subCategories,
                    for: builtinTab,
                    proxy: proxy,
                    focusAbove: focusAbove,
                    focusBelow: focusBelow
                )
                .id(builtinTab)
            }
        }
    }

    private func followSegmentWheel(proxy: ScrollViewProxy, focusAbove: CGFloat, focusBelow: CGFloat) -> some View {
        CategoryWheelDock(
            items: FollowSegment.allCases,
            selection: followViewModel.segment,
            titleProvider: { $0.rawValue },
            isEdgeMinimized: fabState.isWheelEdgeMinimized,
            maxExpandedHeight: homeContainerHeight,
            availableFocusAbove: focusAbove,
            availableFocusBelow: focusBelow,
            verticalRatio: wheelVerticalOffsetRatio,
            onSelect: { seg in
                withAnimation(.snappy(duration: 0.24)) {
                    followViewModel.segment = seg
                }
            },
            onReselect: { seg in
                withAnimation(.snappy) {
                    proxy.scrollTo("follow-top-\(seg.rawValue)", anchor: .top)
                    fabState.expandForScrollToTop(pageID: "follow-\(seg.rawValue)")
                }
            },
            onFocusChanged: { focused in
                isWheelFocused = focused
            },
            onExpandFromEdge: {
                fabState.expandWheel(pageID: "follow-\(followViewModel.segment.rawValue)")
            },
            onMinimizeToEdge: {
                fabState.minimizeWheel(pageID: "follow-\(followViewModel.segment.rawValue)")
            }
        )
    }

    private func subCategoryWheel(
        categories: [HomeSection],
        for tab: HomeTabType,
        proxy: ScrollViewProxy,
        focusAbove: CGFloat,
        focusBelow: CGFloat
    ) -> some View {
        CategoryWheelDock(
            items: categories,
            selection: viewModel.selectedSubCategoryByTab[tab],
            titleProvider: \.title,
            isEdgeMinimized: fabState.isWheelEdgeMinimized,
            maxExpandedHeight: homeContainerHeight,
            availableFocusAbove: focusAbove,
            availableFocusBelow: focusBelow,
            verticalRatio: wheelVerticalOffsetRatio,
            onSelect: { item in
                fabState.expandForScrollToTop(pageID: HomeDisplayTab.builtin(tab).id)
                Task { await viewModel.selectSubCategory(item, for: tab, appState: appState) }
            },
            onReselect: { _ in
                withAnimation(.snappy) {
                    proxy.scrollTo("home-top-\(HomeDisplayTab.builtin(tab).id)", anchor: .top)
                    fabState.expandForScrollToTop(pageID: HomeDisplayTab.builtin(tab).id)
                }
            },
            onFocusChanged: { focused in
                isWheelFocused = focused
            },
            onExpandFromEdge: {
                fabState.expandWheel(pageID: HomeDisplayTab.builtin(tab).id)
            },
            onMinimizeToEdge: {
                fabState.minimizeWheel(pageID: HomeDisplayTab.builtin(tab).id)
            }
        )
    }

    @ViewBuilder
    private var homeAvatarMenuButton: some View {
        Menu {
            Section("快捷功能") {
                Button {
                    appState.push(.page(link: "/main/headline", title: "头条"))
                } label: {
                    Label("头条", systemImage: "newspaper")
                }

                Button {
                    showTabEditor = true
                } label: {
                    Label("编辑主页分类", systemImage: "slider.horizontal.3")
                }
            }

            Section("我的内容") {
                Button {
                    appState.push(.followFeed())
                } label: {
                    Label("我的关注（动态与板块）", systemImage: "person.2")
                }

                Button {
                    appState.push(.favorites())
                } label: {
                    Label("我的收藏", systemImage: "star")
                }

                Button {
                    appState.push(.history())
                } label: {
                    Label("浏览历史", systemImage: "clock")
                }

                Button {
                    appState.push(.localFollowList())
                } label: {
                    Label(appState.accounts.isLoggedIn ? "悄悄关注" : "本机关注", systemImage: "person.badge.shield.checkmark")
                }

                Button {
                    appState.push(.myRecentVisits())
                } label: {
                    Label("我的常去", systemImage: "location")
                }

                Button {
                    appState.push(.myLikes())
                } label: {
                    Label("我的赞", systemImage: "hand.thumbsup")
                }

                Button {
                    appState.push(.myReplies())
                } label: {
                    Label("我的回复", systemImage: "bubble.left.and.bubble.right")
                }
            }

            if !appState.accounts.accounts.isEmpty {
                Section("切换账号") {
                    ForEach(appState.accounts.accounts) { account in
                        let isCurrent = (appState.accounts.activeUID == account.uid && !account.needsRelogin)
                        Button {
                            if account.needsRelogin {
                                appState.showLoginSheet = true
                            } else if !isCurrent {
                                Task {
                                    do {
                                        try await appState.accounts.switchTo(uid: account.uid)
                                        appState.notifyAccountSessionChanged()
                                        appState.showToast("已切换到 \(account.displayName)")
                                    } catch {
                                        appState.showToast(error.localizedDescription)
                                    }
                                }
                            }
                        } label: {
                            HStack {
                                if let preRendered = menuAvatarsByUID[account.uid] {
                                    Image(uiImage: preRendered)
                                } else if let cached = ImagePipeline.cachedImageSync(urlString: account.avatar, maxPixelSize: 120)
                                    ?? ImagePipeline.cachedAnyImageSync(urlString: account.avatar) {
                                    Image(uiImage: Self.circularMenuAvatar(cached.image))
                                } else {
                                    Image(systemName: "person.crop.circle")
                                }
                                Text(isCurrent ? "\(account.displayName)（当前）" : account.displayName)
                            }
                        }
                    }

                    Button {
                        appState.push(.accounts())
                    } label: {
                        Label("账号管理", systemImage: "person.2.badge.key")
                    }
                }
            }
        } label: {
            if let active = appState.accounts.activeAccount {
                let avatarURL = appState.currentUserProfile?.avatar ?? active.avatar
                AvatarView(url: avatarURL, size: 28)
            } else {
                Image(systemName: "person.crop.circle")
            }
        } primaryAction: {
            if let active = appState.accounts.activeAccount {
                let avatarURL = appState.currentUserProfile?.avatar ?? active.avatar
                appState.push(.user(
                    uid: active.uid,
                    initialUsername: appState.currentUserProfile?.username ?? active.displayName,
                    initialAvatar: avatarURL,
                    transitionID: nil
                ))
            } else {
                appState.showLoginSheet = true
            }
        }
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.35).onEnded { _ in
                avatarLongPressHapticTick &+= 1
            }
        )
        .sensoryFeedback(.impact(weight: .medium), trigger: avatarLongPressHapticTick)
        .accessibilityLabel(appState.accounts.isLoggedIn ? "个人主页" : "登录")
    }

    private static func circularMenuAvatar(_ image: UIImage) -> UIImage {
        let size = CGSize(width: 24, height: 24)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            UIBezierPath(ovalIn: CGRect(origin: .zero, size: size)).addClip()
            image.draw(in: CGRect(origin: .zero, size: size))
        }.withRenderingMode(.alwaysOriginal)
    }

    @ViewBuilder
    private func tabContent(for tab: HomeTabType, activeDisplayTab: HomeDisplayTab) -> some View {
        if tab == .follow {
            let activeSeg = followViewModel.segment
            FollowSegmentPageView(
                viewModel: followViewModel,
                seg: activeSeg,
                isActivePage: HomeDisplayTab.builtin(.follow) == activeDisplayTab,
                onScrollMetrics: { oldMetrics, newMetrics in
                    fabState.recordScroll(
                        pageID: "follow-\(activeSeg.rawValue)",
                        oldOffset: oldMetrics.offset,
                        newOffset: newMetrics.offset,
                        isAtBottom: newMetrics.isAtBottom,
                        isActivePage: HomeDisplayTab.builtin(.follow) == activeDisplayTab
                    )
                }
            )
        } else {
            let rows = viewModel.rowsByTab[tab] ?? []
            let isLoading = viewModel.loadingTabs.contains(tab)
            let hasLoaded = viewModel.loadedTabs.contains(tab)

            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 10).id("home-top-\(HomeDisplayTab.builtin(tab).id)")
                    LazyVStack(spacing: 10) {
                        if (!hasLoaded || isLoading) && rows.isEmpty {
                            ProgressView()
                                .frame(maxWidth: .infinity, minHeight: 280)
                                .padding(.vertical, 48)
                        } else if let error = viewModel.errorByTab[tab], rows.isEmpty {
                            ContentUnavailableView {
                                Label("加载失败", systemImage: "wifi.exclamationmark")
                            } description: {
                                Text(error)
                            } actions: {
                                Button("重试") {
                                    Task { await viewModel.loadInitial(tab: tab, appState: appState, force: true) }
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            .frame(maxWidth: .infinity, minHeight: 280)
                            .padding(.vertical, 32)
                        } else if rows.isEmpty {
                            ContentUnavailableView("暂无内容", systemImage: "tray")
                                .frame(maxWidth: .infinity, minHeight: 280)
                                .padding(.vertical, 32)
                        } else {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                HomeRowRenderer(row: row)
                                    .onAppear {
                                        preheatUpcomingMedia(in: rows, from: index)
                                        if index >= rows.count - 8 {
                                            Task { await viewModel.loadMore(tab: tab, appState: appState) }
                                        }
                                    }
                            }

                            if viewModel.loadingMoreTabs.contains(tab) {
                                ProgressView()
                                    .padding(.vertical, 16)
                            }
                        }
                    }
                    .padding(.bottom, 16)
                }
                .background {
                    ActiveContentScrollViewBinder(
                        isActive: HomeDisplayTab.builtin(tab) == activeDisplayTab
                    )
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                }
            }
            .onScrollGeometryChange(for: VerticalScrollMetrics.self) { geo in
                VerticalScrollMetrics(geometry: geo)
            } action: { oldMetrics, newMetrics in
                fabState.recordScroll(
                    pageID: HomeDisplayTab.builtin(tab).id,
                    oldOffset: oldMetrics.offset,
                    newOffset: newMetrics.offset,
                    isAtBottom: newMetrics.isAtBottom,
                    isActivePage: HomeDisplayTab.builtin(tab) == activeDisplayTab
                )
            }
            .refreshable {
                await viewModel.loadInitial(tab: tab, appState: appState, force: true)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
    }
    @ViewBuilder
    private func serverTabContent(for tab: ServerHomeTab, activeDisplayTab: HomeDisplayTab) -> some View {
        let rows = viewModel.serverRowsByID[tab.id] ?? []
        let isLoading = viewModel.loadingServerTabIDs.contains(tab.id)
        let errorMessage = viewModel.errorByServerTabID[tab.id]

        ScrollView {
            VStack(spacing: 0) {
                Color.clear.frame(height: 10).id("home-top-\(HomeDisplayTab.server(tab).id)")
                LazyVStack(spacing: 10) {
                    if isLoading && rows.isEmpty {
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 280)
                            .padding(.vertical, 48)
                    } else if let errorMessage, rows.isEmpty {
                        ContentUnavailableView {
                            Label("加载失败", systemImage: "wifi.exclamationmark")
                        } description: {
                            Text(errorMessage)
                        } actions: {
                            Button("重试") {
                                Task { await viewModel.loadInitialServerTab(tab, appState: appState, force: true) }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity, minHeight: 280)
                        .padding(.vertical, 32)
                    } else if rows.isEmpty {
                        ContentUnavailableView("暂无内容", systemImage: "tray")
                            .frame(maxWidth: .infinity, minHeight: 280)
                            .padding(.vertical, 32)
                    } else {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            HomeRowRenderer(row: row)
                                .onAppear {
                                    preheatUpcomingMedia(in: rows, from: index)
                                    if index >= rows.count - 8 {
                                        Task { await viewModel.loadMoreServerTab(tab, appState: appState) }
                                    }
                                }
                        }
                        if viewModel.loadingMoreServerTabIDs.contains(tab.id) {
                            ProgressView()
                                .padding(.vertical, 16)
                        }
                    }
                }
                .padding(.bottom, 16)
            }
            .background {
                ActiveContentScrollViewBinder(
                    isActive: HomeDisplayTab.server(tab) == activeDisplayTab
                )
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            }
        }
        .onScrollGeometryChange(for: VerticalScrollMetrics.self) { geo in
            VerticalScrollMetrics(geometry: geo)
        } action: { oldMetrics, newMetrics in
            fabState.recordScroll(
                pageID: HomeDisplayTab.server(tab).id,
                oldOffset: oldMetrics.offset,
                newOffset: newMetrics.offset,
                isAtBottom: newMetrics.isAtBottom,
                isActivePage: HomeDisplayTab.server(tab) == activeDisplayTab
            )
        }
        .refreshable {
            await viewModel.loadInitialServerTab(tab, appState: appState, force: true)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
    }

    private struct HomePagerGeometry: Equatable {
        let containerWidth: CGFloat
        let contentWidth: CGFloat
        let offsetX: CGFloat
    }

    private func syncInitialHorizontalPage(
        pagerGeo: HomePagerGeometry,
        displayTabs: [HomeDisplayTab],
        proxy: ScrollViewProxy
    ) {
        guard let targetTab = pendingAlignmentTab,
              pagerGeo.containerWidth > 0,
              let targetIndex = displayTabs.firstIndex(of: targetTab) else { return }
        let expectedX = CGFloat(targetIndex) * pagerGeo.containerWidth
        guard pagerGeo.contentWidth >= expectedX + pagerGeo.containerWidth - 2 else { return }
        if abs(pagerGeo.offsetX - expectedX) <= 2 {
            pendingAlignmentTab = nil
            return
        }
        var tx = Transaction(animation: nil)
        tx.disablesAnimations = true
        withTransaction(tx) {
            proxy.scrollTo(targetTab, anchor: .leading)
        }
        guard !didAttemptInitialTabResync else { return }
        didAttemptInitialTabResync = true
        Task { @MainActor in
            var resetTx = Transaction(animation: nil)
            resetTx.disablesAnimations = true
            withTransaction(resetTx) {
                if pendingAlignmentTab == targetTab {
                    scrolledDisplayTab = nil
                }
            }
            await Task.yield()
            guard pendingAlignmentTab == targetTab else { return }
            var jumpTx = Transaction(animation: nil)
            jumpTx.disablesAnimations = true
            withTransaction(jumpTx) {
                scrolledDisplayTab = targetTab
                proxy.scrollTo(targetTab, anchor: .leading)
            }
            try? await Task.sleep(for: .milliseconds(350))
            if pendingAlignmentTab == targetTab {
                pendingAlignmentTab = nil
            }
        }
    }
}

struct HomeTabsEditorSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var draftDisplayTabs: [HomeDisplayTab] = []
    @State private var draftHidden: Set<HomeTabType> = []
    @State private var draftHiddenServerIDs: Set<String> = []
    @State private var isFetchingServerTabs = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(draftDisplayTabs) { dTab in
                        switch dTab {
                        case let .builtin(tab):
                            HStack {
                                Image(systemName: tab == .feed ? "checkmark.circle.fill" : (draftHidden.contains(tab) ? "circle" : "checkmark.circle.fill"))
                                    .foregroundStyle(tab == .feed || !draftHidden.contains(tab) ? Color.accentColor : Color.secondary)
                                    .onTapGesture {
                                        guard tab != .feed else { return }
                                        if draftHidden.contains(tab) {
                                            draftHidden.remove(tab)
                                        } else {
                                            draftHidden.insert(tab)
                                        }
                                    }
                                Text(tab.label)
                                Spacer()
                                if tab == .feed {
                                    Text("固定显示")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .deleteDisabled(true)
                        case let .server(sTab):
                            let isVisible = !draftHiddenServerIDs.contains(sTab.id)
                            HStack {
                                Image(systemName: isVisible ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(isVisible ? Color.accentColor : Color.secondary)
                                    .onTapGesture {
                                        if draftHiddenServerIDs.contains(sTab.id) {
                                            draftHiddenServerIDs.remove(sTab.id)
                                        } else {
                                            draftHiddenServerIDs.insert(sTab.id)
                                        }
                                    }
                                Text(sTab.title)
                                Spacer()
                                Text("服务端")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onMove { indices, newOffset in
                        draftDisplayTabs.move(fromOffsets: indices, toOffset: newOffset)
                    }
                    .onDelete { indices in
                        for idx in indices.sorted(by: >) {
                            guard idx < draftDisplayTabs.count else { continue }
                            if case let .server(sTab) = draftDisplayTabs[idx] {
                                draftDisplayTabs.remove(at: idx)
                                draftHiddenServerIDs.remove(sTab.id)
                            }
                        }
                    }
                } header: {
                    Text("勾选显示分类，拖动右侧手柄调整顺序（支持本机与服务端分类混合排序）")
                }

                Section {
                    Button {
                        Task { await fetchServerTabs() }
                    } label: {
                        HStack {
                            Text("手动从服务端获取分类列表")
                            Spacer()
                            if isFetchingServerTabs {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isFetchingServerTabs)

                    Button("恢复默认顺序") {
                        let def = HomeTabConfiguration()
                        draftDisplayTabs = def.allDisplayTabs
                        draftHidden = def.hidden
                        draftHiddenServerIDs = []
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("编辑主页分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        var newBuiltinOrder: [HomeTabType] = []
                        var newServerTabs: [ServerHomeTab] = []
                        var newMixedIDs: [String] = []
                        var seenMixed = Set<String>()
                        for dTab in draftDisplayTabs where seenMixed.insert(dTab.id).inserted {
                            newMixedIDs.append(dTab.id)
                            switch dTab {
                            case let .builtin(b):
                                newBuiltinOrder.append(b)
                            case let .server(s):
                                newServerTabs.append(s)
                            }
                        }
                        appState.settings.homeTabConfig = HomeTabConfiguration(
                            order: newBuiltinOrder,
                            hidden: draftHidden,
                            serverTabs: newServerTabs,
                            hiddenServerTabIDs: draftHiddenServerIDs,
                            mixedOrderIDs: newMixedIDs,
                            didAutoFetchServerTabs: appState.settings.homeTabConfig.didAutoFetchServerTabs
                        )
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                draftDisplayTabs = appState.settings.homeTabConfig.allDisplayTabs
                draftHidden = appState.settings.homeTabConfig.hidden
                draftHiddenServerIDs = appState.settings.homeTabConfig.hiddenServerTabIDs
            }
        }
    }

    private func fetchServerTabs() async {
        isFetchingServerTabs = true
        defer { isFetchingServerTabs = false }
        do {
            let fetched = try await API.homeTabChannels()
            var currentServerTabs = draftDisplayTabs.compactMap { item -> ServerHomeTab? in
                if case let .server(s) = item { return s }
                return nil
            }
            let result = HomeTabConfiguration.mergeServerTabs(
                fetched,
                into: &currentServerTabs,
                hiddenIDs: &draftHiddenServerIDs,
                defaultHidden: false
            )
            // Rebuild draftDisplayTabs preserving existing order and appending newly added server tabs
            var updatedDraft: [HomeDisplayTab] = []
            let updatedServerMap = Dictionary(uniqueKeysWithValues: currentServerTabs.map { ($0.id, $0) })
            var seenServerIDs = Set<String>()
            for item in draftDisplayTabs {
                switch item {
                case .builtin:
                    updatedDraft.append(item)
                case let .server(s):
                    if let updated = updatedServerMap[s.id], seenServerIDs.insert(updated.id).inserted {
                        updatedDraft.append(.server(updated))
                    }
                }
            }
            for s in currentServerTabs where seenServerIDs.insert(s.id).inserted {
                updatedDraft.append(.server(s))
            }
            draftDisplayTabs = updatedDraft

            if result.addedCount > 0 && result.updatedCount > 0 {
                appState.showToast("已新增 \(result.addedCount) 个、更新 \(result.updatedCount) 个服务端分类")
            } else if result.addedCount > 0 {
                appState.showToast("已获取 \(result.addedCount) 个新分类并默认选中")
            } else if result.updatedCount > 0 {
                appState.showToast("已更新 \(result.updatedCount) 个服务端分类")
            } else {
                appState.showToast("当前已是最新，无新增或变化")
            }
        } catch {
            _ = await appState.handleAPIError(error)
        }
    }
}

struct RootTabsEditorSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var draftOrder: [RootTab] = []
    @State private var draftHidden: Set<RootTab> = []

    private func isPinned(_ tab: RootTab) -> Bool {
        RootTabConfiguration.requiredTabs.contains(tab)
    }

    private var currentVisibleCount: Int {
        draftOrder.filter { isPinned($0) || !draftHidden.contains($0) }.count
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(draftOrder) { tab in
                        let pinned = isPinned(tab)
                        let isVisible = pinned || !draftHidden.contains(tab)
                        HStack(spacing: 12) {
                            Image(systemName: isVisible ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isVisible ? Color.accentColor : Color.secondary)
                                .onTapGesture {
                                    guard !pinned else { return }
                                    if draftHidden.contains(tab) {
                                        guard currentVisibleCount < RootTabConfiguration.maxVisibleCount else {
                                            appState.showToast("底部栏最多只能同时选择 5 个入口")
                                            return
                                        }
                                        draftHidden.remove(tab)
                                    } else {
                                        draftHidden.insert(tab)
                                    }
                                }
                            Label(tab.title, systemImage: tab.systemImage)
                            Spacer()
                            if pinned {
                                Text("必选固定")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onMove { indices, newOffset in
                        draftOrder.move(fromOffsets: indices, toOffset: newOffset)
                    }
                } header: {
                    Text("最多选择 5 项（当前已选 \(currentVisibleCount)/\(RootTabConfiguration.maxVisibleCount)），首页/我的/搜索为必选；拖动右侧手柄调整顺序")
                }

                Section {
                    Button("恢复默认底部栏布局") {
                        let def = RootTabConfiguration()
                        draftOrder = def.order
                        draftHidden = def.hidden
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("编辑底部导航栏")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        appState.settings.rootTabConfig = RootTabConfiguration(order: draftOrder, hidden: draftHidden)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                draftOrder = appState.settings.rootTabConfig.order
                draftHidden = appState.settings.rootTabConfig.hidden
            }
        }
    }
}

@MainActor
@Observable
private final class HomeFabState {
    var isCollapsed = false
    var isWheelEdgeMinimized = !SettingsStore.isAutoExpandCategoryWheelEnabled
    var offsetsByPageID: [String: CGFloat] = [:]
    @ObservationIgnored
    private var isAtBottomByPageID: [String: Bool] = [:]
    @ObservationIgnored
    private var manualWheelExpandFloorByPageID: [String: CGFloat] = [:]
    @ObservationIgnored
    private var autoExpandWheelOnScroll = SettingsStore.isAutoExpandCategoryWheelEnabled

    func syncAutoExpandWheel(_ enabled: Bool, activePageID: String) {
        guard autoExpandWheelOnScroll != enabled else { return }
        autoExpandWheelOnScroll = enabled
        if enabled {
            syncForActivePage(pageID: activePageID)
        } else {
            manualWheelExpandFloorByPageID.removeAll()
            if !isWheelEdgeMinimized {
                isWheelEdgeMinimized = true
            }
        }
    }

    func recordScroll(
        pageID: String,
        oldOffset: CGFloat,
        newOffset: CGFloat,
        isAtBottom: Bool = false,
        isActivePage: Bool
    ) {
        offsetsByPageID[pageID] = newOffset
        isAtBottomByPageID[pageID] = isAtBottom
        guard isActivePage else { return }
        let delta = newOffset - oldOffset
        if newOffset <= 12 {
            if isCollapsed { isCollapsed = false }
        } else if (delta > 2 && newOffset > 40) || (newOffset > 80 && delta >= 0) {
            if !isCollapsed { isCollapsed = true }
        }

        if newOffset <= 18 || isAtBottom {
            if autoExpandWheelOnScroll {
                manualWheelExpandFloorByPageID[pageID] = (isAtBottom && newOffset > 18) ? newOffset : nil
                if isWheelEdgeMinimized { isWheelEdgeMinimized = false }
            } else if !isWheelEdgeMinimized {
                let nextFloor = (isAtBottom && newOffset > 18) ? newOffset : 0
                manualWheelExpandFloorByPageID[pageID] = min(manualWheelExpandFloorByPageID[pageID] ?? nextFloor, nextFloor)
            }
        } else if delta > 0 {
            let canMinimizeFromFloor = manualWheelExpandFloorByPageID[pageID].map { newOffset >= $0 + 28 }
                ?? (autoExpandWheelOnScroll ? (newOffset > 44 && delta > 2) : true)
            if canMinimizeFromFloor {
                manualWheelExpandFloorByPageID[pageID] = nil
                if !isWheelEdgeMinimized { isWheelEdgeMinimized = true }
            }
        } else if delta < 0 {
            if !isWheelEdgeMinimized, let floor = manualWheelExpandFloorByPageID[pageID] {
                manualWheelExpandFloorByPageID[pageID] = min(floor, newOffset)
            }
        }
    }

    func syncForActivePage(pageID: String) {
        let currentOffset = offsetsByPageID[pageID] ?? 0
        let atBottom = isAtBottomByPageID[pageID] ?? false
        let shouldCollapse = currentOffset > 40
        if isCollapsed != shouldCollapse {
            isCollapsed = shouldCollapse
        }
        if autoExpandWheelOnScroll {
            let shouldMinimizeWheel = (currentOffset > 60) && !atBottom
            if isWheelEdgeMinimized != shouldMinimizeWheel {
                isWheelEdgeMinimized = shouldMinimizeWheel
            }
            if atBottom && currentOffset > 18 {
                manualWheelExpandFloorByPageID[pageID] = currentOffset
            }
        } else if !isWheelEdgeMinimized {
            manualWheelExpandFloorByPageID[pageID] = currentOffset
        }
    }

    func expandForScrollToTop(pageID: String) {
        offsetsByPageID[pageID] = 0
        isAtBottomByPageID[pageID] = false
        if isCollapsed {
            isCollapsed = false
        }
        if autoExpandWheelOnScroll {
            manualWheelExpandFloorByPageID[pageID] = nil
            if isWheelEdgeMinimized {
                isWheelEdgeMinimized = false
            }
        } else {
            manualWheelExpandFloorByPageID[pageID] = isWheelEdgeMinimized ? nil : 0
        }
    }

    func expandWheel(pageID: String) {
        manualWheelExpandFloorByPageID[pageID] = offsetsByPageID[pageID] ?? 0
        if isWheelEdgeMinimized {
            isWheelEdgeMinimized = false
        }
    }

    func minimizeWheel(pageID: String) {
        manualWheelExpandFloorByPageID[pageID] = nil
        if !isWheelEdgeMinimized {
            isWheelEdgeMinimized = true
        }
    }
}

extension HomeView {
    private func currentHomePublishMode(for displayTab: HomeDisplayTab) -> ComposeMode {
        switch displayTab {
        case let .builtin(tab):
            let sub = viewModel.selectedSubCategoryByTab[tab]
            if let ctx = ComposeContextResolver.forHomeTab(tab: tab, selectedSubCategory: sub) {
                return .contextualFeed(ctx)
            }
            return .newFeed
        case let .server(sTab):
            if let ctx = ComposeContextResolver.forPage(
                link: sTab.url,
                pageTitle: sTab.title,
                activeTab: nil,
                metadata: nil
            ) {
                return .contextualFeed(ctx)
            }
            return .newFeed
        }
    }
}


